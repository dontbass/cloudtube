import 'package:cloudtube/downloads/download_pick.dart';
import 'package:cloudtube/videos/models/adaptive_format.dart';
import 'package:flutter_test/flutter_test.dart';

AdaptiveFormat v(String itag, String mime, int h, {int br = 1000, String? label, int clen = 100}) =>
    AdaptiveFormat(null, '$br', null, 'https://g/$itag', itag, mime, '$clen', '0', 'RECTANGULAR', null, null,
        label ?? '${h}p', '${h}p');

AdaptiveFormat a(String itag, String mime, {int br = 128000, Map<String, dynamic>? track, int clen = 10}) =>
    AdaptiveFormat(null, '$br', null, 'https://g/$itag', itag, mime, '$clen', '0', 'RECTANGULAR', null, null, null,
        null)
      ..audioTrack = track;

const avc = 'video/mp4; codecs="avc1.640028"';
const vp9 = 'video/webm; codecs="vp9"';
const av1 = 'video/mp4; codecs="av01.0.08M.08"';
const opus = 'audio/webm; codecs="opus"';
const aac = 'audio/mp4; codecs="mp4a.40.2"';

void main() {
  test('VP9 только до 360p, H.264 до 1080p — качается 1080p H.264 со звуком AAC', () {
    final f = [
      v('243', vp9, 360),
      v('134', avc, 360),
      v('136', avc, 720),
      v('137', avc, 1080),
      v('399', av1, 1080),
      a('251', opus),
      a('140', aac),
    ];
    final p = ctPickDownload(f, 1080)!;
    expect(p.video.itag, '137');
    expect(p.mp4, isTrue);
    expect(p.audio.itag, '140');
    expect(ctDownloadHeights(f), [1080, 720, 360]);
    expect(ctPickDownload(f, 720)!.video.itag, '136');
    expect(ctPickDownload(f, 360)!.video.itag, '243'); // на одной высоте — VP9
    expect(ctPickDownload(f, 360)!.audio.itag, '251');
  });

  test('VP9 нет совсем (как у ролика 1С) — предлагаются качества H.264', () {
    final f = [v('134', avc, 360), v('136', avc, 720), v('137', avc, 1080), a('140', aac), a('251', opus)];
    expect(ctDownloadHeights(f), [1080, 720, 360]);
    expect(ctPickDownload(f, 1080)!.mp4, isTrue);
  });

  test('VP9 и H.264 одной высоты — VP9 (WebM), как раньше', () {
    final f = [v('137', avc, 1080), v('248', vp9, 1080), a('140', aac), a('251', opus)];
    final p = ctPickDownload(f, 1080)!;
    expect(p.video.itag, '248');
    expect(p.mp4, isFalse);
    expect(p.audio.itag, '251');
  });

  test('без AAC H.264 не берётся (склеить не с чем)', () {
    final f = [v('243', vp9, 360), v('137', avc, 1080), a('251', opus)];
    expect(ctDownloadHeights(f), [360]);
    expect(ctPickDownload(f, 1080)!.video.itag, '243');
  });

  test('выбрано выше, чем есть, или ниже всех — берётся ближайшее', () {
    final f = [v('136', avc, 720), v('137', avc, 1080), a('140', aac)];
    expect(ctPickDownload(f, 2160)!.video.itag, '137');
    expect(ctPickDownload(f, 144)!.video.itag, '136');
  });

  test('HDR и 60 к/с: на одной высоте без HDR, с большим битрейтом', () {
    final f = [
      v('337', 'video/webm; codecs="vp09.02.51.10"', 1080, br: 9000, label: '1080p60 HDR'),
      v('303', vp9, 1080, br: 5000, label: '1080p60'),
      v('248', vp9, 1080, br: 3000),
      a('251', opus),
    ];
    expect(ctPickDownload(f, 1080)!.video.itag, '303');
  });

  test('дубляж: звук — оригинальная дорожка, а не дубляж с большим битрейтом', () {
    final f = [
      v('137', avc, 1080),
      a('140', aac, br: 200000, track: {'displayName': 'Русский - dubbed-auto', 'audioIsDefault': false}),
      a('140', aac, br: 130000, track: {'displayName': 'English - original', 'audioIsDefault': true}),
    ];
    expect(ctPickDownload(f, 1080)!.audio.audioTrack!['displayName'], 'English - original');
  });

  test('потоки без ссылки и без высоты пропускаются; без видео — null', () {
    final noUrl = AdaptiveFormat(null, '1', null, '', '137', avc, '1', '0', 'R', null, null, '1080p', '1080p');
    expect(ctPickDownload([noUrl, a('140', aac)], 1080), isNull);
    expect(ctDownloadHeights([a('251', opus)]), isEmpty);
  });
}
