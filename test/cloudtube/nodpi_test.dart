import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloudtube/cloudtube/nodpi.dart';
import 'package:flutter_test/flutter_test.dart';

/// Настоящий ClientHello от Dart с именем сайта www.youtube.com (ловим на локальном сокете).
Future<Uint8List> captureHello() async {
  final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final got = Completer<Uint8List>();
  srv.listen((s) {
    final b = BytesBuilder();
    s.listen((d) {
      b.add(d);
      final x = b.toBytes();
      if (x.length >= 5 && x.length >= 5 + ((x[3] << 8) | x[4]) && !got.isCompleted) {
        got.complete(Uint8List.sublistView(x, 0, 5 + ((x[3] << 8) | x[4])));
        s.destroy();
      }
    }, onError: (_) {});
  });
  final raw = await Socket.connect('127.0.0.1', srv.port);
  unawaited(SecureSocket.secure(raw, host: 'www.youtube.com').then((s) => s.destroy()).catchError((_) {}));
  final h = await got.future.timeout(const Duration(seconds: 5));
  await srv.close();
  return h;
}

/// Склеить тела записей обратно — должно получиться исходное тело ClientHello.
Uint8List joinBodies(List<Uint8List> recs) {
  final b = BytesBuilder();
  for (final r in recs) {
    expect(r[0], 0x16);
    expect((r[3] << 8) | r[4], r.length - 5);
    b.add(Uint8List.sublistView(r, 5));
  }
  return b.toBytes();
}

/// Разобрать поток байт на TLS-записи.
List<Uint8List> splitRecords(Uint8List x) {
  final out = <Uint8List>[];
  var i = 0;
  while (i + 5 <= x.length) {
    final n = (x[i + 3] << 8) | x[i + 4];
    out.add(Uint8List.sublistView(x, i, i + 5 + n));
    i += 5 + n;
  }
  return out;
}

void main() {
  late Uint8List hello;
  setUpAll(() async {
    CtNoDpi.testDoh = false;
    hello = await captureHello();
  });

  test('имя сайта находится в настоящем ClientHello', () {
    final body = Uint8List.sublistView(hello, 5);
    final (s, e) = ctFindSni(body)!;
    expect(ascii.decode(body.sublist(s, e)), 'www.youtube.com');
  });

  test('варианты нарезки: тело собирается обратно без потерь, имя целиком ни в одной записи', () {
    final hdr = Uint8List.sublistView(hello, 0, 5), body = Uint8List.sublistView(hello, 5);
    for (final m in [1, 2, 3]) {
      final parts = ctTlsFragments(hdr, body, m);
      expect(joinBodies(parts), body, reason: 'вариант $m');
      expect(parts.length, greaterThan(5), reason: 'вариант $m');
      for (final p in parts) {
        expect(latin1.decode(p, allowInvalid: true).contains('youtube'), isFalse, reason: 'вариант $m');
      }
    }
    expect(ctTlsFragments(hdr, body, 3).length, body.length);
  });

  test('без имени сайта варианты 1 и 2 отдают запись как есть', () {
    final hdr = Uint8List.fromList([0x16, 3, 1, 0, 4]);
    final body = Uint8List.fromList([1, 2, 3, 4]);
    expect(ctTlsFragments(hdr, body, 2).single, [...hdr, ...body]);
  });

  test('домены: YouTube и поддомены — через обход, прочие — нет', () {
    expect(CtNoDpi.isTarget('rr3---sn-abc.googlevideo.com'), isTrue);
    expect(CtNoDpi.isTarget('www.youtube.com.'), isTrue);
    expect(CtNoDpi.isTarget('i.ytimg.com'), isTrue);
    expect(CtNoDpi.isTarget('notyoutube.com'), isFalse);
    expect(CtNoDpi.isTarget('cloud.carparts36.online'), isFalse);
    expect(CtNoDpi.isTarget('api.github.com'), isFalse);
    expect(CtNoDpi.isTarget('www.youtubekids.com'), isTrue);
  });

  test('стратегии: номера уникальны, «выключен» первый, у каждой — либо своя нарезка, либо ByeDPI', () {
    final ids = ctDpiStrategies.map((s) => s.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(ids.first, 0);
    for (final s in ctDpiStrategies.skip(1)) {
      expect((s.own != null) != (s.byedpi != null), isTrue, reason: s.title);
    }
    expect(ctDpiStrategy(999).id, 0);
  });

  test('адреса-«заглушки» провайдера отбрасываются, настоящие — нет', () {
    for (final ip in ['0.0.0.0', '127.0.0.1', '10.1.2.3', '172.16.0.1', '192.168.1.1', '100.64.0.1']) {
      expect(ctBogusIp(InternetAddress(ip)), isTrue, reason: ip);
    }
    for (final ip in ['142.251.155.4', '74.125.205.198', '172.32.0.1', '8.8.8.8']) {
      expect(ctBogusIp(InternetAddress(ip)), isFalse, reason: ip);
    }
  });

  test('видеосерверы: мёртвые в конец, IPv4 и IPv6 через один, запасные — недавние живые', () {
    CtVideoNodes.reset();
    final a = InternetAddress('74.125.110.38'), b = InternetAddress('74.125.110.70');
    final v6 = InternetAddress('2a00:1450:4010::6'), spare = InternetAddress('173.194.6.166');
    CtVideoNodes.live(spare);
    expect(CtVideoNodes.candidates([a, b, v6]).map((e) => e.address), [a.address, v6.address, b.address, spare.address]);
    CtVideoNodes.dead(a);
    expect(CtVideoNodes.candidates([a, b]).map((e) => e.address), [b.address, spare.address]);
    CtVideoNodes.dead(b);
    expect(CtVideoNodes.candidates([a, b]).map((e) => e.address), [spare.address]);
    CtVideoNodes.dead(spare);
    expect(CtVideoNodes.candidates([a, b]).map((e) => e.address), [a.address, b.address]); // все мёртвые — всё равно пробуем
    expect(ctIsVideoHost('rr3---sn-4g5e6nsz.googlevideo.com'), isTrue);
    expect(ctIsVideoHost('www.youtube.com'), isFalse);
    expect(ctDpiStrategies.any((s) => s.id == 14), isFalse);
    CtVideoNodes.reset();
  });

  test('видеосервер без адреса — подключаемся к недавнему живому адресу с тем же именем', () async {
    CtVideoNodes.reset();
    CtNoDpi.testTarget = (_) => true;
    addTearDown(() {
      CtNoDpi.testTarget = null;
      CtVideoNodes.reset();
    });
    final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((s) => s.listen((d) {
          s.add(ascii.encode('ok'));
          s.close();
        }));
    CtVideoNodes.live(InternetAddress.loopbackIPv4);
    final p = CtDpiProxy(fixed: 3, allTargets: true);
    await p.start();
    final c = await Socket.connect('127.0.0.1', p.port!);
    final reply = BytesBuilder();
    final closed = Completer<void>();
    c.listen(reply.add, onDone: closed.complete);
    c.add(ascii.encode('CONNECT rr1---sn-nonexistent0.googlevideo.invalid.googlevideo.com:${srv.port} HTTP/1.1\r\n\r\n'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    c.add(ascii.encode('hello')); // не TLS (≥5 байт) — проходит как есть
    await closed.future.timeout(const Duration(seconds: 15));
    c.destroy();
    await p.stop();
    await srv.close();
    expect(ascii.decode(reply.toBytes()), startsWith('HTTP/1.1 200'));
    expect(ascii.decode(reply.toBytes()), endsWith('ok'));
  });

  test('видеосервер молчит 7 с — соединение рвётся, адрес помечается мёртвым', () async {
    CtVideoNodes.reset();
    CtNoDpi.testTarget = (_) => true;
    addTearDown(() {
      CtNoDpi.testTarget = null;
      CtVideoNodes.reset();
    });
    final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((s) => s.listen((_) {})); // принимает и молчит
    CtVideoNodes.live(InternetAddress.loopbackIPv4);
    final p = CtDpiProxy(fixed: 3, allTargets: true);
    await p.start();
    final c = await Socket.connect('127.0.0.1', p.port!);
    final closed = Completer<void>();
    c.listen((_) {}, onDone: closed.complete, onError: (_) => closed.isCompleted ? null : closed.complete());
    c.add(ascii.encode('CONNECT rr1---sn-nonexistent0.googlevideo.invalid.googlevideo.com:${srv.port} HTTP/1.1\r\n\r\n'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    c.add(ascii.encode('hello'));
    final sw = Stopwatch()..start();
    await closed.future.timeout(const Duration(seconds: 15));
    expect(sw.elapsed.inSeconds, lessThan(10));
    expect(CtVideoNodes.isDead(InternetAddress.loopbackIPv4), isTrue);
    c.destroy();
    await p.stop();
    await srv.close();
  });

  test('ответ DoH (JSON): только IPv4 из записей A, наименьший TTL', () {
    final r = ctParseDohJson('{"Status":0,"Answer":['
        '{"name":"www.youtube.com.","type":5,"TTL":300,"data":"youtube-ui.l.google.com."},'
        '{"name":"youtube-ui.l.google.com.","type":1,"TTL":120,"data":"142.250.74.110"},'
        '{"name":"youtube-ui.l.google.com.","type":1,"TTL":90,"data":"142.250.74.142"}]}');
    expect(r.$1, ['142.250.74.110', '142.250.74.142']);
    expect(r.$2, 90);
    expect(ctParseDohJson('{"Status":3}').$1, isEmpty);
  });

  test('SOCKS5: рукопожатие, адрес-IP и домен, затем байты как есть', () async {
    for (final host in ['127.0.0.1', 'example.test']) {
      final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final req = Completer<List<int>>();
      srv.listen((s) {
        final b = BytesBuilder();
        var stage = 0;
        s.listen((d) {
          b.add(d);
          final x = b.toBytes();
          if (stage == 0 && x.length >= 3) {
            s.add([5, 0]);
            stage = 1;
            b.clear();
            b.add(x.sublist(3));
          }
          final y = b.toBytes();
          if (stage == 1 && y.length >= 7) {
            final need = y[3] == 1 ? 10 : (y[3] == 3 ? 7 + y[4] : 22);
            if (y.length >= need) {
              req.complete(y.sublist(0, need));
              s.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80, ...ascii.encode('hi')]);
              stage = 2;
            }
          }
        });
      });
      final c = await ctSocks5ConnectForTest(srv.port, host, 443);
      final first = await c.first.timeout(const Duration(seconds: 3));
      expect(ascii.decode(first), 'hi');
      final r = await req.future;
      expect(r.sublist(0, 3), [5, 1, 0]);
      expect(r.sublist(r.length - 2), [1, 187]);
      if (host == '127.0.0.1') {
        expect(r[3], 1);
        expect(r.sublist(4, 8), [127, 0, 0, 1]);
      } else {
        expect(r[3], 3);
        expect(ascii.decode(r.sublist(5, 5 + r[4])), host);
      }
      await srv.close();
    }
  });

  final ciadpi = Platform.environment['CT_CIADPI'];
  // 15 (OOB) на петле не проверить: «срочный» байт Linux отдаёт серверу как есть; 11–14 — подделки с TTL,
  // на петле они доходят до сервера. Проверяем нарезку и Fast Open.
  for (final id in [16, 17]) {
    test('ByeDPI, стратегия $id: соединение проходит, данные доходят целиком', () async {
      CtNoDpi.testCiadpi = ciadpi;
      final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final got = BytesBuilder();
      final done = Completer<void>();
      srv.listen((s) {
        s.setOption(SocketOption.tcpNoDelay, true);
        s.listen((d) {
          got.add(d);
          final x = got.toBytes();
          if (x.length >= 4 && ascii.decode(x.sublist(x.length - 4), allowInvalid: true) == 'ping' &&
              !done.isCompleted) {
            s.add(ascii.encode('pong'));
            s.close();
            done.complete();
          }
        });
      });
      final proxy = CtDpiProxy(fixed: id, allTargets: true);
      await proxy.start();
      final c = await Socket.connect('127.0.0.1', proxy.port!);
      final reply = BytesBuilder();
      final closed = Completer<void>();
      c.listen(reply.add, onDone: closed.complete);
      c.add(ascii.encode('CONNECT 127.0.0.1:${srv.port} HTTP/1.1\r\n\r\n'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      c.add(hello);
      await c.flush();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      c.add(ascii.encode('ping'));
      await c.flush();
      await done.future.timeout(const Duration(seconds: 10));
      await closed.future.timeout(const Duration(seconds: 10));
      c.destroy();
      await proxy.stop();
      await srv.close();
      expect(ascii.decode(reply.toBytes()), startsWith('HTTP/1.1 200'));
      expect(ascii.decode(reply.toBytes()), endsWith('pong'));
      final x = got.toBytes();
      final recs = splitRecords(Uint8List.sublistView(x, 0, x.length - 4));
      expect(joinBodies(recs), Uint8List.sublistView(hello, 5));
      expect(recs.length, greaterThan(1), reason: 'ByeDPI должен был разрезать ClientHello на записи');
    }, skip: ciadpi == null ? 'нет CT_CIADPI (ByeDPI собирается в CI)' : false);
  }

  for (final m in [1, 2, 3]) {
    test('прокси, вариант $m: CONNECT, ClientHello режется, дальше байты как есть', () async {
      CtNoDpi.testMode = m;
      CtNoDpi.testTarget = (_) => true;
      addTearDown(() {
        CtNoDpi.testMode = null;
        CtNoDpi.testTarget = null;
      });
      // «удалённый сервер»: собирает всё, что пришло, и отвечает строкой
      final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final got = BytesBuilder();
      final done = Completer<void>();
      srv.listen((s) {
        s.listen((d) {
          got.add(d);
          final x = got.toBytes();
          if (x.length > hello.length && ascii.decode(x.sublist(x.length - 4), allowInvalid: true) == 'ping' &&
              !done.isCompleted) {
            s.add(ascii.encode('pong'));
            s.close();
            done.complete();
          }
        });
      });
      await CtNoDpi.apply();
      final port = int.parse(CtNoDpi.findProxy(Uri.parse('https://x/')).split(':').last);

      final c = await Socket.connect('127.0.0.1', port);
      final reply = BytesBuilder();
      final closed = Completer<void>();
      c.listen(reply.add, onDone: closed.complete);
      c.add(ascii.encode('CONNECT 127.0.0.1:${srv.port} HTTP/1.1\r\nHost: 127.0.0.1:${srv.port}\r\n\r\n'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      c.add(hello);
      c.add(ascii.encode('ping'));
      await c.flush();
      await done.future.timeout(const Duration(seconds: 5));
      await closed.future.timeout(const Duration(seconds: 5));
      c.destroy();
      await srv.close();
      CtNoDpi.testMode = 0;
      await CtNoDpi.apply();

      expect(ascii.decode(reply.toBytes()), startsWith('HTTP/1.1 200'));
      expect(ascii.decode(reply.toBytes()), endsWith('pong'));
      final x = got.toBytes();
      final helloPart = Uint8List.sublistView(x, 0, x.length - 4);
      expect(ascii.decode(x.sublist(x.length - 4)), 'ping');
      final recs = splitRecords(helloPart);
      expect(recs.length, greaterThan(5));
      expect(joinBodies(recs), Uint8List.sublistView(hello, 5));
    });
  }
}
