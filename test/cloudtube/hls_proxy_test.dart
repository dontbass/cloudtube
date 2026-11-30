import 'package:cloudtube/cloudtube/hls_local.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('плейлист через прокси: короткие адреса с расширением, вид ссылки — по тегу', () async {
    const variant = '#EXTM3U\n'
        '#EXT-X-TARGETDURATION:5\n'
        '#EXTINF:5.0,\n'
        'https://rr2---sn-x.googlevideo.com/videoplayback/id/1/itag/604/file/seg.ts\n'
        '#EXTINF:5.0,\n'
        'https://rr2---sn-x.googlevideo.com/videoplayback/id/1/sq/2\n';
    final v = (await CtHlsLocal.rewritePlaylist(variant, 'https://manifest.googlevideo.com/x/index.m3u8', 'UA')).split('\n');
    expect(v[3], matches(RegExp(r'^http://127\.0\.0\.1:\d+/g/[0-9a-f]{16}/\d+\.ts$')));
    expect(v[5], endsWith('.ts')); // без расширения у YouTube — .ts

    const master = '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="audio/index.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,AUDIO="a"\n'
        'https://manifest.googlevideo.com/api/manifest/hls_playlist/id/1/index.m3u8\n'
        '#EXT-X-I-FRAME-STREAM-INF:URI="iframe.m3u8"\n';
    final m = (await CtHlsLocal.rewritePlaylist(master, 'https://manifest.googlevideo.com/v/', 'UA')).split('\n');
    expect(RegExp(r'URI="([^"]+)"').firstMatch(m[1])!.group(1), endsWith('.m3u8'));
    expect(m[3], endsWith('.m3u8'));
    expect(m.any((l) => l.contains('I-FRAME')), isFalse);
  });

  test('один вариант: лучший не выше потолка, звук остаётся', () {
    const master = '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="a.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=100,RESOLUTION=640x360\n'
        'v360.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=900,RESOLUTION=1920x1080,FRAME-RATE=60\n'
        'v1080p60.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=700,RESOLUTION=1920x1080,FRAME-RATE=30\n'
        'v1080.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2000,RESOLUTION=3840x2160\n'
        'v2160.m3u8\n';
    final out = ctHlsOneVariant(master, 1080);
    expect(out, contains('v1080.m3u8'));
    expect(out, isNot(contains('v1080p60.m3u8')));
    expect(out, isNot(contains('v2160.m3u8')));
    expect(out, contains('a.m3u8'));
  });
}
