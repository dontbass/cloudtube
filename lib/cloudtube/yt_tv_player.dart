import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:youtube_explode_dart/js_challenge.dart';

import 'net.dart';
import 'trace.dart';
import 'yt_account.dart';
import 'yt_js.dart';

final _log = Logger('CtYtTvPlayer');

/// Видео от имени аккаунта — как в SmartTube: запрос «player» клиента YouTube для ТВ (TVHTML5)
/// с токеном входа «кодом». На такой запрос YouTube не требует проверки «я не бот».
/// Ссылки этого клиента зашифрованы (подпись и параметр n) — их расшифровывает
/// решатель yt-dlp во встроенном браузере ([CtWebViewEjsSolver]).
abstract final class CtYtTvPlayer {
  static final _solver = CtWebViewEjsSolver();

  static String? _playerUrl;
  static int? _sts;
  static String? _version;
  static DateTime _playerAt = DateTime(2000);

  /// Скрипт плеера именно ТВ-приложения (tv-player-ias), его signatureTimestamp и текущая версия
  /// клиента — со страницы youtube.com/tv (обновляются раз в 6 часов). С чужим скриптом или
  /// устаревшей версией YouTube отвечает «Необходимо перезагрузить страницу».
  static Future<(String, int, String?)> _player() async {
    final url = _playerUrl, sts = _sts;
    if (url != null && sts != null && DateTime.now().difference(_playerAt) < const Duration(hours: 6)) {
      return (url, sts, _version);
    }
    String? u, ver;
    try {
      final tv = await ctHttp.get(Uri.parse('https://www.youtube.com/tv'),
          headers: {'User-Agent': CtYtAccount.tvUserAgent, 'Accept-Language': 'ru'});
      ver = RegExp(r'"INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)"').firstMatch(tv.body)?.group(1);
      final p = RegExp(r'(/s/player/[0-9a-zA-Z_-]+/[^"\s]*?tv-player[^"\s]*?\.js)').firstMatch(tv.body.replaceAll(r'\/', '/'));
      if (p != null) u = 'https://www.youtube.com${p.group(1)}';
    } catch (e) {
      CtTrace.mark('адаптер: страница youtube.com/tv не получена: $e');
    }
    if (u == null) {
      final api = await ctHttp.get(Uri.parse('https://www.youtube.com/iframe_api'));
      final m = RegExp(r'player\\?/([0-9a-zA-Z_-]{6,})\\?/').firstMatch(api.body);
      if (m == null) throw Exception('не найден адрес плеера YouTube');
      u = 'https://www.youtube.com/s/player/${m.group(1)}/tv-player-ias.vflset/tv-player-ias.js';
    }
    final js = await ctHttp.get(Uri.parse(u));
    final s = RegExp(r'(?:signatureTimestamp|sts)\s*:\s*(\d{5})').firstMatch(js.body);
    if (s == null) throw Exception('не найден signatureTimestamp в $u');
    _playerUrl = u;
    _sts = int.parse(s.group(1)!);
    _version = ver;
    _playerAt = DateTime.now();
    CtTrace.mark('адаптер: плеер ТВ ${u.split('/s/player/').last}, sts ${_sts}, версия ${ver ?? 'по умолчанию'}');
    return (u, _sts!, ver);
  }

  static Future<Map<String, dynamic>> _anon(Map<String, dynamic> body, String ver) async {
    final r = await ctHttp.post(Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false'),
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': CtYtAccount.tvUserAgent,
          'X-Youtube-Client-Name': '7',
          'X-Youtube-Client-Version': ver,
          'Origin': 'https://www.youtube.com',
          'Referer': 'https://www.youtube.com/tv',
        },
        body: jsonEncode({
          'context': {
            'client': {
              'clientName': 'TVHTML5',
              'clientVersion': ver,
              'userAgent': CtYtAccount.tvUserAgent,
              'hl': 'ru',
              'gl': 'RU',
            }
          },
          ...body,
        }));
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  }

  /// Ответ «player» с готовыми (расшифрованными) ссылками или null.
  static Future<Map<String, dynamic>?> player(String id) async {
    final refresh = ctYtRefreshToken;
    final signed = refresh != null && refresh.isNotEmpty;
    if (!signed) CtTrace.mark('адаптер: вход в аккаунт YouTube не выполнен — клиент ТВ без входа');
    try {
      final (playerUrl, sts, ver) = await _player();
      final body = {
        'videoId': id,
        'contentCheckOk': true,
        'racyCheckOk': true,
        'playbackContext': {
          'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS', 'signatureTimestamp': sts}
        },
      };
      Map<String, dynamic>? r;
      if (signed) {
        CtTrace.mark('адаптер: клиент ТВ со входом в аккаунт (как SmartTube)');
        r = await CtYtAccount.innertube(refresh, 'player', body, clientVersion: ver);
        final ps = r['playabilityStatus'] as Map?;
        CtTrace.mark('адаптер: ТВ со входом — ${ps?['status']} ${ps?['reason'] ?? ''}');
        if (ps?['status'] != 'OK') r = null;
      }
      // без входа (или вход не помог): тот же клиент ТВ анонимно — его YouTube тоже часто пускает
      if (r == null) {
        r = await _anon(body, ver ?? CtYtAccount.tvClientVersion);
        final ps = r['playabilityStatus'] as Map?;
        CtTrace.mark('адаптер: ТВ без входа — ${ps?['status']} ${ps?['reason'] ?? ''}');
      }
      final st = (r['playabilityStatus'] as Map?)?['status'];
      final sd = r['streamingData'] as Map?;
      if (st != 'OK' || sd == null) return null;

      final all = [
        for (final k in const ['formats', 'adaptiveFormats'])
          for (final f in (sd[k] as List?) ?? const [])
            if (f is Map) f
      ];
      // разбор: прямые ссылки или signatureCipher (s — зашифрованная подпись, sp — имя параметра)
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
      final solved = sigs.isEmpty && ns.isEmpty
          ? const <String, String?>{}
          : await _solver.solveBulk(playerUrl, {
              if (sigs.isNotEmpty) JSChallengeType.sig: sigs.toList(),
              if (ns.isNotEmpty) JSChallengeType.n: ns.toList(),
            });
      var ok = 0;
      for (final f in all) {
        final u = f['url'];
        if (u is! String) continue;
        var uri = Uri.parse(u);
        final qp = Map<String, String>.from(uri.queryParameters);
        final s = f.remove('_s'), sp = f.remove('_sp');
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
        uri = uri.replace(queryParameters: qp);
        f['url'] = uri.toString();
        f.remove('signatureCipher');
        f.remove('cipher');
        ok++;
      }
      CtTrace.mark('адаптер: клиент ТВ — ссылок ${all.length}, расшифровано $ok '
          '(подписей ${sigs.length}, n ${ns.length})');
      return ok == 0 ? null : r;
    } catch (e) {
      CtTrace.mark('адаптер: клиент ТВ — ошибка: ${'$e'.split('\n').first}');
      _log.warning('tv player $id: $e');
      return null;
    }
  }
}
