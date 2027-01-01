import 'dart:convert';
import 'dart:isolate';

import 'package:logging/logging.dart';
import 'package:youtube_explode_dart/js_challenge.dart';

import 'net.dart';
import 'trace.dart';
import 'yt_account.dart';
import 'yt_js.dart';

final _log = Logger('CtYtTvPlayer');

/// Видео так же, как в SmartTube (MediaServiceCore, клиент TV_DOWNGRADED): запрос «player»
/// старой версии приложения YouTube для ТВ (TVHTML5 5.x, старый Cobalt). Он отдаёт обычные
/// ссылки на потоки (без SABR), принимает вход в аккаунт, и YouTube не требует для него
/// проверки «я не бот». Ссылки зашифрованы (подпись и n) — их расшифровывает решатель yt-dlp
/// во встроенном браузере на скрипте плеера ТВ (tv-player-es6) со страницы youtube.com/tv.
/// Проверено с сервера сборки: ссылки расшифрованы, поток отдаётся (200).
abstract final class CtYtTvPlayer {
  static const _version = '5.20260901';
  static const _ua = 'Mozilla/5.0 (DirectFB; Linux x86_64) Cobalt/4.13031-qa (unlike Gecko) Starboard/1';

  /// Для страницы youtube.com/tv — как у SmartTube (Fire TV): с ним страница отдаёт адрес плеера ТВ.
  static const _pageUa = 'Mozilla/5.0 (Linux armeabi-v7a; Android 7.1.2; Fire OS 6.0) Cobalt/22.lts.3.306369-gold '
      '(unlike Gecko) v8/8.8.278.8-jit gles Starboard/13, Amazon_ATV_mediatek8695_2019/NS6294 (Amazon, AFTMM, Wireless) '
      'com.amazon.firetv.youtube/22.3.r2.v66.0';

  static final _solver = CtWebViewEjsSolver();

  /// Обычные клиенты упёрлись в проверку «я не бот» — дальше сразу этот путь (как SmartTube
  /// запоминает удачного клиента), пока он сам не откажет.
  static bool preferred = false;

  static String? _playerUrl, _visitor;
  static int? _sts;
  static DateTime _at = DateTime(2000);

  /// Скрипт плеера ТВ, его signatureTimestamp и visitorData — со страницы youtube.com/tv (раз в 6 часов).
  static Future<(String, int, String?)> _player() async {
    if (_playerUrl != null && _sts != null && DateTime.now().difference(_at) < const Duration(hours: 6)) {
      return (_playerUrl!, _sts!, _visitor);
    }
    final tv = await ctHttp.get(Uri.parse('https://www.youtube.com/tv'), headers: {'User-Agent': _pageUa});
    // разбор страницы и скрипта плеера (2,5 МБ) — в отдельном потоке, чтобы не подвешивать интерфейс
    final tvBytes = tv.bodyBytes;
    final (rawUrl, visitor) = await Isolate.run(() {
      final body = utf8.decode(tvBytes, allowMalformed: true);
      return (
        RegExp(r'"player_url":"(.*?)"').firstMatch(body)?.group(1)?.replaceAll(r'\/', '/'),
        RegExp(r'"visitorData":"(.*?)"').firstMatch(body)?.group(1),
      );
    });
    var u = rawUrl;
    if (u == null || u.isEmpty) throw Exception('на странице youtube.com/tv нет адреса плеера');
    if (u.startsWith('/')) u = 'https://www.youtube.com$u';
    final jsBytes = (await ctHttp.get(Uri.parse(u))).bodyBytes;
    final (src, s) = await Isolate.run(() {
      final src = utf8.decode(jsBytes, allowMalformed: true);
      return (src, RegExp(r'signatureTimestamp:(\d+)').firstMatch(src)?.group(1));
    });
    if (s == null) throw Exception('в плеере ТВ нет signatureTimestamp');
    _solver.source(u, src);
    _playerUrl = u;
    _sts = int.parse(s);
    _visitor = visitor;
    _at = DateTime.now();
    CtTrace.mark('адаптер: плеер ТВ ${u.split('/s/player/').last}, sts $_sts');
    return (u, _sts!, visitor);
  }

  static Future<Map<String, dynamic>> _request(String id, int sts, String? visitor, String? token) async {
    final r = await ctHttp.post(Uri.parse('https://www.youtube.com/youtubei/v1/player'),
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': _ua,
          'X-Youtube-Client-Name': '7',
          'X-Youtube-Client-Version': _version,
          'Origin': 'https://www.youtube.com',
          'Referer': 'https://www.youtube.com/tv',
          if (visitor != null) 'X-Goog-Visitor-Id': visitor,
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'context': {
            'client': {
              'clientName': 'TVHTML5',
              'clientVersion': _version,
              'clientScreen': 'WATCH',
              'userAgent': _ua,
              'acceptLanguage': 'ru',
              'acceptRegion': 'RU',
              'utcOffsetMinutes': '${DateTime.now().timeZoneOffset.inMinutes}',
              if (visitor != null) 'visitorData': visitor,
            },
            'user': {'enableSafetyMode': false, 'lockedSafetyMode': false},
          },
          'playbackContext': {
            'contentPlaybackContext': {
              'html5Preference': 'HTML5_PREF_WANTS',
              'lactMilliseconds': 60000,
              'isInlinePlaybackNoAd': true,
              'signatureTimestamp': sts,
            },
            'devicePlaybackCapabilities': {'supportsVp9Encoding': true, 'supportXhr': false},
          },
          'racyCheckOk': true,
          'contentCheckOk': true,
          'videoId': id,
        }));
    return (await ctJsonDecodeBytes(r.bodyBytes)) as Map<String, dynamic>;
  }

  /// Заранее, в фоне: плеер ТВ и решатель (браузер + модули), чтобы первое видео не ждало.
  static Future<void> warmUp() async {
    try {
      final (u, _, _) = await _player();
      await _solver.warmUp(u);
      CtTrace.mark('адаптер: клиент ТВ подготовлен');
    } catch (e) {
      CtTrace.mark('адаптер: подготовка клиента ТВ не удалась: ${'$e'.split('\n').first}');
    }
  }

  /// Ответ «player» с готовыми (расшифрованными) ссылками или null.
  static Future<Map<String, dynamic>?> player(String id) async {
    try {
      final (playerUrl, sts, visitor) = await _player();
      final refresh = ctYtRefreshToken;
      Map<String, dynamic>? r;
      // как в SmartTube: со входом в аккаунт, если он есть; иначе (или если не помог) — без входа
      if (refresh != null && refresh.isNotEmpty) {
        try {
          r = await _request(id, sts, visitor, await CtYtAccount.accessToken(refresh));
          final ps = r['playabilityStatus'] as Map?;
          CtTrace.mark('адаптер: клиент ТВ со входом — ${ps?['status']} ${ps?['reason'] ?? ''}');
          if (ps?['status'] != 'OK') r = null;
        } catch (e) {
          CtTrace.mark('адаптер: ТВ со входом — ошибка: ${'$e'.split('\n').first}');
          r = null;
        }
      }
      if (r == null) {
        r = await _request(id, sts, visitor, null);
        final ps = r['playabilityStatus'] as Map?;
        CtTrace.mark('адаптер: клиент ТВ без входа — ${ps?['status']} ${ps?['reason'] ?? ''}');
      }
      final sd = r['streamingData'] as Map?;
      if ((r['playabilityStatus'] as Map?)?['status'] != 'OK' || sd == null) {
        preferred = false;
        return null;
      }

      final all = [
        for (final k in const ['formats', 'adaptiveFormats'])
          for (final f in (sd[k] as List?) ?? const [])
            if (f is Map) f
      ];
      // signatureCipher: s — зашифрованная подпись, sp — имя параметра; n — в самой ссылке
      final sigs = <String>{}, ns = <String>{};
      for (final f in all) {
        final c = f['signatureCipher'] ?? f['cipher'];
        if (f['url'] == null && c is String) {
          final q = Uri.splitQueryString(c);
          f['url'] = q['url'];
          f['_s'] = q['s'];
          f['_sp'] = q['sp'] ?? 'signature';
          if (q['s'] != null) sigs.add(q['s']!);
        }
        final u = f['url'];
        if (u is String) {
          final n = Uri.tryParse(u)?.queryParameters['n'];
          if (n != null) ns.add(n);
        }
      }
      // трансляции: манифесты HLS/DASH — параметр n у них в пути (/n/…/), его тоже расшифровать
      final nPath = RegExp(r'/n/([^/]+)');
      for (final k in const ['hlsManifestUrl', 'dashManifestUrl']) {
        final u = sd[k];
        if (u is! String) continue;
        final n = nPath.firstMatch(u)?.group(1) ?? Uri.tryParse(u)?.queryParameters['n'];
        if (n != null) ns.add(n);
      }
      final solved = sigs.isEmpty && ns.isEmpty
          ? const <String, String?>{}
          : await _solver.solveBulk(playerUrl, {
              if (sigs.isNotEmpty) JSChallengeType.sig: sigs.toList(),
              if (ns.isNotEmpty) JSChallengeType.n: ns.toList(),
            });
      var ok = 0;
      for (final f in all) {
        final u = f['url'];
        final s = f.remove('_s'), sp = f.remove('_sp');
        f.remove('signatureCipher');
        f.remove('cipher');
        if (u is! String) continue;
        final uri = Uri.parse(u);
        final qp = Map<String, String>.from(uri.queryParameters);
        if (s is String) {
          final d = solved[s];
          if (d == null) {
            f['url'] = null;
            continue;
          }
          qp[sp as String] = d;
        }
        final n = qp['n'];
        if (n != null && solved[n] != null) qp['n'] = solved[n]!;
        f['url'] = uri.replace(queryParameters: qp).toString();
        ok++;
      }
      for (final k in const ['hlsManifestUrl', 'dashManifestUrl']) {
        final u = sd[k];
        if (u is! String) continue;
        var v = u.replaceAllMapped(nPath, (m) => solved[m.group(1)] != null ? '/n/${solved[m.group(1)]}' : m.group(0)!);
        final uri = Uri.tryParse(v);
        final qn = uri?.queryParameters['n'];
        if (uri != null && qn != null && solved[qn] != null) {
          v = uri.replace(queryParameters: {...uri.queryParameters, 'n': solved[qn]!}).toString();
        }
        sd[k] = v;
      }
      if ((r['videoDetails'] as Map?)?['isLive'] == true) {
        CtTrace.mark('адаптер: ТВ — трансляция: HLS ${sd['hlsManifestUrl'] != null ? 'есть' : 'нет'}, '
            'DASH ${sd['dashManifestUrl'] != null ? 'есть' : 'нет'}');
      }
      CtTrace.mark('адаптер: ТВ — ссылок ${all.length}, готово $ok (подписей ${sigs.length}, n ${ns.length})');
      final manifest = sd['hlsManifestUrl'] is String || sd['dashManifestUrl'] is String;
      preferred = ok > 0 || manifest;
      return ok == 0 && !manifest ? null : r;
    } catch (e) {
      CtTrace.mark('адаптер: ТВ — ошибка: ${'$e'.split('\n').first}');
      _log.warning('tv player $id: $e');
      preferred = false;
      return null;
    }
  }
}
