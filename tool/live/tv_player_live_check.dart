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
    // варианты: (версия клиента, UA, адрес плеера для sts и n)
    final es6 = 'https://www.youtube.com${(pu ?? '').replaceAll(r'\/', '/')}';
    final id = RegExp(r'/s/player/([^/]+)/').firstMatch(es6)?.group(1);
    final web = 'https://www.youtube.com/s/player/$id/player_ias.vflset/en_US/base.js';
    const cobalt1 = 'Mozilla/5.0 (DirectFB; Linux x86_64) Cobalt/4.13031-qa (unlike Gecko) Starboard/1';
    final variants = [
      ('TV7+tcl', '7.20260901.15.00', ua, jsUrl),
      ('TV7+es6', '7.20260901.15.00', ua, es6),
      ('DOWNGRADED+web', '5.20260901', cobalt1, web),
      ('DOWNGRADED+es6', '5.20260901', cobalt1, es6),
    ];
    final deno = Platform.environment['DENO'];
    final solver = deno == null ? null : await DenoEJSSolver.init(denoExe: deno);
    for (final (name, ver, agent, playerUrl) in variants) {
      final pj = await http.get(Uri.parse(playerUrl));
      final st = RegExp(r'signatureTimestamp:(\d+)').firstMatch(pj.body)?.group(1);
      final r = await http.post(Uri.parse('https://www.youtube.com/youtubei/v1/player'),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': agent,
            'X-Youtube-Client-Name': '7',
            'X-Youtube-Client-Version': ver,
            if (visitor != null) 'X-Goog-Visitor-Id': visitor,
          },
          body: jsonEncode({
            'context': {
              'client': {
                'clientName': 'TVHTML5',
                'clientVersion': ver,
                'clientScreen': 'WATCH',
                'userAgent': agent,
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
                if (st != null) 'signatureTimestamp': int.parse(st),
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
      final urls = af.where((f) => (f as Map)['url'] != null).toList();
      final ciph = af.where((f) => (f as Map)['signatureCipher'] != null).toList();
      print('[$name] sts=$st → ${ps?['status']} ${ps?['reason'] ?? ''} adaptive=${af.length} url=${urls.length} cipher=${ciph.length} '
          'sabr=${(j['streamingData'] as Map?)?['serverAbrStreamingUrl'] != null} hls=${(j['streamingData'] as Map?)?['hlsManifestUrl'] != null}');
      Map? f = urls.isNotEmpty ? urls.first as Map : (ciph.isNotEmpty ? ciph.first as Map : null);
      if (f == null || solver == null) continue;
      String raw;
      String? s, sp;
      if (f['url'] != null) {
        raw = f['url'] as String;
      } else {
        final q = Uri.splitQueryString(f['signatureCipher'] as String);
        raw = q['url']!;
        s = q['s'];
        sp = q['sp'] ?? 'signature';
      }
      final u = Uri.parse(raw);
      final n = u.queryParameters['n'];
      try {
        final res = await solver.solveBulk(playerUrl, {
          if (n != null) JSChallengeType.n: [n],
          if (s != null) JSChallengeType.sig: [s],
        });
        final qp = {...u.queryParameters, 'range': '0-9999'};
        if (n != null && res[n] != null) qp['n'] = res[n]!;
        if (s != null && res[s] != null) qp[sp!] = res[s]!;
        final g = await http.get(u.replace(queryParameters: qp), headers: {'User-Agent': agent});
        print('[$name] n ${n != null ? (res[n] != null ? 'решён' : 'НЕ решён') : 'нет'}, sig ${s != null ? (res[s] != null ? 'решён' : 'НЕ решён') : 'нет'} → поток ${g.statusCode}, ${g.bodyBytes.length} байт');
      } catch (e) {
        print('[$name] solver error: $e');
      }
    }
    solver?.dispose();
  }, timeout: const Timeout(Duration(minutes: 4)));
}
