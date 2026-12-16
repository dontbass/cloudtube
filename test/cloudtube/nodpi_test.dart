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
  setUpAll(() async => hello = await captureHello());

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
  });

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
