import 'dart:convert';

import 'package:cloudtube/cloudtube/yt_account.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  test('youtube.com/tv: версия клиента, скрипт плеера ТВ, sts, ответ player TVHTML5', () async {
    final tv = await http.get(Uri.parse('https://www.youtube.com/tv'),
        headers: {'User-Agent': CtYtAccount.tvUserAgent, 'Accept-Language': 'ru'});
    final body = tv.body.replaceAll(r'\/', '/');
    final ver = RegExp(r'"INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)"').firstMatch(tv.body)?.group(1);
    final p = RegExp(r'(/s/player/[0-9a-zA-Z_-]+/[^"\s]*?tv-player[^"\s]*?\.js)').firstMatch(body)?.group(1);
    print('tv page ${tv.statusCode} len ${tv.body.length} ver=$ver player=$p');
    for (final m in RegExp(r'/s/player/[^"\s]+?\.js').allMatches(body).take(8)) {
      print('  js: ${m.group(0)}');
    }
    final api = await http.get(Uri.parse('https://www.youtube.com/iframe_api'));
    final id = RegExp(r'player\\?/([0-9a-zA-Z_-]{6,})\\?/').firstMatch(api.body)?.group(1);
    print('iframe player id $id');
    final u = p != null ? 'https://www.youtube.com$p' : 'https://www.youtube.com/s/player/$id/tv-player-ias.vflset/tv-player-ias.js';
    final js = await http.get(Uri.parse(u));
    final sts = RegExp(r'(?:signatureTimestamp|sts)\s*:\s*(\d{5})').firstMatch(js.body)?.group(1);
    print('player js $u → ${js.statusCode}, len ${js.body.length}, sts=$sts');
    for (final v in [ver, CtYtAccount.tvClientVersion]) {
      if (v == null) continue;
      final r = await http.post(Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false'),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': CtYtAccount.tvUserAgent,
            'X-Youtube-Client-Name': '7',
            'X-Youtube-Client-Version': v,
            'Origin': 'https://www.youtube.com',
          },
          body: jsonEncode({
            'context': {
              'client': {'clientName': 'TVHTML5', 'clientVersion': v, 'hl': 'ru', 'gl': 'RU', 'userAgent': CtYtAccount.tvUserAgent}
            },
            'videoId': 'dQw4w9WgXcQ',
            'contentCheckOk': true,
            'racyCheckOk': true,
            if (sts != null)
              'playbackContext': {
                'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS', 'signatureTimestamp': int.parse(sts)}
              },
          }));
      final j = jsonDecode(r.body) as Map;
      final ps = j['playabilityStatus'] as Map?;
      final sd = j['streamingData'] as Map?;
      final af = (sd?['adaptiveFormats'] as List?) ?? const [];
      print('player v=$v → ${r.statusCode} ${ps?['status']} ${ps?['reason'] ?? ''} '
          'adaptive=${af.length} cipher=${af.where((f) => (f as Map)['signatureCipher'] != null).length}');
    }
  });
}
