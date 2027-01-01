import 'dart:convert';
import 'dart:io';

import 'package:cloudtube/cloudtube/hls_local.dart';
import 'package:cloudtube/cloudtube/net_player.dart';
import 'package:cloudtube/player/core/recovery.dart';
import 'package:cloudtube/player/core/watchdog.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object> fmt(int itag, int h, String mime, int br, {int fps = 30}) => {
      'itag': itag,
      'height': h,
      'width': h * 16 ~/ 9,
      'fps': fps,
      'bitrate': br,
      'mimeType': mime,
      'url': 'https://rr.googlevideo.com/v$itag?a=1&b=2',
      'initRange': {'start': '0', 'end': '700'},
      'indexRange': {'start': '701', 'end': '2000'},
    };

const avc = 'video/mp4; codecs="avc1.640028"';
const vp9 = 'video/webm; codecs="vp9"';
const aac = 'audio/mp4; codecs="mp4a.40.2"';

Future<String> fetch(String url) async {
  final c = HttpClient();
  try {
    final r = await (await c.getUrl(Uri.parse(url))).close();
    return await r.transform(utf8.decoder).join();
  } finally {
    c.close(force: true);
  }
}

void main() {
  final bitrates = {360: 700000, 480: 1200000, 720: 2500000, 1080: 4500000};

  group('подсказка «вернуть качество»', () {
    test('лучшее качество, на которое хватает скорости с запасом, не выше выбранного', () {
      expect(CtQualityAdvisor.target(current: 480, preferred: 1080, bitrates: bitrates, estimate: 4000000), 720);
      expect(CtQualityAdvisor.target(current: 480, preferred: 1080, bitrates: bitrates, estimate: 7000000), 1080);
      expect(CtQualityAdvisor.target(current: 480, preferred: 720, bitrates: bitrates, estimate: 9000000), 720,
          reason: 'выше выбранного пользователем не предлагаем');
    });

    test('скорости мало, она не измерена или повышать некуда — ничего', () {
      expect(CtQualityAdvisor.target(current: 480, preferred: 1080, bitrates: bitrates, estimate: 3000000), isNull);
      expect(CtQualityAdvisor.target(current: 480, preferred: 1080, bitrates: bitrates, estimate: 0), isNull);
      expect(CtQualityAdvisor.target(current: 1080, preferred: 1080, bitrates: bitrates, estimate: 9e7.toInt()), isNull);
    });

    test('предлагаем, только когда скорость держится все замеры подряд', () {
      final a = CtQualityAdvisor(sustain: 3);
      int? feed(int est) => a.sample(current: 480, preferred: 1080, bitrates: bitrates, estimate: est);
      expect(feed(8000000), isNull);
      expect(feed(8000000), isNull);
      expect(feed(1000000), isNull, reason: 'провал скорости — счёт сначала');
      expect(feed(8000000), isNull);
      expect(feed(4000000), isNull);
      expect(feed(8000000), 720, reason: 'из устойчивых — наименьший');
    });

    test('понижать: долгая подгрузка и скорость ниже битрейта', () {
      final a = CtQualityAdvisor();
      expect(a.shouldLower(bufferingFor: const Duration(seconds: 5), estimate: 500000, currentBitrate: 4500000), isFalse);
      expect(a.shouldLower(bufferingFor: const Duration(seconds: 9), estimate: 2000000, currentBitrate: 4500000), isTrue);
      expect(a.shouldLower(bufferingFor: const Duration(seconds: 9), estimate: 9000000, currentBitrate: 4500000), isFalse,
          reason: 'скорость есть — ждём, а не теряем качество');
      expect(a.shouldLower(bufferingFor: const Duration(seconds: 9), estimate: 0, currentBitrate: null), isFalse);
      expect(a.shouldLower(bufferingFor: const Duration(seconds: 17), estimate: 0, currentBitrate: null), isTrue);
    });

    test('сводка плеера', () {
      final s = CtNetStats.fromMap({'estimate': 2400000, 'height': 720, 'ahead': 15000, 'transport': 'cronet'});
      expect(s.height, 720);
      expect(s.ahead, const Duration(seconds: 15));
      expect(s.transportLabel, 'HTTP/3');
      expect(CtNetStats.mbps(2400000), '2,4 Мбит/с');
    });
  });

  group('«Авто»: манифест с несколькими качествами', () {
    final formats = [
      fmt(137, 1080, avc, 4500000),
      fmt(299, 1080, avc, 6000000, fps: 60),
      fmt(248, 1080, vp9, 2600000),
      fmt(136, 720, avc, 2500000),
      fmt(135, 480, avc, 1200000),
      fmt(134, 360, avc, 700000),
      fmt(313, 2160, vp9, 12400000),
      fmt(140, 0, aac, 130000),
    ];
    setUp(() => CtDashLocal.remember('a1', formats, 600000));

    test('все высоты AVC до потолка (не выше 1080p), по возрастанию, одна дорожка звука', () async {
      final r = await CtDashLocal.buildAuto('a1', cap: 2160);
      expect(r, isNotNull);
      expect(r!.$2, 1080);
      expect(r.$4, 4);
      final mpd = await fetch(r.$1);
      final ids = RegExp(r'<Representation id="(\d+)"').allMatches(mpd).map((m) => m.group(1)).toList();
      expect(ids, ['134', '135', '136', '137', '140'], reason: '1080p — 30 к/с, VP9 и 4K не берём');
      expect(mpd, contains('a=1&amp;b=2'));
    });

    test('потолок ниже — меньше качеств; одно качество — не «Авто»', () async {
      expect((await CtDashLocal.buildAuto('a1', cap: 720))!.$4, 3);
      expect(await CtDashLocal.buildAuto('a1', cap: 360), isNull);
    });

    test('битрейты для подсказки', () {
      expect(CtDashLocal.bitrates('a1', cap: 1080), {1080: 4500000, 720: 2500000, 480: 1200000, 360: 700000});
      expect(CtDashLocal.bitrateOf('a1', '136'), 2500000);
    });
  });

  group('сторож: медленная сеть', () {
    test('буферизация с растущей загрузкой — не зависание', () {
      var buf = 0;
      final fails = <String>[];
      final w = CtPlaybackWatchdog(
          read: () => PlaybackSnapshot(
              initialized: true,
              playing: true,
              buffering: true,
              position: const Duration(seconds: 5),
              buffered: Duration(milliseconds: buf)),
          nudgePlay: () {},
          onFail: fails.add);
      for (var i = 0; i < 80; i++) {
        buf += 100; // данные идут медленно
        w.tick(const Duration(milliseconds: 500));
      }
      expect(fails, isEmpty);
      for (var i = 0; i < 30; i++) {
        w.tick(const Duration(milliseconds: 500));
      }
      expect(fails, hasLength(1), reason: 'данные перестали идти — через 12 с зависание');
    });

    test('терпеливый режим ждёт 45 с', () {
      final fails = <String>[];
      final w = CtPlaybackWatchdog(
          read: () => const PlaybackSnapshot(
              initialized: true, playing: true, buffering: true, position: Duration(seconds: 5)),
          nudgePlay: () {},
          onFail: fails.add)
        ..patient = true;
      for (var i = 0; i < 80; i++) {
        w.tick(const Duration(milliseconds: 500));
      }
      expect(fails, isEmpty, reason: '40 с — ещё ждём');
      for (var i = 0; i < 12; i++) {
        w.tick(const Duration(milliseconds: 500));
      }
      expect(fails, hasLength(1));
    });
  });

  test('восстановление в «Авто»: дважды тот же поток, затем ступенью ниже, потом сдаться', () {
    final p = CtRecoveryPolicy();
    final t = DateTime(2027);
    final got = [
      for (var i = 0; i < 7; i++)
        p.onFailure('x', tvDirect: false, auto: true, canLower: true, now: t.add(Duration(seconds: i)))
    ];
    expect(got, [
      CtRecovery.retrySame,
      CtRecovery.retrySame,
      CtRecovery.lowerQuality,
      CtRecovery.lowerQuality,
      CtRecovery.lowerQuality,
      CtRecovery.lowerQuality,
      CtRecovery.giveUp,
    ]);
  });

  test('сторож: ожидание сети — не сбой, сколько бы ни длилось', () {
    final fails = <String>[];
    var wait = true;
    final w = CtPlaybackWatchdog(
        read: () => PlaybackSnapshot(
            initialized: true, playing: true, buffering: true, position: const Duration(seconds: 5), netWait: wait),
        nudgePlay: () {},
        onFail: fails.add);
    for (var i = 0; i < 1200; i++) {
      w.tick(const Duration(milliseconds: 500)); // 10 минут без сети
    }
    expect(fails, isEmpty);
    wait = false;
    for (var i = 0; i < 30; i++) {
      w.tick(const Duration(milliseconds: 500));
    }
    expect(fails, hasLength(1), reason: 'сеть есть, а видео стоит — это уже зависание');
  });

  test('восстановление: терпеливый режим — вдвое больше попыток', () {
    final p = CtRecoveryPolicy();
    final t = DateTime(2027);
    final got = [
      for (var i = 0; i < 13; i++)
        p.onFailure('x', tvDirect: true, patient: true, canLower: true, now: t.add(Duration(seconds: i)))
    ];
    expect(got.where((a) => a == CtRecovery.giveUp), [CtRecovery.giveUp]);
    expect(got.last, CtRecovery.giveUp);
  });

  test('вертикальный ролик: качество по короткой стороне (1080×1920 — это 1080p)', () async {
    Map<String, Object> v(int itag, int w, int h, int br) => {
          'itag': itag, 'height': h, 'width': w, 'fps': 30, 'bitrate': br,
          'mimeType': 'video/mp4; codecs="avc1.640028"', 'url': 'https://rr.googlevideo.com/v$itag',
          'initRange': {'start': '0', 'end': '700'}, 'indexRange': {'start': '701', 'end': '2000'},
        };
    CtDashLocal.remember('vert', [
      v(137, 1080, 1920, 4000000),
      v(136, 720, 1280, 2000000),
      v(135, 480, 854, 1000000),
      {
        'itag': 140, 'height': 0, 'bitrate': 130000, 'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
        'url': 'https://rr.googlevideo.com/a',
        'initRange': {'start': '0', 'end': '600'}, 'indexRange': {'start': '601', 'end': '900'},
      },
    ], 60000);
    expect(CtDashLocal.avcLadder('vert').keys.toSet(), {1080, 720, 480});
    expect(CtDashLocal.isAvcUpTo1080('vert', '137'), isTrue);
  });
}
