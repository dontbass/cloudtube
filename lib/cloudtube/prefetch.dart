import 'dart:async';

import '../globals.dart';
import '../videos/models/video.dart';
import 'nodpi.dart';
import 'prefs.dart';

/// Предзагрузка видео: данные ролика (ссылки на потоки, описание) запрашиваются заранее,
/// чтобы по нажатию он запускался почти сразу.
///  - ТВ: фокус задержался на плитке ([focus]);
///  - во время просмотра: следующий ролик (очередь или «Далее»), за ~40 с до конца ([warm]).
/// Готовое берёт [take] — один раз: повторные запросы (например, обновить ссылки после ошибки)
/// идут в сеть. Ссылки YouTube живут часы, но храним не дольше [_ttl].
/// По умолчанию не работает на мобильном интернете — бережём трафик ([CtPrefs.prefetch]).
class CtPrefetch {
  static const _ttl = Duration(minutes: 30);
  static const _focusDelay = Duration(milliseconds: 700);

  /// Не больше двух запросов одновременно: не нагружать приставку и сервер.
  static const _maxRunning = 2;

  /// Не больше стольких готовых роликов в памяти (старые вытесняются).
  static const _maxReady = 12;

  static final _ready = <String, (DateTime, Future<Video>)>{};
  static int _running = 0;

  static int _focusSeq = 0;
  static String? _focusId;

  static String? _net;
  static DateTime _netAt = DateTime(2000);

  /// Чем получать видео из сети (подставляет сервис приложения).
  static Future<Video> Function(String id) fetch = (id) => service.fetchVideo(id);

  /// Режимы для настроек: 0 — выключено, 1 — кроме мобильного интернета, 2 — всегда.
  static const modeNames = ['Выключено', 'Кроме мобильного интернета', 'Всегда'];

  /// Можно ли сейчас готовить заранее (подменяется в тестах).
  static Future<bool> Function() allowed = _allowedByPrefs;

  static Future<bool> _allowedByPrefs() async {
    final mode = CtPrefs.prefetch.value;
    if (mode <= 0) return false;
    if (mode >= 2) return true;
    // тип сети не меняется каждую секунду — спрашиваем систему не чаще раза в минуту
    if (_net == null || DateTime.now().difference(_netAt) > const Duration(minutes: 1)) {
      _net = await CtNoDpi.netType();
      _netAt = DateTime.now();
    }
    return _net != 'cellular';
  }

  /// ТВ: фокус встал на плитку [id]; если задержится — готовим ролик.
  static void focus(String id) {
    if (id.isEmpty) return;
    final seq = ++_focusSeq;
    _focusId = id;
    Timer(_focusDelay, () {
      if (seq == _focusSeq) unawaited(warm(id)); // фокус не ушёл дальше
    });
  }

  /// Фокус ушёл с плитки [id] — отменить её ожидание (чужое не трогаем:
  /// порядок «потерял фокус / получил фокус» у соседних плиток не гарантирован).
  static void unfocus(String id) {
    if (_focusId == id) _focusSeq++;
  }

  /// Подготовить ролик [id] заранее (если разрешено и он ещё не готов).
  static Future<void> warm(String id) async {
    if (id.isEmpty || _fresh(id) != null || _running >= _maxRunning) return;
    if (!await allowed()) return;
    if (_fresh(id) != null || _running >= _maxRunning) return; // пока ждали тип сети
    _running++;
    final f = fetch(id);
    _put(id, f);
    try {
      await f;
    } catch (_) {
      // не вышло — забываем: при нажатии ролик запросится как обычно
      if (identical(_ready[id]?.$2, f)) _ready.remove(id);
    } finally {
      _running--;
    }
  }

  /// Забрать подготовленный ролик (один раз) или null.
  static Future<Video>? take(String id) {
    final f = _fresh(id);
    _ready.remove(id);
    return f;
  }

  static Future<Video>? _fresh(String id) {
    final e = _ready[id];
    if (e == null) return null;
    if (DateTime.now().difference(e.$1) > _ttl) {
      _ready.remove(id);
      return null;
    }
    return e.$2;
  }

  static void _put(String id, Future<Video> f) {
    // ошибка подготовки не должна всплывать как «необработанная»: её увидит тот, кто заберёт
    unawaited(f.then((_) {}, onError: (_) {}));
    _ready.remove(id);
    _ready[id] = (DateTime.now(), f);
    while (_ready.length > _maxReady) {
      _ready.remove(_ready.keys.first);
    }
  }

  /// Для тестов.
  static void reset() {
    _ready.clear();
    _running = 0;
    _focusSeq++;
    _focusId = null;
    _net = null;
  }
}
