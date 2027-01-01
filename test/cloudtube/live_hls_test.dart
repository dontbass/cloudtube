import 'dart:convert';
import 'dart:io';

import 'package:cloudtube/cloudtube/hls_local.dart';
import 'package:cloudtube/cloudtube/live_hls.dart';
import 'package:flutter_test/flutter_test.dart';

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
  test('трансляция без манифеста: мастер (качества + звук) и плейлисты с последними фрагментами', () async {
    var t = DateTime(2027, 1, 1, 12);
    CtLiveHls.now = () => t;
    CtLiveHls.head = (url, h) async => 1000;
    final formats = [
      {'itag': 140, 'mimeType': 'audio/mp4; codecs="mp4a.40.2"', 'bitrate': 130000, 'url': 'https://rr.googlevideo.com/a?x=1', 'targetDurationSec': 5},
      {'itag': 136, 'mimeType': 'video/mp4; codecs="avc1.4d401f"', 'bitrate': 2500000, 'width': 1280, 'height': 720, 'fps': 30, 'url': 'https://rr.googlevideo.com/v136?x=1', 'targetDurationSec': 5},
      {'itag': 135, 'mimeType': 'video/mp4; codecs="avc1.4d401e"', 'bitrate': 1200000, 'width': 854, 'height': 480, 'url': 'https://rr.googlevideo.com/v135?x=1', 'targetDurationSec': 5},
      {'itag': 248, 'mimeType': 'video/webm; codecs="vp9"', 'bitrate': 2000000, 'width': 1920, 'height': 1080, 'url': 'https://rr.googlevideo.com/v248?x=1'},
    ];
    final url = await CtLiveHls.master('L1', formats, (_) => const {}, await CtHlsLocal.port());
    expect(url, isNotNull);
    final master = await fetch(url!);
    expect(master, contains('#EXT-X-MEDIA:TYPE=AUDIO'));
    expect(RegExp('#EXT-X-STREAM-INF').allMatches(master).length, 2, reason: 'только AVC: 480p и 720p');
    expect(master, contains('CODECS="avc1.4d401f,mp4a.40.2"'));

    final v = await fetch(url.replaceFirst('master.m3u8', '136.m3u8'));
    expect(v, contains('#EXT-X-TARGETDURATION:5'));
    expect(v, contains('#EXT-X-MEDIA-SEQUENCE:995'));
    expect(v, contains('https://rr.googlevideo.com/v136?x=1&sq=1000'));
    expect(v, isNot(contains('#EXT-X-ENDLIST')), reason: 'трансляция идёт');

    t = t.add(const Duration(seconds: 21)); // ещё 4 фрагмента, с запасом в один — 3
    final v2 = await fetch(url.replaceFirst('master.m3u8', '136.m3u8'));
    expect(v2, contains('&sq=1003'));
    expect(v2, isNot(contains('&sq=1004')));
  });

  test('номер последнего фрагмента не получен — null (ошибка, а не пустой экран)', () async {
    CtLiveHls.head = (url, h) async => null;
    final r = await CtLiveHls.master('L2', [
      {'itag': 140, 'mimeType': 'audio/mp4; codecs="mp4a.40.2"', 'url': 'https://a'},
      {'itag': 136, 'mimeType': 'video/mp4; codecs="avc1.4d401f"', 'height': 720, 'width': 1280, 'url': 'https://v'},
    ], (_) => const {}, await CtHlsLocal.port());
    expect(r, isNull);
  });

  test('в дороге: отставание 2 минуты (если есть перемотка) и фрагменты на него с запасом', () async {
    final t = DateTime(2027, 1, 1, 12);
    CtLiveHls.now = () => t;
    CtLiveHls.head = (url, h) async => 5000;
    List<Map<String, Object>> fm(int dvr) => [
          {'itag': 140, 'mimeType': 'audio/mp4; codecs="mp4a.40.2"', 'url': 'https://a?x', 'targetDurationSec': 5, 'maxDvrDurationSec': dvr},
          {'itag': 136, 'mimeType': 'video/mp4; codecs="avc1.4d401f"', 'height': 720, 'width': 1280, 'url': 'https://v?x', 'targetDurationSec': 5, 'maxDvrDurationSec': dvr},
        ];
    CtLiveHls.delay = 120;
    try {
      final url = await CtLiveHls.master('D1', fm(43200), (_) => const {}, await CtHlsLocal.port());
      final p = await fetch(url!.replaceFirst('master.m3u8', '136.m3u8'));
      expect(p, contains('#EXT-X-START:TIME-OFFSET=-120'));
      expect(RegExp('#EXTINF').allMatches(p).length, 48, reason: '(120 + 120) / 5');
      // без перемотки отставание не даём — иначе фрагментов уже нет
      final url2 = await CtLiveHls.master('D2', fm(0), (_) => const {}, await CtHlsLocal.port());
      final p2 = await fetch(url2!.replaceFirst('master.m3u8', '136.m3u8'));
      expect(p2, isNot(contains('EXT-X-START')));
      expect(RegExp('#EXTINF').allMatches(p2).length, 6);
    } finally {
      CtLiveHls.delay = 0;
    }
  });
}
