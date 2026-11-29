import 'dart:convert';

import 'package:cloudtube/cloudtube/hls_local.dart';
import 'package:flutter_test/flutter_test.dart';

String _decode(String proxied) {
  final seg = Uri.parse(proxied).pathSegments;
  return utf8.decode(base64Url.decode(base64Url.normalize(seg.last)));
}

void main() {
  test('плейлист через прокси: все ссылки на 127.0.0.1, относительные — от адреса плейлиста', () async {
    const master = '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="audio/index.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,AUDIO="a"\n'
        'https://manifest.googlevideo.com/api/manifest/hls_playlist/id/1/index.m3u8\n';
    final out = await CtHlsLocal.rewritePlaylist(master, 'https://manifest.googlevideo.com/api/manifest/hls_variant/x/', 'UA');
    final lines = out.split('\n');
    expect(lines.first, '#EXTM3U');
    final uri = RegExp(r'URI="([^"]+)"').firstMatch(lines[1])!.group(1)!;
    expect(uri, startsWith('http://127.0.0.1:'));
    expect(_decode(uri), 'https://manifest.googlevideo.com/api/manifest/hls_variant/x/audio/index.m3u8');
    expect(lines[3], startsWith('http://127.0.0.1:'));
    expect(_decode(lines[3]), 'https://manifest.googlevideo.com/api/manifest/hls_playlist/id/1/index.m3u8');
  });
}
