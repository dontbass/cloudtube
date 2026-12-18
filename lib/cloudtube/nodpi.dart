import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

import 'prefs.dart';

/// Стратегия обхода. [own] — своя нарезка на Dart (1–3, как в NoDpiTube), [byedpi] — параметры
/// движка ByeDPI (github.com/hufrea/byedpi, MIT), он умеет то, что на Dart без root не сделать:
/// поддельное начало соединения с низким TTL, «срочный» байт (OOB), Fast Open, автоперебор.
class CtDpiStrategy {
  final int id;
  final String title;
  final String hint;
  final int? own;
  final List<String>? byedpi;
  const CtDpiStrategy(this.id, this.title, this.hint, {this.own, this.byedpi});

  bool get available => byedpi == null || CtNoDpi.byeDpiAvailable;
}

const _fakeGoogle = ['--fake-sni', 'www.google.com', '--fake-tls-mod', 'rand'];

/// Все стратегии в порядке показа и проверки. Номера сохраняются в настройках — не менять.
/// Набор — по рабочим стратегиям Flowseal (zapret-discord-youtube) для YouTube, переложенным
/// на возможности ByeDPI: подделка с именем www.google.com, нарезка на 1-м байте и в имени сайта.
const ctDpiStrategies = <CtDpiStrategy>[
  CtDpiStrategy(0, 'Выключен', 'Если YouTube и так работает: VPN, обход на роутере, свой сервер'),
  CtDpiStrategy(10, 'Авто: подделка → беспорядок → срочный байт',
      'ByeDPI сам переключается на следующий приём, если соединение не пошло, и запоминает удачный',
      byedpi: [
        '--fake', '-1', '--ttl', '8', ..._fakeGoogle, //
        '--auto=torst,ssl_err', '--disorder', '1', '--tlsrec', '1+s',
        '--auto=torst,ssl_err', '--oob', '1+s', '--tlsrec', '1+s',
        '--auto=torst,ssl_err', '--split', '1+s', '--fake', '-1', '--ttl', '4', ..._fakeGoogle,
      ]),
  CtDpiStrategy(11, 'Подделка с именем Google', 'Перед настоящим началом соединения — поддельное с www.google.com',
      byedpi: ['--fake', '-1', '--ttl', '8', ..._fakeGoogle]),
  CtDpiStrategy(12, 'Подделка + обратный порядок', 'Подделка, а настоящие куски уходят не по порядку',
      byedpi: ['--disorder', '1', '--fake', '-1', '--ttl', '8', ..._fakeGoogle]),
  CtDpiStrategy(13, 'Подделка, короткий TTL', 'Для провайдеров, у которых фильтр ближе к абоненту',
      byedpi: ['--split', '1+s', '--fake', '-1', '--ttl', '4', ..._fakeGoogle]),
  // 14 (подделка с MD5-подписью) убрана: ядро Android её не поддерживает («Protocol not available»)
  CtDpiStrategy(15, 'Срочный байт в имени сайта', 'Один байт имени уходит «вне потока» (OOB)',
      byedpi: ['--oob', '1+s', '--tlsrec', '1+s']),
  CtDpiStrategy(16, 'Обратный порядок + записи', 'Начало соединения режется и уходит не по порядку',
      byedpi: ['--split', '1', '--disorder', '3+s', '--tlsrec', '1+s']),
  CtDpiStrategy(17, 'Fast Open + записи', 'Начало соединения уходит прямо в первом пакете',
      byedpi: ['--tfo', '--split', '1+s', '--tlsrec', '1+s']),
  CtDpiStrategy(3, 'Простая нарезка по байту', 'Встроенная нарезка без ByeDPI', own: 3),
  CtDpiStrategy(2, 'Простая нарезка имени по 2 байта', 'Встроенная нарезка без ByeDPI', own: 2),
  CtDpiStrategy(1, 'Простая нарезка, первый кусок «теряется»', 'Встроенная нарезка без ByeDPI', own: 1),
];

CtDpiStrategy ctDpiStrategy(int id) =>
    ctDpiStrategies.firstWhere((s) => s.id == id, orElse: () => ctDpiStrategies.first);

/// Обход замедления YouTube (DPI/ТСПУ) прямо в приложении — без VPN и своего сервера.
///
/// Локальный прокси на 127.0.0.1 пропускает через себя соединения к доменам YouTube/Google:
/// узнаёт адрес через зашифрованный DNS ([CtDoh]) и открывает соединение по выбранной стратегии —
/// через движок ByeDPI (SOCKS5 на 127.0.0.1, отдельный процесс libciadpi.so из APK) или своей
/// нарезкой первого сообщения TLS. Сам трафик не меняется и не расшифровывается.
///
/// Через прокси идут: все запросы приложения на Dart (HttpOverrides → [findProxy]) и плеер
/// Android (ExoPlayer, через ProxySelector в MainActivity). Остальные адреса — напрямую.
/// Стратегия — своя для Wi-Fi/проводной сети и для мобильной ([CtPrefs.noDpi] / [CtPrefs.noDpiMobile]).
/// Не помогает при блокировке по IP и белых списках мобильных операторов.
abstract final class CtNoDpi {
  static final _log = Logger('CtNoDpi');

  /// Домены YouTube и Google, соединения к которым идут через обход (и все их поддомены).
  /// Сверено со списком Flowseal (lists/list-google.txt).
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
    'youtubekids.com',
    'l.google.com',
  ];

  static final _main = CtDpiProxy();

  /// Для тестов: свой вариант, свой список «целевых» адресов, путь к ciadpi для Linux.
  static int? testMode;
  static bool Function(String host)? testTarget;
  static String? testCiadpi;
  static bool? testDoh;

  static bool _cellular = false;
  static DateTime _netAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Мобильная ли сейчас сеть (обновляется при запуске, проверке и не чаще раза в 5 с).
  static bool get cellular => _cellular;

  static int get mode => testMode ?? (_cellular ? CtPrefs.noDpiMobile.value : CtPrefs.noDpi.value);
  static bool get active => _main.port != null && mode != 0;
  static bool get byeDpiAvailable => Platform.isAndroid || testCiadpi != null;

  /// Сохранить стратегию для текущей сети.
  static Future<void> setMode(int id) async {
    await (_cellular ? CtPrefs.noDpiMobile : CtPrefs.noDpi).set(id);
    await apply();
  }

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
    final p = _main.port;
    if (p != null && mode != 0 && isTarget(uri.host)) return 'PROXY 127.0.0.1:$p';
    return HttpClient.findProxyFromEnvironment(uri);
  }

  static const _net = MethodChannel('cloudtube/net');

  /// Тип сети: wifi, cellular, ethernet, other.
  static Future<String> netType() async {
    if (!Platform.isAndroid) return 'other';
    try {
      return await _net.invokeMethod<String>('netType') ?? 'other';
    } catch (_) {
      return 'other';
    }
  }

  /// Устройство для отчёта проверки: «Xiaomi 2201117TG, Android 13».
  static Future<String> deviceName() async {
    if (!Platform.isAndroid) return Platform.operatingSystemVersion;
    try {
      return await _net.invokeMethod<String>('device') ?? 'Android';
    } catch (_) {
      return 'Android';
    }
  }

  static Future<void> refreshNet({bool force = false}) async {
    if (!force && DateTime.now().difference(_netAt) < const Duration(seconds: 5)) return;
    _netAt = DateTime.now();
    final t = await netType();
    final was = _cellular;
    _cellular = t == 'cellular';
    if (was != _cellular) {
      _log.info('сеть сменилась: ${_cellular ? 'мобильная' : t}, стратегия $mode');
      unawaited(apply());
    }
  }

  static String? _libDir;

  /// Путь к движку ByeDPI (libciadpi.so в папке нативных библиотек APK).
  static Future<String?> ciadpiPath() async {
    if (testCiadpi != null) return testCiadpi;
    if (!Platform.isAndroid) return null;
    _libDir ??= await _net.invokeMethod<String>('libDir');
    final p = '$_libDir/libciadpi.so';
    return File(p).existsSync() ? p : null;
  }

  /// Включить/выключить по настройке. Вызывается при запуске, после смены стратегии и сети.
  static Future<void> apply() async {
    await refreshNet(force: true).catchError((_) {});
    try {
      if (mode == 0) {
        await _main.stop();
      } else {
        await _main.start();
      }
    } catch (e) {
      _log.warning('обход: не удалось запустить прокси: $e');
    }
    if (Platform.isAndroid) {
      try {
        await _net.invokeMethod('proxy', {'port': active ? _main.port : null, 'hosts': domains});
      } catch (e) {
        _log.warning('обход: плеер Android: $e');
      }
    }
    _log.info(active
        ? 'обход замедления: «${ctDpiStrategy(mode).title}» (${_cellular ? 'мобильная сеть' : 'Wi-Fi/провод'}), порт ${_main.port}'
        : 'обход замедления выключен');
  }

  /// Сколько соединений прошло с обходом (для журнала и проверок).
  static int fragmented = 0;
}

/// Локальный прокси (HTTP CONNECT) с обходом. Основной берёт стратегию из настроек текущей сети,
/// проверочный ([fixed]) — свою, и пропускает через обход все адреса ([allTargets]).
class CtDpiProxy {
  CtDpiProxy({this.fixed, this.allTargets = false});

  final int? fixed;
  final bool allTargets;
  static final _log = Logger('CtNoDpi');

  ServerSocket? _server;
  Future<void>? _starting;
  final byeDpi = CtByeDpi();

  int? get port => _server?.port;
  CtDpiStrategy get strategy => ctDpiStrategy(fixed ?? CtNoDpi.mode);

  Future<void> start() async {
    if (_server != null) return;
    await (_starting ??= () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      s.listen((c) => unawaited(_handle(c)), onError: (Object e) => _log.fine('accept: $e'));
      _server = s;
    }());
    _starting = null;
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    await s?.close();
    await byeDpi.stop();
  }

  Future<void> _handle(Socket client) async {
    _CtConn? remote;
    try {
      client.setOption(SocketOption.tcpNoDelay, true);
      if (fixed == null) unawaited(CtNoDpi.refreshNet().catchError((_) {}));
      final r = _Reader(client);
      final head = await r.readHead().timeout(const Duration(seconds: 15));
      final text = latin1.decode(head);
      final line = text.substring(0, text.indexOf('\r\n')).split(' ');
      if (line.length < 3) throw const FormatException('плохой запрос');
      final st = strategy;
      if (line[0].toUpperCase() == 'CONNECT') {
        final (host, port) = ctHostPort(line[1], 443);
        final bypass = st.id != 0 && (allTargets || CtNoDpi.isTarget(host));
        remote = await _open(host, port, bypass ? st : null);
        client.add(ascii.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
        await client.flush();
        if (bypass && st.own != null) {
          final hdr = await r.read(5).timeout(const Duration(seconds: 15));
          if (hdr[0] == 0x16) {
            final body = await r.read((hdr[3] << 8) | hdr[4]).timeout(const Duration(seconds: 15));
            await _sendHello(remote.sock, hdr, body, st.own!);
          } else {
            remote.sock.add(hdr);
          }
        }
        if (bypass) CtNoDpi.fragmented++;
      } else {
        // обычный HTTP через прокси: «GET http://host/path HTTP/1.1» → «GET /path HTTP/1.1»
        final u = Uri.parse(line[1]);
        remote = await _open(u.host, u.hasPort ? u.port : 80, null);
        final path = '${u.path.isEmpty ? '/' : u.path}${u.hasQuery ? '?${u.query}' : ''}';
        remote.sock.add(latin1.encode('${line[0]} $path ${line[2]}${text.substring(text.indexOf('\r\n'))}'));
      }
      final left = r.takeBuffered();
      if (left.isNotEmpty) remote.sock.add(left);
      await _pipe(r, client, remote, video: ctIsVideoHost(line[1].split(':').first));
    } catch (e) {
      _log.fine('соединение: $e');
    } finally {
      client.destroy();
      remote?.sock.destroy();
    }
  }

  /// Соединение с сервером: адреса — у провайдера (зашифрованный DNS — только если провайдер
  /// не отдал нормальных адресов), пробуем по очереди; путь — напрямую или через ByeDPI.
  ///
  /// Для видеосерверов (*.googlevideo.com) — выбор живого узла ([CtVideoNodes]): ТСПУ режет
  /// видео по адресам отдельных групп серверов Google, а не по имени. Мёртвый адрес (не ответил
  /// за 3 с или не прислал ни байта) запоминается на 10 минут; вместо него берутся другие адреса
  /// этого имени (IPv4 и IPv6), адреса из DoH и адреса, с которых видео недавно шло, — с тем же
  /// именем сервера в запросе (подстановка адреса).
  Future<_CtConn> _open(String host, int port, CtDpiStrategy? st) async {
    final video = ctIsVideoHost(host);
    final ips = st == null ? const <InternetAddress>[] : await ctResolve(host, video: video);
    final targets = <Object>[...(video ? CtVideoNodes.candidates(ips) : ips.take(3))];
    if (targets.isEmpty) targets.add(host);
    final limit = video ? const Duration(seconds: 3) : const Duration(seconds: 6);
    Object? last;
    void failed(Object t, Object e) {
      last = e;
      if (video && t is InternetAddress) CtVideoNodes.dead(t);
      _log.fine('$host через ${t is InternetAddress ? t.address : t}: $e');
    }

    if (st?.byedpi != null) {
      try {
        final bp = await byeDpi.ensure(st!.byedpi!);
        for (final t in targets) {
          try {
            final c = await ctSocks5Connect(bp, t is InternetAddress ? t.address : host, port)
                .timeout(video ? const Duration(seconds: 5) : const Duration(seconds: 8));
            return c..addr = t is InternetAddress ? t : null;
          } catch (e) {
            failed(t, e);
          }
        }
        throw last ?? SocketException('нет соединения с $host');
      } on ProcessException catch (e) {
        // движок не запустился — YouTube не должен пропасть совсем: идём без обхода
        _log.warning('ByeDPI недоступен, соединение без обхода: ${e.message}');
      }
    }
    for (final t in targets) {
      try {
        final s = await Socket.connect(t, port, timeout: limit);
        s.setOption(SocketOption.tcpNoDelay, true);
        return _CtConn(s, s)..addr = t is InternetAddress ? t : null;
      } catch (e) {
        failed(t, e);
      }
    }
    throw last ?? SocketException('нет соединения с $host');
  }

  /// Перекладываем байты в обе стороны. Для видеосервера: если он за 7 с не прислал ни байта
  /// (фильтр «молча» глотает ответ) или закрыл соединение, ничего не прислав, — адрес мёртвый,
  /// соединение рвём сразу, чтобы плеер повторил запрос (и попал на другой адрес), а не ждал.
  static Future<void> _pipe(_Reader r, Socket client, _CtConn remote, {bool video = false}) async {
    var got = 0;
    Timer? dog;
    if (video && remote.addr != null) {
      dog = Timer(const Duration(seconds: 7), () {
        if (got > 0) return;
        CtVideoNodes.dead(remote.addr!);
        remote.sock.destroy();
        client.destroy();
      });
    }
    final input = remote.input.map((d) {
      if (got == 0 && video && remote.addr != null) {
        dog?.cancel();
        CtVideoNodes.live(remote.addr!);
      }
      got += d.length;
      return d;
    });
    final down = client.addStream(input).then((_) => client.close()).catchError((_) {});
    final up = () async {
      while (await r.it.moveNext()) {
        remote.sock.add(r.it.current);
      }
      await remote.sock.flush();
      await remote.sock.close();
    }()
        .catchError((_) {});
    await Future.wait([down, up]);
    dog?.cancel();
    if (video && got == 0 && remote.addr != null) CtVideoNodes.dead(remote.addr!);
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
}

(String, int) ctHostPort(String v, int def) {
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

/// Соединение: куда писать и откуда читать (после SOCKS5 чтение идёт через буфер рукопожатия).
class _CtConn {
  final Socket sock;
  final Stream<Uint8List> input;

  /// Адрес сервера (если соединялись по адресу) — для учёта живых и мёртвых видеосерверов.
  InternetAddress? addr;
  _CtConn(this.sock, this.input);
}

bool ctIsVideoHost(String host) => host.toLowerCase().endsWith('.googlevideo.com');

/// Живые и мёртвые адреса видеосерверов YouTube (googlevideo). ТСПУ режет видео по адресам групп
/// серверов Google (около 32 адресов); заблокированные узлы со временем меняются, а «память»
/// фильтра — около 10 минут. Поэтому мёртвый адрес не трогаем 10 минут, а живые (с которых
/// видео шло) держим под рукой как запасные — подключение к ним с именем другого узла работает.
abstract final class CtVideoNodes {
  static final _dead = <String, DateTime>{};
  static final _live = <String, InternetAddress>{}; // по порядку: последний — самый свежий

  static bool isDead(InternetAddress a) {
    final t = _dead[a.address];
    if (t == null) return false;
    if (t.isBefore(DateTime.now())) {
      _dead.remove(a.address);
      return false;
    }
    return true;
  }

  static void dead(InternetAddress a) {
    _dead[a.address] = DateTime.now().add(const Duration(minutes: 10));
    _live.remove(a.address);
  }

  static void live(InternetAddress a) {
    _dead.remove(a.address);
    _live.remove(a.address);
    _live[a.address] = a;
    while (_live.length > 24) {
      _live.remove(_live.keys.first);
    }
  }

  static int get deadCount => _dead.values.where((t) => t.isAfter(DateTime.now())).length;
  static int get liveCount => _live.length;

  /// Порядок попыток: живые адреса имени (IPv4 и IPv6 через один), затем недавние живые
  /// адреса других узлов; мёртвые — в самый конец, не больше 6 попыток.
  static List<InternetAddress> candidates(List<InternetAddress> resolved) {
    final v4 = resolved.where((a) => a.type == InternetAddressType.IPv4 && !isDead(a)).toList();
    final v6 = resolved.where((a) => a.type == InternetAddressType.IPv6 && !isDead(a)).toList();
    final out = <InternetAddress>[];
    for (var i = 0; i < 3; i++) {
      if (i < v4.length) out.add(v4[i]);
      if (i < v6.length) out.add(v6[i]);
    }
    for (final a in _live.values.toList().reversed) {
      if (out.length >= 5) break;
      if (!out.any((o) => o.address == a.address)) out.add(a);
    }
    if (out.isEmpty) out.addAll(resolved.take(2)); // все мёртвые — всё равно пробуем
    return out.take(6).toList();
  }

  @visibleForTesting
  static void reset() {
    _dead.clear();
    _live.clear();
  }
}

/// Соединение через SOCKS5 (без пароля) — к движку ByeDPI на 127.0.0.1.
Future<_CtConn> ctSocks5Connect(int proxyPort, String host, int port) async {
  final s = await Socket.connect(InternetAddress.loopbackIPv4, proxyPort, timeout: const Duration(seconds: 5));
  try {
    s.setOption(SocketOption.tcpNoDelay, true);
    final r = _Reader(s);
    s.add([5, 1, 0]);
    final hello = await r.read(2).timeout(const Duration(seconds: 5));
    if (hello[0] != 5 || hello[1] != 0) throw const SocketException('SOCKS5: отказ в рукопожатии');
    final ip = InternetAddress.tryParse(host);
    final addr = ip == null
        ? [3, utf8.encode(host).length, ...utf8.encode(host)]
        : [ip.type == InternetAddressType.IPv6 ? 4 : 1, ...ip.rawAddress];
    s.add([5, 1, 0, ...addr, (port >> 8) & 0xff, port & 0xff]);
    final rep = await r.read(4).timeout(const Duration(seconds: 15));
    if (rep[1] != 0) throw SocketException('SOCKS5: ошибка соединения ${rep[1]}');
    final rest = switch (rep[3]) {
      1 => 4 + 2,
      4 => 16 + 2,
      3 => (await r.read(1))[0] + 2,
      _ => throw const SocketException('SOCKS5: неизвестный тип адреса'),
    };
    await r.read(rest);
    return _CtConn(s, r.rest());
  } catch (_) {
    s.destroy();
    rethrow;
  }
}

/// Для тестов: SOCKS5-соединение как поток входящих байт.
@visibleForTesting
Future<Stream<Uint8List>> ctSocks5ConnectForTest(int proxyPort, String host, int port) async =>
    (await ctSocks5Connect(proxyPort, host, port)).input;

/// Движок ByeDPI: отдельный процесс (libciadpi.so из APK) — SOCKS5 на 127.0.0.1.
/// Перезапускается, только когда меняются параметры стратегии.
class CtByeDpi {
  static final _log = Logger('CtByeDpi');
  Process? _p;
  String? _key;
  int? _port;
  Future<void> _lock = Future.value();

  /// Последние строки вывода движка (для отчёта проверки).
  final tail = <String>[];

  Future<int> ensure(List<String> args) {
    final key = args.join(' ');
    final next = _lock.then((_) async {
      if (_p != null && _key == key && _port != null) return _port!;
      await _stopNow();
      final exe = await CtNoDpi.ciadpiPath();
      if (exe == null) throw const ProcessException('ciadpi', [], 'движок ByeDPI не найден в приложении');
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      final p = await Process.start(exe, ['-i', '127.0.0.1', '-p', '$port', '-T', '5', ...args]);
      var exited = false;
      unawaited(p.exitCode.then((c) {
        exited = true;
        _note('движок завершился, код $c');
        if (identical(_p, p)) _p = null;
      }));
      for (final st in [p.stdout, p.stderr]) {
        st.transform(utf8.decoder).transform(const LineSplitter()).listen(_note, onError: (_) {});
      }
      // ждём, пока движок начнёт принимать соединения
      final until = DateTime.now().add(const Duration(seconds: 3));
      while (true) {
        if (exited) throw ProcessException(exe, args, 'движок не запустился: ${tail.join(' / ')}');
        try {
          (await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(milliseconds: 300)))
              .destroy();
          break;
        } catch (_) {
          if (DateTime.now().isAfter(until)) {
            p.kill();
            throw ProcessException(exe, args, 'движок не отвечает');
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      _p = p;
      _key = key;
      _port = port;
      _log.info('ByeDPI запущен: $key');
      return port;
    });
    _lock = next.then((_) {}, onError: (_) {});
    return next;
  }

  void _note(String l) {
    if (l.trim().isEmpty) return;
    tail.add(l);
    if (tail.length > 20) tail.removeAt(0);
    _log.fine('ciadpi: $l');
  }

  Future<void> stop() {
    final next = _lock.then((_) => _stopNow());
    _lock = next.catchError((_) {});
    return next;
  }

  Future<void> _stopNow() async {
    _p?.kill();
    _p = null;
    _key = null;
    _port = null;
  }
}

/// Адреса через зашифрованный DNS (DNS-over-HTTPS, JSON): Cloudflare, Google, Quad9 по IP —
/// чтобы не зависеть от DNS провайдера, который может не отдавать адреса YouTube. Первый
/// ответивший побеждает; кэш по TTL ответа (1 мин … 1 ч).
abstract final class CtDoh {
  static final _log = Logger('CtDoh');
  static const endpoints = [
    'https://1.1.1.1/dns-query?name=%s&type=A',
    'https://8.8.8.8/resolve?name=%s&type=A',
    'https://9.9.9.9:5053/dns-query?name=%s&type=A',
  ];
  static final _cache = <String, (List<InternetAddress>, DateTime)>{};
  static DateTime _downUntil = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<List<InternetAddress>> resolve(String host, {Duration timeout = const Duration(seconds: 4)}) async {
    final h = host.toLowerCase();
    final c = _cache[h];
    if (c != null && c.$2.isAfter(DateTime.now())) return c.$1;
    // все DoH-серверы недавно не ответили (их тоже могут закрыть) — минуту не ждём их зря
    if (_downUntil.isAfter(DateTime.now())) throw const SocketException('DoH недоступен');
    final done = Completer<List<InternetAddress>>();
    var failed = 0;
    final errors = <String>[];
    for (final e in endpoints) {
      unawaited(_ask(e.replaceFirst('%s', Uri.encodeQueryComponent(h)), timeout).then((r) {
        if (done.isCompleted) return;
        _cache[h] = (r.$1, DateTime.now().add(Duration(seconds: r.$2.clamp(60, 3600))));
        done.complete(r.$1);
      }).catchError((Object err) {
        errors.add('$err');
        if (++failed == endpoints.length && !done.isCompleted) {
          _downUntil = DateTime.now().add(const Duration(minutes: 1));
          done.completeError(SocketException('DoH: $h не найден (${errors.join('; ')})'));
        }
      }));
    }
    return done.future;
  }

  static Future<(List<InternetAddress>, int)> _ask(String url, Duration timeout) async {
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = timeout;
    try {
      final rq = await client.getUrl(Uri.parse(url)).timeout(timeout);
      rq.headers.set('accept', 'application/dns-json');
      final rs = await rq.close().timeout(timeout);
      final body = await rs.transform(utf8.decoder).join().timeout(timeout);
      if (rs.statusCode != 200) throw HttpException('HTTP ${rs.statusCode}');
      final r = ctParseDohJson(body);
      if (r.$1.isEmpty) throw const SocketException('пустой ответ');
      return (r.$1.map(InternetAddress.new).toList(), r.$2);
    } catch (e) {
      _log.fine('$url: $e');
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}

/// Адреса сайта для обхода: сначала DNS провайдера; зашифрованный DNS — если провайдер не ответил
/// или отдал «заглушку» (0.0.0.0, 127.x, частные сети — так часто выглядит блокировка через DNS).
Future<List<InternetAddress>> ctResolve(String host, {bool video = false}) async {
  final ip = InternetAddress.tryParse(host);
  if (ip != null) return [ip];
  final doh = CtNoDpi.testDoh ?? CtPrefs.noDpiDoh.value;
  var sys = const <InternetAddress>[];
  try {
    sys = (await InternetAddress.lookup(host).timeout(const Duration(seconds: 4)))
        .where((a) => (video || a.type == InternetAddressType.IPv4) && !ctBogusIp(a))
        .toList();
  } catch (_) {}
  // видеосервер: все адреса от провайдера мёртвые — добавим адреса из DoH (часто другие)
  final allDead = video && sys.isNotEmpty && sys.every(CtVideoNodes.isDead);
  if ((sys.isNotEmpty && !allDead) || !doh) return sys;
  try {
    return [...sys, ...await CtDoh.resolve(host)];
  } catch (_) {
    return sys;
  }
}

/// Адрес-«заглушка», которым провайдер подменяет заблокированный сайт.
bool ctBogusIp(InternetAddress a) {
  if (a.isLoopback || a.isLinkLocal) return true;
  final b = a.rawAddress;
  if (b.length != 4) return false;
  return b[0] == 0 ||
      b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 100 && b[1] >= 64 && b[1] < 128);
}

/// Ответ DoH в JSON → адреса IPv4 и наименьший TTL.
(List<String>, int) ctParseDohJson(String body) {
  final j = jsonDecode(body) as Map<String, dynamic>;
  final ips = <String>[];
  var ttl = 3600;
  for (final a in (j['Answer'] as List? ?? const [])) {
    if (a is! Map || a['type'] != 1) continue;
    final ip = a['data']?.toString() ?? '';
    if (InternetAddress.tryParse(ip)?.type != InternetAddressType.IPv4) continue;
    ips.add(ip);
    final t = a['TTL'];
    if (t is int && t < ttl) ttl = t;
  }
  return (ips, ttl);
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

  /// Остаток потока: сначала то, что уже в буфере, затем всё остальное.
  Stream<Uint8List> rest() async* {
    final b = takeBuffered();
    if (b.isNotEmpty) yield b;
    while (await it.moveNext()) {
      yield it.current;
    }
  }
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
