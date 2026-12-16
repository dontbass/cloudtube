import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

import 'prefs.dart';

/// Обход замедления YouTube (DPI/ТСПУ) прямо в приложении — без VPN и своего сервера.
///
/// Схема из NoDpiTube (github.com/commensal/NoDpiTube) и nodpi (theo0x0): локальный прокси на
/// 127.0.0.1 пропускает через себя соединения к доменам YouTube/Google и режет первое сообщение
/// TLS (ClientHello) на отдельные TLS-записи — фильтр провайдера не может прочитать имя сайта
/// (SNI) и не включает замедление. Сам трафик не меняется и не расшифровывается: дальше прокси
/// просто перекладывает байты в обе стороны.
///
/// Через прокси идут: все запросы приложения на Dart (HttpOverrides → [findProxy]) и плеер
/// Android (ExoPlayer, через ProxySelector в MainActivity). Остальные адреса (свой сервер,
/// SponsorBlock, GitHub) — напрямую.
///
/// Варианты (CtPrefs.noDpi), номера — как в NoDpiTube:
///  0 — выключен;
///  1 — имя сайта по 2 байта, первый кусок уходит с TTL=1 (умирает до фильтра, ядро потом
///      пересылает его само — фильтр видит поток не по порядку);
///  2 — имя сайта по 2 байта;
///  3 — всё сообщение по 1 байту (основной).
/// Не помогает, если адрес заблокирован по IP, а не по имени.
abstract final class CtNoDpi {
  static final _log = Logger('CtNoDpi');

  /// Домены YouTube и Google, соединения к которым идут через обход (и все их поддомены).
  static const domains = [
    'googlevideo.com',
    'youtube.com',
    'ytimg.com',
    'youtu.be',
    'ggpht.com',
    'googleapis.com',
    'gvt1.com',
    'googleusercontent.com',
    'youtube-nocookie.com',
    'youtubei.googleapis.com',
    'l.google.com',
  ];

  static ServerSocket? _server;
  static Future<void>? _starting;

  /// Для тестов: свой вариант и свой список «целевых» адресов вместо настроек.
  static int? testMode;
  static bool Function(String host)? testTarget;

  static int get mode => testMode ?? CtPrefs.noDpi.value;
  static bool get active => _server != null && mode != 0;

  static bool isTarget(String host) {
    if (testTarget != null) return testTarget!(host);
    var h = host.toLowerCase();
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return domains.any((d) => h == d || h.endsWith('.$d'));
  }

  /// Для HttpClient.findProxy: домены YouTube — через обход, остальное — как без него.
  static String findProxy(Uri uri) {
    final s = _server;
    if (s != null && mode != 0 && isTarget(uri.host)) return 'PROXY 127.0.0.1:${s.port}';
    return HttpClient.findProxyFromEnvironment(uri);
  }

  /// Включить/выключить по настройке. Вызывается при запуске и после смены варианта.
  static Future<void> apply() async {
    try {
      if (mode == 0) {
        final s = _server;
        _server = null;
        await s?.close();
      } else if (_server == null) {
        await (_starting ??= _start());
        _starting = null;
      }
    } catch (e) {
      _log.warning('обход: не удалось запустить прокси: $e');
    }
    if (Platform.isAndroid) {
      try {
        await const MethodChannel('cloudtube/net')
            .invokeMethod('proxy', {'port': active ? _server!.port : null, 'hosts': domains});
      } catch (e) {
        _log.warning('обход: плеер Android: $e');
      }
    }
    _log.info(active ? 'обход замедления: вариант $mode, порт ${_server!.port}' : 'обход замедления выключен');
  }

  static Future<void> _start() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    s.listen((c) => unawaited(_handle(c)), onError: (Object e) => _log.fine('accept: $e'));
    _server = s;
  }

  /// Сколько соединений с нарезкой прошло (для журнала и проверок).
  static int fragmented = 0;

  static Future<void> _handle(Socket client) async {
    Socket? remote;
    try {
      client.setOption(SocketOption.tcpNoDelay, true);
      final r = _Reader(client);
      final head = await r.readHead().timeout(const Duration(seconds: 15));
      final text = latin1.decode(head);
      final line = text.substring(0, text.indexOf('\r\n')).split(' ');
      if (line.length < 3) throw const FormatException('плохой запрос');
      final m = mode;
      if (line[0].toUpperCase() == 'CONNECT') {
        final (host, port) = _hostPort(line[1], 443);
        remote = await Socket.connect(host, port, timeout: const Duration(seconds: 10));
        remote.setOption(SocketOption.tcpNoDelay, true);
        client.add(ascii.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
        await client.flush();
        if (m != 0 && isTarget(host)) {
          final hdr = await r.read(5).timeout(const Duration(seconds: 15));
          if (hdr[0] == 0x16) {
            final body = await r.read((hdr[3] << 8) | hdr[4]).timeout(const Duration(seconds: 15));
            await _sendHello(remote, hdr, body, m);
            fragmented++;
          } else {
            remote.add(hdr);
          }
        }
      } else {
        // обычный HTTP через прокси: «GET http://host/path HTTP/1.1» → «GET /path HTTP/1.1»
        final u = Uri.parse(line[1]);
        remote = await Socket.connect(u.host, u.hasPort ? u.port : 80, timeout: const Duration(seconds: 10));
        remote.setOption(SocketOption.tcpNoDelay, true);
        final path = '${u.path.isEmpty ? '/' : u.path}${u.hasQuery ? '?${u.query}' : ''}';
        remote.add(latin1.encode('${line[0]} $path ${line[2]}${text.substring(text.indexOf('\r\n'))}'));
      }
      final left = r.takeBuffered();
      if (left.isNotEmpty) remote.add(left);
      await _pipe(r, client, remote);
    } catch (e) {
      _log.fine('соединение: $e');
    } finally {
      client.destroy();
      remote?.destroy();
    }
  }

  static Future<void> _pipe(_Reader r, Socket client, Socket remote) async {
    final down = client.addStream(remote).then((_) => client.close()).catchError((_) {});
    final up = () async {
      while (await r.it.moveNext()) {
        remote.add(r.it.current);
      }
      await remote.flush();
      await remote.close();
    }()
        .catchError((_) {});
    await Future.wait([down, up]);
  }

  static Future<void> _sendHello(Socket s, Uint8List hdr, Uint8List body, int m) async {
    final parts = ctTlsFragments(hdr, body, m);
    if (m == 1 && parts.length > 2) {
      _ttl(s, low: true);
      try {
        s.add(Uint8List.fromList([...parts[0], ...parts[1]]));
        await s.flush();
        await Future<void>.delayed(const Duration(milliseconds: 15));
      } finally {
        _ttl(s, low: false);
      }
      s.add(Uint8List.fromList([for (final p in parts.skip(2)) ...p]));
    } else {
      s.add(Uint8List.fromList([for (final p in parts) ...p]));
    }
    await s.flush();
  }

  /// TTL первого куска: 1 — пакет «умирает» на первом узле, не дойдя до фильтра провайдера.
  static void _ttl(Socket s, {required bool low}) {
    final v6 = s.remoteAddress.type == InternetAddressType.IPv6;
    final win = Platform.isWindows;
    // номера опций: Linux/Android IP_TTL=2, IPV6_UNICAST_HOPS=16; Windows — 4 и 4
    final opt = v6 ? (win ? 4 : 16) : (win ? 4 : 2);
    final value = low ? 1 : (win ? 128 : -1); // -1 в Linux — «как в системе»
    try {
      s.setRawOption(RawSocketOption.fromInt(
          v6 ? RawSocketOption.levelIPv6 : RawSocketOption.levelIPv4, opt, value));
    } catch (e) {
      _log.fine('TTL: $e');
    }
  }

  static (String, int) _hostPort(String v, int def) {
    if (v.startsWith('[')) {
      final end = v.indexOf(']');
      final host = v.substring(1, end);
      final rest = v.substring(end + 1);
      return (host, rest.startsWith(':') ? int.tryParse(rest.substring(1)) ?? def : def);
    }
    final i = v.lastIndexOf(':');
    if (i < 0) return (v, def);
    return (v.substring(0, i), int.tryParse(v.substring(i + 1)) ?? def);
  }
}

/// Буферизованное чтение из сокета: заголовок запроса, затем ровно N байт.
class _Reader {
  final StreamIterator<Uint8List> it;
  final _buf = BytesBuilder(copy: false);

  _Reader(Socket s) : it = StreamIterator(s);

  Future<bool> _more() async {
    if (!await it.moveNext()) return false;
    _buf.add(it.current);
    return true;
  }

  Future<Uint8List> readHead() async {
    while (true) {
      final b = _buf.toBytes();
      for (var i = 0; i + 3 < b.length; i++) {
        if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) {
          _buf.clear();
          _buf.add(Uint8List.sublistView(b, i + 4));
          return Uint8List.sublistView(b, 0, i + 4);
        }
      }
      if (b.length > 16384 || !await _more()) throw const FormatException('нет заголовка');
    }
  }

  Future<Uint8List> read(int n) async {
    while (_buf.length < n) {
      if (!await _more()) throw const FormatException('соединение закрыто');
    }
    final b = _buf.toBytes();
    _buf.clear();
    _buf.add(Uint8List.sublistView(b, n));
    return Uint8List.sublistView(b, 0, n);
  }

  Uint8List takeBuffered() => _buf.takeBytes();
}

/// Место имени сайта (SNI) в теле ClientHello (без 5-байтового заголовка записи), [start, end).
(int, int)? ctFindSni(Uint8List b) {
  for (var i = 0; i + 8 < b.length; i++) {
    if (b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 0 && b[i + 4] == 0 && b[i + 6] == 0 && b[i + 7] == 0) {
      final extLen = b[i + 3], listLen = b[i + 5], nameLen = b[i + 8];
      if (extLen - listLen == 2 && listLen - nameLen == 3) {
        final start = i + 9, end = start + nameLen;
        if (end <= b.length) return (start, end);
      }
    }
  }
  return null;
}

/// ClientHello → несколько TLS-записей (каждая со своим заголовком 16 03 04 len).
/// Вариант 3 — по одному байту всего сообщения; 1 и 2 — до имени, имя по 2 байта, остаток.
/// Без имени сайта (для 1 и 2) — исходная запись как есть.
List<Uint8List> ctTlsFragments(Uint8List header, Uint8List body, int mode) {
  Uint8List rec(int from, int to) {
    final n = to - from;
    return Uint8List(5 + n)
      ..setAll(0, [0x16, 0x03, 0x04, (n >> 8) & 0xff, n & 0xff])
      ..setRange(5, 5 + n, body, from);
  }

  if (mode == 3) {
    if (body.isEmpty) return [rec(0, 0)];
    return [for (var i = 0; i < body.length; i++) rec(i, i + 1)];
  }
  final sni = ctFindSni(body);
  if (sni == null) return [Uint8List.fromList([...header, ...body])];
  final (s, e) = sni;
  return [
    rec(0, s),
    for (var i = s; i < e; i += 2) rec(i, i + 2 < e ? i + 2 : e),
    rec(e, body.length),
  ];
}
