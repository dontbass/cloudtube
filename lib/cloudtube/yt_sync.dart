import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../globals.dart';
import '../videos/models/db/progress.dart' as db_progress;
import '../videos/models/video.dart';
import 'direct.dart' show kCtDirectUrl;
import 'net.dart';
import 'yt_account.dart';

/// Синхронизация с аккаунтом YouTube: «Продолжить просмотр» и «Смотреть позже».
///
/// Всё хранится в самом аккаунте YouTube, поэтому общее для телефона, ТВ, компьютера и даже
/// официального приложения YouTube:
///  - позиция просмотра: приложение сообщает YouTube, докуда досмотрели (как это делает плеер
///    YouTube), а из истории аккаунта берёт, докуда досмотрели на других устройствах;
///  - «Смотреть позже» — это список «Смотреть позже» аккаунта.
/// Работает, если в приложении выполнен вход в аккаунт YouTube — и в режиме «напрямую»,
/// и при своём сервере (вход сохраняется у режима «напрямую»).
abstract final class CtYtSync {
  static final _log = Logger('CtYtSync');

  /// Refresh-токен аккаунта YouTube или null (не входили).
  static String? get token {
    final t = ctYtRefreshToken;
    if (t != null && t.isNotEmpty) return t;
    try {
      final a = db.getServer(kCtDirectUrl)?.authToken;
      return a != null && a.isNotEmpty ? a : null;
    } catch (_) {
      return null;
    }
  }

  static bool get enabled => token != null;

  /// Для тестов: подменить запрос к YouTube от имени аккаунта.
  static Future<Map<String, dynamic>> Function(String token, String endpoint, Map<String, dynamic> body) innertube =
      CtYtAccount.innertube;

  /// Для тестов: подменить отправку отметки о просмотре (GET по адресу статистики YouTube).
  static Future<void> Function(Uri url, String token) ping = _ping;

  // ---------------- «Смотреть позже» ----------------

  /// Ролики в «Смотреть позже» (известные приложению: первая страница списка и то,
  /// что добавили или убрали отсюда).
  static final watchLater = ValueNotifier<Set<String>>(const {});

  static bool inWatchLater(String id) => watchLater.value.contains(id);

  static String? _wlNext;

  /// Страница списка «Смотреть позже» (1 — начало).
  static Future<List<Video>> watchLaterPage(int page) async {
    final t = token;
    if (t == null) return const [];
    if (page > 1 && _wlNext == null) return const [];
    final j = await innertube(t, 'browse', page <= 1 ? {'browseId': 'VLWL'} : {'continuation': _wlNext});
    final p = CtTvPage.parse(j);
    _wlNext = p.continuation;
    final ids = p.videos.map((v) => '${v['videoId']}');
    watchLater.value = page <= 1 ? {...ids} : {...watchLater.value, ...ids};
    _mergeWatched(p.videos);
    return p.videos.map(Video.fromJson).toList();
  }

  /// Добавить в «Смотреть позже» или убрать. true — получилось.
  static Future<bool> setWatchLater(String id, bool add) async {
    final t = token;
    if (t == null || id.isEmpty) return false;
    try {
      await innertube(t, 'browse/edit_playlist', {
        'playlistId': 'WL',
        'actions': [
          add
              ? {'action': 'ACTION_ADD_VIDEO', 'addedVideoId': id}
              : {'action': 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID', 'removedVideoId': id},
        ],
      });
      watchLater.value = add ? {...watchLater.value, id} : ({...watchLater.value}..remove(id));
      return true;
    } catch (e) {
      _log.warning('«Смотреть позже» ($id, ${add ? 'добавить' : 'убрать'}): $e');
      return false;
    }
  }

  // ---------------- «Продолжить просмотр» ----------------

  static List<Video>? _continue;
  static DateTime _continueAt = DateTime(2000);

  /// Недосмотренные ролики из истории аккаунта (свежие — первыми). Позиции из истории
  /// сохраняются в приложении: ролик откроется с того места, где остановились на другом устройстве.
  static Future<List<Video>> continueWatching({bool force = false}) async {
    final t = token;
    if (t == null) return const [];
    if (!force && _continue != null && DateTime.now().difference(_continueAt) < const Duration(minutes: 2)) {
      return _continue!;
    }
    final p = CtTvPage.parse(await innertube(t, 'browse', {'browseId': 'FEhistory'}));
    _mergeWatched(p.videos);
    final list = p.videos
        .where((v) {
          final w = v['ctWatched'];
          final len = (v['lengthSeconds'] as num?)?.toInt() ?? 0;
          return w is int && w >= 3 && w <= 92 && len > 60 && v['liveNow'] != true;
        })
        .take(20)
        .map(Video.fromJson)
        .toList();
    _continue = list;
    _continueAt = DateTime.now();
    return list;
  }

  /// Позиции из ответа YouTube → в приложение (если там досмотрено дальше, чем у нас).
  static void _mergeWatched(List<Map<String, dynamic>> videos) {
    for (final v in videos) {
      final w = v['ctWatched'];
      if (w is! int || w <= 0) continue;
      final id = '${v['videoId']}';
      var p = w / 100;
      if (p >= 0.9) p = 1; // как в приложении: 90% и больше — просмотрено
      try {
        if (p > db.getVideoProgress(id) + 0.01) {
          unawaited(db.saveProgress(db_progress.Progress.named(progress: p, videoId: id)));
        }
      } catch (_) {}
    }
  }

  // ---------------- отправка позиции в YouTube ----------------

  static _Session? _cur;

  /// Позиция просмотра [pos] (с) ролика [id] длиной [len] (с). Вызывается плеером часто —
  /// YouTube сообщаем не чаще раза в 30 с, при смене ролика — итог прошлого.
  static void onPosition(String id, int pos, int len) {
    final t = token;
    if (t == null || id.isEmpty || len <= 0) return;
    var s = _cur;
    if (s == null || s.id != id) {
      final prev = s;
      if (prev != null && prev.ready) unawaited(_watchtime(prev, t, prev.pos, end: true));
      s = _cur = _Session(id, len);
      unawaited(_start(s, t));
    }
    s.pos = min(max(pos, 0), len);
    if (s.ready && DateTime.now().difference(s.sentAt) >= const Duration(seconds: 30) && s.pos != s.sent) {
      unawaited(_watchtime(s, t, s.pos));
    }
  }

  /// Просмотр прерван (плеер закрыт): отправить итог.
  static void onStop() {
    final s = _cur;
    final t = token;
    _cur = null;
    if (s != null && s.ready && t != null) unawaited(_watchtime(s, t, s.pos, end: true));
  }

  static Future<void> _start(_Session s, String t) async {
    try {
      final j = await innertube(t, 'player', {'videoId': s.id});
      final tracking = j['playbackTracking'];
      String? url(String key) {
        if (tracking is! Map) return null;
        final entry = tracking[key];
        final u = entry is Map ? entry['baseUrl'] : null;
        return u is String && u.startsWith('http') ? u : null;
      }

      s.playbackUrl = url('videostatsPlaybackUrl');
      s.watchUrl = url('videostatsWatchtimeUrl');
      if (s.playbackUrl == null || s.watchUrl == null) {
        _log.info('история YouTube: нет адресов статистики для ${s.id}');
        return;
      }
      await ping(_with(s.playbackUrl!, {'ver': '2', 'cpn': s.cpn, 'cmt': '${s.pos}'}), t);
      s.ready = true;
      _log.info('история YouTube: просмотр ${s.id} отмечен');
    } catch (e) {
      _log.info('история YouTube: ${s.id}: $e');
    }
  }

  static Future<void> _watchtime(_Session s, String t, int pos, {bool end = false}) async {
    final from = s.sent;
    s.sent = pos;
    s.sentAt = DateTime.now();
    try {
      await ping(
          _with(s.watchUrl!, {
            'ver': '2',
            'cpn': s.cpn,
            'cmt': '$pos',
            'st': '$from',
            'et': '$pos',
            'len': '${s.len}',
            'state': end ? 'paused' : 'playing',
            if (end) 'final': '1',
          }),
          t);
    } catch (e) {
      _log.info('история YouTube: позиция ${s.id}: $e');
    }
  }

  static Uri _with(String base, Map<String, String> extra) {
    final u = Uri.parse(base);
    return u.replace(queryParameters: {...u.queryParameters, ...extra});
  }

  static Future<void> _ping(Uri url, String t) async {
    final access = await CtYtAccount.accessToken(t);
    final r = await ctHttp.get(url, headers: {
      'Authorization': 'Bearer $access',
      'User-Agent': CtYtAccount.tvUserAgent,
      'Referer': 'https://www.youtube.com/tv',
    });
    if (r.statusCode >= 400) throw 'YouTube ответил ${r.statusCode}';
  }

  /// Фоновое обновление при запуске: список «Смотреть позже» и позиции из истории.
  static Future<void> refresh() async {
    if (!enabled) return;
    try {
      await watchLaterPage(1);
    } catch (e) {
      _log.info('«Смотреть позже»: $e');
    }
    try {
      await continueWatching(force: true);
    } catch (e) {
      _log.info('«Продолжить просмотр»: $e');
    }
  }

  /// Для тестов.
  @visibleForTesting
  static void reset() {
    _cur = null;
    _continue = null;
    _wlNext = null;
    watchLater.value = const {};
  }
}

/// Один просмотр ролика: адреса статистики YouTube и что уже отправлено.
class _Session {
  final String id;
  final int len;

  /// Идентификатор просмотра (как у плеера YouTube): 16 случайных символов.
  final String cpn = _cpn();
  String? playbackUrl;
  String? watchUrl;
  bool ready = false;
  int pos = 0;
  int sent = 0;
  DateTime sentAt = DateTime.now();

  _Session(this.id, this.len);

  static String _cpn() {
    const abc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    final r = Random.secure();
    return List.generate(16, (_) => abc[r.nextInt(abc.length)]).join();
  }
}
