import 'dart:convert';

import '../globals.dart';
import '../settings/models/db/settings.dart';
import 'theme.dart';

/// Типизированная настройка CloudTube: ключ, значение по умолчанию и разбор.
/// Испорченное или старое значение не роняет приложение — возвращается умолчание.
class CtPref<T> {
  final String key;
  final T def;
  final T? Function(String raw) _decode;
  final String Function(T v) _encode;

  const CtPref._(this.key, this.def, this._decode, this._encode);

  /// Сохранено ли значение вообще (а не умолчание).
  bool get isSet => db.getSettings(key) != null;

  T get value {
    try {
      final raw = db.getSettings(key)?.value;
      if (raw == null) return def;
      return _decode(raw) ?? def;
    } catch (_) {
      return def;
    }
  }

  Future<void> set(T v) async {
    await db.saveSetting(SettingsValue(key, _encode(v)));
  }

  Future<void> clear() async {
    await db.deleteSetting(key);
  }
}

CtPref<bool> _bool(String key, bool def) =>
    CtPref._(key, def, (r) => r == 'true' || r == '1' ? true : (r == 'false' || r == '0' ? false : null), (v) => '$v');

CtPref<int> _int(String key, int def, {int min = -1 << 31, int max = 1 << 31}) => CtPref._(key, def, (r) {
      final v = int.tryParse(r);
      return v != null && v >= min && v <= max ? v : null;
    }, (v) => '$v');

CtPref<double> _double(String key, double def, {double min = double.negativeInfinity, double max = double.infinity}) =>
    CtPref._(key, def, (r) {
      final v = double.tryParse(r);
      return v != null && v >= min && v <= max ? v : null;
    }, (v) => '$v');

CtPref<String> _string(String key, [String def = '']) => CtPref._(key, def, (r) => r, (v) => v);

CtPref<List<String>> _stringList(String key) => CtPref._(
    key, const [], (r) => (jsonDecode(r) as List).map((e) => '$e').toList(), (v) => jsonEncode(v));

/// Все настройки CloudTube в одном месте (раньше — строки-ключи по разным файлам).
/// Ключи не менялись — сохранённые значения пользователей подхватываются как есть.
abstract final class CtPrefs {
  /// Первый запуск пройден (выбор режима: напрямую / свой сервер).
  static final onboardingDone = _bool('ct-onboarding-done', false);

  /// Потолок качества: ТВ (по умолчанию 4K) и телефон (1080p) — отдельно.
  static final tvQuality = _int('ct-tv-quality', 2160, min: 144, max: 2160);
  static final phoneQuality = _int('ct-phone-quality', 1080, min: 144, max: 2160);

  /// Телефон и планшет, YouTube напрямую: качество «Авто» (плеер сам меняет его по скорости сети).
  /// Выкл — ручной режим: выбранное качество, при медленной сети — ступенью ниже с предложением вернуть.
  static final phoneAuto = _bool('ct-phone-auto', true);

  /// Видео по HTTP/3 (QUIC) через Cronet, если он есть на устройстве.
  static final quic = _bool('ct-quic', true);

  /// Телефон и планшет, YouTube напрямую: запас видео на диске (до 10 минут вперёд) —
  /// провалы связи в дороге незаметны.
  static final ahead = _bool('ct-ahead', true);

  /// Последняя оценка скорости с учётом провалов (бит/с) — начальное качество следующего ролика.
  static final aheadRate = _int('ct-ahead-rate', 0, min: 0, max: 1 << 40);

  /// Качество в плеере Windows: последнее выбранное (по умолчанию 1080p).
  static final desktopQuality = _int('ct-desktop-quality', 1080, min: 144, max: 2160);

  /// Субтитры на ПК: название дорожки, выбранной в прошлый раз (пусто — выключены).
  static final desktopSubtitles = _string('ct-desktop-subtitles');

  /// Свой сервер SponsorBlock (пусто — https://sponsor.ajay.app).
  static final sponsorServer = _string('ct-sponsor-server');

  /// Масштаб интерфейса на ТВ.
  /// Закреплённые в меню ТВ каналы и плейлисты (JSON-список).
  static final tvPins = _string('ct-tv-pins');
  /// Группы подписок (JSON-список {n, ids}).
  static final subGroups = _string('ct-sub-groups');
  static final tvScale = _double('ct-tv-scale', 0.8, min: 0.5, max: 1.0);

  /// Промежуточная тема: «Пергамент» (светлая) / «Сумерки» (тёмная).
  static final softTheme = _bool('ct-theme-soft', false);

  /// Вариант темы: normal / soft / glass (заменяет [softTheme], тот читается для перехода).
  static final themeVariant = _string('ct-theme-variant');

  /// Текущий вариант темы с учётом старой настройки «мягкая».
  static CtVariant get variant {
    final v = themeVariant.value;
    for (final x in CtVariant.values) {
      if (x.name == v) return x;
    }
    return softTheme.value ? CtVariant.soft : CtVariant.normal;
  }

  static Future<void> setVariant(CtVariant v) async {
    ctThemeVariant.value = v;
    await themeVariant.set(v.name);
  }

  /// ТВ: переключать частоту экрана под видео (50 Гц для эфирных каналов и т. п.).
  static final afr = _bool('ct-afr', true);

  /// ТВ: видео прямо на экранный слой (SurfaceView, как в SmartTube) вместо текстуры Flutter.
  static final tvDirectSurface = _bool('ct-tv-direct-surface', true);

  /// Стабильная громкость: звуковая дорожка YouTube со сжатым динамическим диапазоном (DRC) —
  /// тихие места громче, громкие тише. Переключателя пока нет: клиенты, через которые
  /// CloudTube берёт видео (VISIONOS, iOS), DRC-звук сейчас не отдают (проверено 18.12.2026).
  static final stableVolume = _bool('ct-stable-volume', false);

  /// Автоматическая резервная копия: раз в N дней (0 — выключена) и когда была последняя.
  static final backupEvery = _int('ct-backup-every', 0, min: 0, max: 30);
  static final backupLast = _int('ct-backup-last', 0, min: 0, max: 1 << 62);

  /// Обход замедления YouTube — номер стратегии (см. ctDpiStrategies в nodpi.dart), 0 — выключен.
  /// Отдельно для Wi-Fi/проводной сети и для мобильной: у них разные фильтры.
  static final noDpi = _int('ct-nodpi', 0, min: 0, max: 99);
  static final noDpiMobile = _int('ct-nodpi-mobile', 0, min: 0, max: 99);

  /// Запасной зашифрованный DNS (DoH): если провайдер не отдал адреса YouTube или подменил их.
  static final noDpiDoh = _bool('ct-nodpi-doh', true);

  /// Компактный вид для невысоких экранов: auto / on / off.
  static final compactMode = _string('ct-compact');

  /// Предпочитаемый язык звука: '' / 'original' — оригинал, иначе код языка ('ru', 'en').
  static final audioLang = _string('ct-audio-lang');

  /// Последний свой сервер (адрес) — к нему возвращает переключатель «Свой сервер».
  static final lastServer = _string('ct-last-server');

  /// Пропущенная версия обновления: «версия|время».
  static final updateSkip = _string('ct-update-skip');

  /// Кэш аватарок каналов (JSON).
  static final avatars = _string('ct-avatars');

  /// Вход в YouTube через сайт: cookie и выбранный канал (JSON).
  static final ytWebCookie = _string('ct_yt_web_cookie');
  static final ytWebIdentity = _string('ct_yt_web_identity');

  /// Плашка в плеере (правый верхний угол, когда кнопки скрыты): часы, остаток ролика, погода.
  /// Предзагрузка видео: 0 — выключена, 1 — кроме мобильного интернета, 2 — всегда.
  static final prefetch = _int('ct-prefetch', 1, min: 0, max: 2);

  static final hud = _bool('ct-hud', true);
  static final hudClock = _bool('ct-hud-clock', true);
  static final hudRemaining = _bool('ct-hud-remaining', true);
  static final hudWeather = _bool('ct-hud-weather', true);

  /// Плашка: заполнение буфера (сколько видео загружено вперёд, качество, нет сети).
  static final hudBuffer = _bool('ct-hud-buffer', true);

  /// Размер плашки: 0 — маленький, 1 — средний, 2 — крупный, 3 — очень крупный.
  static final hudSize = _int('ct-hud-size', 1, min: 0, max: 3);

  /// Фон плашки: 0 — прозрачный (только обводка текста), 1 — полупрозрачный, 2 — тёмный.
  static final hudBg = _int('ct-hud-bg', 1, min: 0, max: 2);

  /// Город для погоды (JSON {name, label, lat, lon}) и последний ответ сервиса погоды (JSON).
  static final weatherCity = _string('ct-weather-city');
  static final weatherCache = _string('ct-weather-cache');

  /// Shorts: просмотренные ролики и скрытые каналы.
  static final shortsSeen = _stringList('ct-shorts-seen');
  static final shortsBlocked = _stringList('ct-shorts-blocked-channels');
}
