import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/js_challenge.dart';
import 'package:youtube_explode_dart/solvers.dart';

const ua = 'Mozilla/5.0 (Linux armeabi-v7a; Android 7.1.2; Fire OS 6.0) Cobalt/22.lts.3.306369-gold (unlike Gecko) '
    'v8/8.8.278.8-jit gles Starboard/13, Amazon_ATV_mediatek8695_2019/NS6294 (Amazon, AFTMM, Wireless) '
    'com.amazon.firetv.youtube/22.3.r2.v66.0';

void main() {
  test('схема SmartTube: tv_config → плеер TCL → sts → player TVHTML5 → n', () async {
    final cfg = await http.get(Uri.parse('https://www.youtube.com/tv_config?action_get_config=true&client=lb4&theme=cl'),
        headers: {'User-Agent': ua});
    final cb = cfg.body;
    final js = RegExp(r'"WEB_PLAYER_CONTEXT_CONFIG_ID_LIVING_ROOM_WATCH":\{.*?"jsUrl":"(.*?)"').firstMatch(cb)?.group(1);
    print('tv_config ${cfg.statusCode} len ${cb.length} jsUrl=$js challengeKey=${RegExp(r'"challengeRequestKey":"(.*?)"').hasMatch(cb)}');
    final tv = await http.get(Uri.parse('https://www.youtube.com/tv'), headers: {'User-Agent': ua});
    final visitor = RegExp(r'"visitorData":"(.*?)"').firstMatch(tv.body)?.group(1);
    final lrId = RegExp(r'"LIVING_ROOM_PO_TOKEN_ID":"(.*?)"').firstMatch(tv.body)?.group(1)?.replaceAll(r'\u003d', '=');
    final pu = RegExp(r'"player_url":"(.*?)"').firstMatch(tv.body)?.group(1);
    print('tv page visitor=${visitor != null} lrId=$lrId player_url=$pu');
    var jsUrl = (js ?? pu ?? '').replaceAll(r'\/', '/');
    if (jsUrl.startsWith('/')) jsUrl = 'https://www.youtube.com$jsUrl';
    final p = await http.get(Uri.parse(jsUrl));
    final sts = RegExp(r'signatureTimestamp:(\d+)').firstMatch(p.body)?.group(1);
    print('player $jsUrl ${p.statusCode} len ${p.body.length} sts=$sts');
    final r = await http.post(Uri.parse('https://www.youtube.com/youtubei/v1/player'),
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': ua,
          'X-Youtube-Client-Name': '7',
          'X-Youtube-Client-Version': '7.20260901.15.00',
          if (visitor != null) 'X-Goog-Visitor-Id': visitor,
        },
        body: jsonEncode({
          'context': {
            'client': {
              'clientName': 'TVHTML5',
              'clientVersion': '7.20260901.15.00',
              'clientScreen': 'WATCH',
              'userAgent': ua,
              'browserName': 'Cobalt',
              'browserVersion': '22.lts.3.306369-gold',
              if (lrId != null) 'tvAppInfo': {'livingRoomPoTokenId': lrId},
              'acceptLanguage': 'ru',
              'acceptRegion': 'RU',
              'utcOffsetMinutes': '180',
              if (visitor != null) 'visitorData': visitor,
            },
            'user': {'enableSafetyMode': false, 'lockedSafetyMode': false},
          },
          'playbackContext': {
            'contentPlaybackContext': {
              'html5Preference': 'HTML5_PREF_WANTS',
              'lactMilliseconds': 60000,
              'isInlinePlaybackNoAd': true,
              'signatureTimestamp': int.parse(sts!),
            },
            'devicePlaybackCapabilities': {'supportsVp9Encoding': true, 'supportXhr': false},
          },
          'racyCheckOk': true,
          'contentCheckOk': true,
          'videoId': 'dQw4w9WgXcQ',
        }));
    final j = jsonDecode(r.body) as Map;
    final ps = j['playabilityStatus'] as Map?;
    final af = ((j['streamingData'] as Map?)?['adaptiveFormats'] as List?) ?? const [];
    final withUrl = af.where((f) => (f as Map)['url'] != null).toList();
    print('player → ${r.statusCode} ${ps?['status']} ${ps?['reason'] ?? ''} adaptive=${af.length} url=${withUrl.length} '
        'cipher=${af.where((f) => (f as Map)['signatureCipher'] != null).length} sabr=${(j['streamingData'] as Map?)?['serverAbrStreamingUrl'] != null}');
    if (withUrl.isEmpty) return;
    final u = Uri.parse((withUrl.first as Map)['url'] as String);
    final n = u.queryParameters['n'];
    print('first url n=$n itag=${(withUrl.first as Map)['itag']}');
    final deno = Platform.environment['DENO'];
    if (n != null && deno != null) {
      final solver = await DenoEJSSolver.init(denoExe: deno);
      try {
        final res = await solver.solveBulk(jsUrl, {JSChallengeType.n: [n]});
        print('n solved: $n → ${res[n]}');
        final fixed = u.replace(queryParameters: {...u.queryParameters, 'n': res[n] ?? n, 'range': '0-9999'});
        final h = await http.get(fixed, headers: {'User-Agent': ua});
        print('stream GET with solved n → ${h.statusCode}, ${h.bodyBytes.length} bytes');
        final h2 = await http.get(u.replace(queryParameters: {...u.queryParameters, 'range': '0-9999'}), headers: {'User-Agent': ua});
        print('stream GET without solving → ${h2.statusCode}, ${h2.bodyBytes.length} bytes');
      } catch (e) {
        print('solver error: $e');
      }
      solver.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
