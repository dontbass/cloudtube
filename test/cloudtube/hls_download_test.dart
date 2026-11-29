import 'package:cloudtube/cloudtube/hls_download.dart';
import 'package:flutter_test/flutter_test.dart';

const master = '#EXTM3U\n'
    '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="en",DEFAULT=YES,URI="audio/en.m3u8"\n'
    '#EXT-X-STREAM-INF:BANDWIDTH=300,CODECS="avc1.4d401e,mp4a.40.2",RESOLUTION=640x360\n'
    'v360.m3u8\n'
    '#EXT-X-STREAM-INF:BANDWIDTH=2000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080\n'
    'v1080.m3u8\n'
    '#EXT-X-STREAM-INF:BANDWIDTH=9000,CODECS="vp09.00.51.08",RESOLUTION=3840x2160,AUDIO="a"\n'
    'v2160.m3u8\n';

void main() {
  final base = Uri.parse('https://manifest.googlevideo.com/m/');
  test('вариант с видео и звуком вместе: лучший не выше потолка', () {
    expect(ctHlsMuxedVariant(master, base, 1080), 'https://manifest.googlevideo.com/m/v1080.m3u8');
    expect(ctHlsMuxedVariant(master, base, 720), 'https://manifest.googlevideo.com/m/v360.m3u8');
    expect(ctHlsMuxedVariant(master, base, 144), 'https://manifest.googlevideo.com/m/v360.m3u8');
  });

  test('звук: основная дорожка', () {
    expect(ctHlsAudioPlaylist(master, base), 'https://manifest.googlevideo.com/m/audio/en.m3u8');
  });

  test('куски по порядку, инициализирующий — первым', () {
    const pl = '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:5,\nseg1.m4s\n#EXTINF:5,\nhttps://x/seg2.m4s\n#EXT-X-ENDLIST\n';
    expect(ctHlsSegments(pl, base),
        ['https://manifest.googlevideo.com/m/init.mp4', 'https://manifest.googlevideo.com/m/seg1.m4s', 'https://x/seg2.m4s']);
  });
}
