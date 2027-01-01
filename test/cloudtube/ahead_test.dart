import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloudtube/cloudtube/ahead.dart';
import 'package:cloudtube/cloudtube/hls_local.dart';
import 'package:cloudtube/cloudtube/net_player.dart';
import 'package:flutter_test/flutter_test.dart';

/// Имитация YouTube: отдаёт байты по Range; можно «выключить сеть» и просрочить ссылку.
class FakeCdn {
  late HttpServer srv;
  final Uint8List data;
  bool down = false;
  int requests = 0;
  FakeCdn(int size) : data = Uint8List.fromList(List.generate(size, (i) => (i * 7 + i ~/ 1000) % 251));

  Future<void> start() async {
    srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((req) async {
      requests++;
      if (down) {
        final s = await req.response.detachSocket(writeHeaders: false);
        s.destroy(); // как обрыв связи
        return;
      }
      if (req.uri.path.contains('old')) {
        req.response.statusCode = 403;
        await req.response.close();
        return;
      }
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(req.headers.value('range') ?? '');
      final a = m == null ? 0 : int.parse(m.group(1)!);
      var b = m == null || m.group(2)!.isEmpty ? data.length - 1 : int.parse(m.group(2)!);
      if (b >= data.length) b = data.length - 1;
      req.response.statusCode = m == null ? 200 : 206;
      if (m != null) req.response.headers.set('content-range', 'bytes $a-$b/${data.length}');
      req.response.contentLength = b - a + 1;
      req.response.add(Uint8List.sublistView(data, a, b + 1));
      await req.response.close();
    });
  }

  String url(String path) => 'http://127.0.0.1:${srv.port}/$path';
}

Future<Uint8List> get(String url, {String? range}) async {
  final c = HttpClient();
  try {
    final rq = await c.getUrl(Uri.parse(url));
    if (range != null) rq.headers.set('range', range);
    final rs = await rq.close();
    final b = BytesBuilder();
    await for (final p in rs) {
      b.add(p);
    }
    return b.takeBytes();
  } finally {
    c.close(force: true);
  }
}

Future<void> until(bool Function() ok, {Duration max = const Duration(seconds: 15)}) async {
  final end = DateTime.now().add(max);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('не дождались');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Map<String, Object> fmt(String itag, String url, int len) => {
      'itag': itag,
      'url': url,
      'mimeType': 'video/mp4; codecs="avc1.4d401f"',
      'contentLength': '$len',
      'bitrate': 800000,
      'averageBitrate': 800000,
    };

void main() {
  late FakeCdn cdn;

  setUpAll(() async {
    CtAhead.baseDirOverride = await Directory.systemTemp.createTemp('ct_ahead_test');
    CtAhead.port = CtHlsLocal.port;
    await CtAhead.ready();
  });

  setUp(() async {
    cdn = FakeCdn(3 * CtAhead.chunk + 123456);
    await cdn.start();
  });

  tearDown(() async {
    await CtAhead.resetForTests();
    await cdn.srv.close(force: true);
  });

  test('плеер получает байты с диска; запас качается вперёд', () async {
    final local = CtAhead.localUrl('v1', fmt('135', cdn.url('v'), cdn.data.length), const {});
    final to = 2 * CtAhead.chunk + 5000;
    final got = await get(local, range: 'bytes=1000-$to');
    expect(got, Uint8List.sublistView(cdn.data, 1000, to + 1));
    final s = CtAhead.stream('v1', '135')!;
    await until(() => s.complete);
    expect(CtAhead.aheadOf('v1', '135'), closeTo((cdn.data.length - 2 * CtAhead.chunk) * 8 / 800000, 0.01),
        reason: 'запас — от куска, который читает плеер, до конца файла');
    // конец файла — короткий последний кусок
    final tail = await get(local, range: 'bytes=${cdn.data.length - 10}-');
    expect(tail, Uint8List.sublistView(cdn.data, cdn.data.length - 10));
    expect(CtAhead.offline, isFalse);
  });

  test('сеть пропала — «нет сети», повторы без ограничения; появилась — качает дальше', () async {
    cdn.down = true;
    CtAhead.localUrl('v2', fmt('135', cdn.url('v'), cdn.data.length), const {});
    final s = CtAhead.stream('v2', '135')!;
    s.readAt(0);
    await until(() => CtAhead.offline);
    final before = cdn.requests;
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(cdn.requests, greaterThan(before), reason: 'пока сети нет, попытки продолжаются');
    cdn.down = false;
    await until(() => !CtAhead.offline && s.complete);
    expect(await s.chunkData(0, wait: const Duration(seconds: 1)), Uint8List.sublistView(cdn.data, 0, CtAhead.chunk));
  });

  test('ссылка просрочена (403) — берётся свежая, скачанное остаётся', () async {
    var asked = 0;
    CtAhead.onExpired = (id, itag) async {
      asked++;
      return cdn.url('new');
    };
    CtAhead.localUrl('v3', fmt('135', cdn.url('old'), cdn.data.length), const {});
    final s = CtAhead.stream('v3', '135')!;
    s.readAt(0);
    await until(() => s.complete);
    expect(asked, greaterThan(0));
    expect(s.url, endsWith('/new'));
    expect(CtAhead.offline, isFalse, reason: 'просроченная ссылка — не отсутствие сети');
  });

  test('доля времени со связью и скорость с учётом провалов', () {
    final m = CtNetMeter();
    var t = DateTime(2027, 1, 1, 12);
    m.now = () => t;
    m.reset();
    m.transfer(4 << 20, const Duration(seconds: 4)); // ~8,4 Мбит/с
    t = t.add(const Duration(minutes: 5));
    m.setOffline(true);
    t = t.add(const Duration(minutes: 2, seconds: 30));
    m.setOffline(false);
    t = t.add(const Duration(seconds: 30));
    expect(m.availability, closeTo(1 - 150 / 480, 0.01));
    expect(m.effective, closeTo(m.rate * (1 - 150 / 480), m.rate * 0.02));
    expect(m.hadOutageWithin(const Duration(minutes: 5)), isTrue);
  });

  group('качество при запасе на диске', () {
    final ladder = {360: 700000, 480: 1200000, 720: 2500000, 1080: 4500000};
    final t0 = DateTime(2027);

    test('начальное — с запасом по скорости; скорость неизвестна — 480p', () {
      expect(CtAheadQuality.initial(ladder, 4000000), 720);
      expect(CtAheadQuality.initial(ladder, 0), 480);
      expect(CtAheadQuality.initial(ladder, 100000), 360);
      expect(CtAheadQuality.initial(ladder, 9000000, cap: 720), 720);
    });

    test('в среднем не успеваем — вниз до подходящего; без сети — не трогаем', () {
      final q = CtAheadQuality();
      int? d({required int eff, required double ahead, bool off = false, int cur = 1080, DateTime? now}) => q.decide(
          now: now ?? t0,
          current: cur,
          ladder: ladder,
          effective: eff,
          raw: eff * 2,
          ahead: ahead,
          window: 600,
          offline: off,
          preferred: 1080);
      expect(d(eff: 2000000, ahead: 100, off: true), isNull);
      expect(d(eff: 2000000, ahead: 100), 480, reason: '2 Мбит/с в среднем: 480p (1,2 × 1,3 ≤ 2)');
      expect(d(eff: 2000000, ahead: 500), isNull, reason: 'запас ещё большой — не спешим');
    });

    test('запас кончается и качается медленнее просмотра — сразу ступенью ниже', () {
      final q = CtAheadQuality()..changed(t0);
      final r = q.decide(
          now: t0.add(const Duration(seconds: 25)),
          current: 720,
          ladder: ladder,
          effective: 0,
          raw: 1500000,
          ahead: 10,
          window: 600,
          offline: false,
          preferred: 1080);
      expect(r, 480);
    });

    test('вверх — только когда запас почти полон и скорость держится 2 минуты', () {
      final q = CtAheadQuality();
      int? d(Duration at, {double ahead = 580}) => q.decide(
          now: t0.add(at),
          current: 480,
          ladder: ladder,
          effective: 5000000,
          raw: 8000000,
          ahead: ahead,
          window: 600,
          offline: false,
          preferred: 1080);
      expect(d(Duration.zero), isNull);
      expect(d(const Duration(seconds: 60)), isNull);
      expect(d(const Duration(seconds: 125)), 720);
      final q2 = CtAheadQuality();
      expect(
          q2.decide(
              now: t0,
              current: 720,
              ladder: ladder,
              effective: 9e7.toInt(),
              raw: 9e7.toInt(),
              ahead: 590,
              window: 600,
              offline: false,
              preferred: 720),
          isNull,
          reason: 'выше выбранного не поднимаем');
    });
  });

  test('сменили качество: прежнее отдаётся по запросу, но без запаса вперёд', () async {
    final big = FakeCdn(40 * CtAhead.chunk);
    await big.start();
    try {
      final a = CtAhead.localUrl('v4', fmt('135', big.url('a'), big.data.length), const {});
      CtAhead.localUrl('v4', fmt('136', big.url('b'), big.data.length), const {});
      CtAhead.setActiveVideo('v4', '136');
      final got = await get(a, range: 'bytes=0-1000');
      expect(got, Uint8List.sublistView(big.data, 0, 1001), reason: 'плеер дочитывает прежнее качество');
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(CtAhead.stream('v4', '135')!.aheadChunks, lessThan(20), reason: 'запас вперёд для него не качается');
    } finally {
      await big.srv.close(force: true);
    }
  });
}
