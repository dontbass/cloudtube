import 'package:logging/logging.dart';
import 'package:youtube_explode_dart/js_challenge.dart';

import 'direct.dart' show ctYtRefreshToken;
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
  static DateTime _playerAt = DateTime(2000);

  /// Адрес скрипта плеера YouTube и его signatureTimestamp (обновляются раз в 6 часов).
  static Future<(String, int)> _player() async {
    final url = _playerUrl, sts = _sts;
    if (url != null && sts != null && DateTime.now().difference(_playerAt) < const Duration(hours: 6)) {
      return (url, sts);
    }
    final api = await ctHttp.get(Uri.parse('https://www.youtube.com/iframe_api'));
    final m = RegExp(r'player\\?/([0-9a-zA-Z_-]{6,})\\?/').firstMatch(api.body);
    if (m == null) throw Exception('не найден адрес плеера YouTube');
    final u = 'https://www.youtube.com/s/player/${m.group(1)}/player_ias.vflset/en_US/base.js';
    final js = await ctHttp.get(Uri.parse(u));
    final s = RegExp(r'(?:signatureTimestamp|sts)\s*:\s*(\d{5})').firstMatch(js.body);
    if (s == null) throw Exception('не найден signatureTimestamp');
    _playerUrl = u;
    _sts = int.parse(s.group(1)!);
    _playerAt = DateTime.now();
    return (u, _sts!);
  }

  /// Ответ «player» с готовыми (расшифрованными) ссылками или null.
  static Future<Map<String, dynamic>?> player(String id) async {
    final refresh = ctYtRefreshToken;
    if (refresh == null || refresh.isEmpty) {
      CtTrace.mark('адаптер: вход в аккаунт YouTube не выполнен — путь «как SmartTube» недоступен');
      return null;
    }
    try {
      CtTrace.mark('адаптер: клиент ТВ со входом в аккаунт (как SmartTube)');
      final (playerUrl, sts) = await _player();
      final r = await CtYtAccount.innertube(refresh, 'player', {
        'videoId': id,
        'contentCheckOk': true,
        'racyCheckOk': true,
        'playbackContext': {
          'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS', 'signatureTimestamp': sts}
        },
      });
      final ps = r['playabilityStatus'] as Map?;
      final st = ps?['status'];
      CtTrace.mark('адаптер: ТВ со входом — $st ${ps?['reason'] ?? ''}');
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
      CtTrace.mark('адаптер: ТВ со входом — ссылок ${all.length}, расшифровано $ok '
          '(подписей ${sigs.length}, n ${ns.length})');
      return ok == 0 ? null : r;
    } catch (e) {
      CtTrace.mark('адаптер: ТВ со входом — ошибка: ${'$e'.split('\n').first}');
      _log.warning('tv player $id: $e');
      return null;
    }
  }
}
