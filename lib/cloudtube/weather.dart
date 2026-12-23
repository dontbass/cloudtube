import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'net.dart';
import 'prefs.dart';

final _log = Logger('CtWeather');

/// Город для погоды: название для показа и координаты.
class CtCity {
  final String name;

  /// Подпись в списке выбора: «Воронеж, Воронежская область, Россия».
  final String label;
  final double lat, lon;

  const CtCity(this.name, this.label, this.lat, this.lon);

  String get key => '${lat.toStringAsFixed(3)},${lon.toStringAsFixed(3)}';

  Map<String, Object> toJson() => {'name': name, 'label': label, 'lat': lat, 'lon': lon};

  static CtCity? tryParse(String raw) {
    if (raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final lat = (j['lat'] as num).toDouble(), lon = (j['lon'] as num).toDouble();
      if (lat.abs() > 90 || lon.abs() > 180) return null;
      final name = '${j['name'] ?? ''}';
      return CtCity(name, '${j['label'] ?? name}', lat, lon);
    } catch (_) {
      return null;
    }
  }
}

/// Что показывает значок.
enum CtSky { clear, partly, cloudy, fog, drizzle, rain, sleet, snow, thunder }

/// Код погоды WMO (так их отдаёт Open-Meteo) → значок.
CtSky ctSkyFromWmo(int code) {
  if (code <= 1) return CtSky.clear;
  if (code == 2) return CtSky.partly;
  if (code == 3) return CtSky.cloudy;
  if (code == 45 || code == 48) return CtSky.fog;
  if (code >= 51 && code <= 55) return CtSky.drizzle;
  if (code == 56 || code == 57 || code == 66 || code == 67) return CtSky.sleet;
  if ((code >= 61 && code <= 65) || (code >= 80 && code <= 82)) return CtSky.rain;
  if ((code >= 71 && code <= 77) || code == 85 || code == 86) return CtSky.snow;
  if (code >= 95) return CtSky.thunder;
  return CtSky.cloudy;
}

/// Описание погоды словами по коду WMO.
String ctSkyText(int code) => switch (code) {
      0 => 'Ясно',
      1 => 'Преимущественно ясно',
      2 => 'Переменная облачность',
      3 => 'Пасмурно',
      45 => 'Туман',
      48 => 'Туман с изморозью',
      51 => 'Слабая морось',
      53 => 'Морось',
      55 => 'Сильная морось',
      56 || 57 => 'Ледяная морось',
      61 => 'Небольшой дождь',
      63 => 'Дождь',
      65 => 'Сильный дождь',
      66 || 67 => 'Ледяной дождь',
      71 => 'Небольшой снег',
      73 => 'Снег',
      75 => 'Сильный снег',
      77 => 'Снежная крупа',
      80 => 'Небольшой ливень',
      81 => 'Ливень',
      82 => 'Сильный ливень',
      85 => 'Снегопад',
      86 => 'Сильный снегопад',
      95 => 'Гроза',
      96 || 99 => 'Гроза с градом',
      _ => 'Облачно',
    };

/// «−3°», «0°», «12°» — без плюса, как на обычных часах с погодой.
String ctTempText(double temp) {
  final t = temp.round();
  return t < 0 ? '\u2212${-t}°' : '$t°';
}

/// Прогноз на день.
class CtDay {
  final DateTime date;
  final int code;
  final double max, min;

  const CtDay(this.date, this.code, this.max, this.min);

  CtSky get sky => ctSkyFromWmo(code);

  Map<String, Object> toJson() =>
      {'d': '${date.year}-${date.month}-${date.day}', 'c': code, 'hi': max, 'lo': min};

  static CtDay? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final d = raw['d'], c = raw['c'], hi = raw['hi'], lo = raw['lo'];
    if (d is! String || c is! num || hi is! num || lo is! num) return null;
    final p = d.split('-').map(int.tryParse).toList();
    if (p.length != 3 || p.contains(null)) return null;
    return CtDay(DateTime(p[0]!, p[1]!, p[2]!), c.toInt(), hi.toDouble(), lo.toDouble());
  }
}

/// Погода сейчас и прогноз на несколько дней (первый — сегодня).
class CtWeatherNow {
  final double temp;
  final int code;
  final bool day;
  final DateTime at;
  final List<CtDay> days;

  const CtWeatherNow(this.temp, this.code, this.day, this.at, [this.days = const []]);

  CtSky get sky => ctSkyFromWmo(code);

  String get tempText => ctTempText(temp);

  /// Прогноз начиная с завтрашнего дня (по дате устройства).
  List<CtDay> get ahead {
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    return days.where((d) => d.date.isAfter(today)).toList();
  }

  /// Сегодняшний день из прогноза (днём / ночью), если есть.
  CtDay? get today {
    final n = DateTime.now();
    for (final d in days) {
      if (d.date.year == n.year && d.date.month == n.month && d.date.day == n.day) return d;
    }
    return null;
  }
}

/// Погода через бесплатный Open-Meteo (без ключа и регистрации).
/// Запрашиваем не чаще раза в 20 минут; последний ответ запоминаем — после перезапуска
/// приложения значок появляется сразу, не дожидаясь сети.
abstract final class CtWeather {
  static final now = ValueNotifier<CtWeatherNow?>(null);

  /// Когда погода заметно изменилась (другое небо или температура на 2° и больше):
  /// значки в этот момент «пульсируют», чтобы перемена бросилась в глаза.
  static final changedAt = ValueNotifier<DateTime?>(null);

  static const _fresh = Duration(minutes: 20);
  static const _keepOld = Duration(hours: 3);
  static const _retry = Duration(minutes: 3);

  static DateTime _tried = DateTime(2000);
  static bool _busy = false;
  static String _cacheFor = '';

  static CtCity? get city => CtCity.tryParse(CtPrefs.weatherCity.value);

  static Future<void> setCity(CtCity? c) async {
    if (c == null) {
      await CtPrefs.weatherCity.clear();
    } else {
      await CtPrefs.weatherCity.set(jsonEncode(c.toJson()));
    }
    await CtPrefs.weatherCache.clear();
    now.value = null;
    _cacheFor = '';
    _tried = DateTime(2000);
    if (c != null) unawaited(refresh());
  }

  /// Обновить, если данные устарели. Ошибки сети не показываем: остаётся прежнее значение,
  /// а слишком старое (больше 3 часов) просто скрывается.
  static Future<void> refresh() async {
    final c = city;
    if (c == null) {
      now.value = null;
      return;
    }
    if (_cacheFor != c.key) _loadCache(c);
    final cur = now.value;
    final t = DateTime.now();
    if (cur != null && t.difference(cur.at) > _keepOld) now.value = null;
    if (cur != null && t.difference(cur.at) < _fresh) return;
    if (_busy || t.difference(_tried) < _retry) return;
    _busy = true;
    _tried = t;
    try {
      final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
        'latitude': c.lat.toStringAsFixed(4),
        'longitude': c.lon.toStringAsFixed(4),
        'current': 'temperature_2m,weather_code,is_day',
        'daily': 'weather_code,temperature_2m_max,temperature_2m_min',
        'forecast_days': '4',
        'timezone': 'auto',
      });
      final r = await ctHttp.get(uri).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw 'ответ ${r.statusCode}';
      final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      final j = body['current'] as Map<String, dynamic>;
      if (city?.key != c.key) return; // пока ждали ответ, город сменили
      final w = CtWeatherNow((j['temperature_2m'] as num).toDouble(), (j['weather_code'] as num).toInt(),
          (j['is_day'] as num? ?? 1) != 0, DateTime.now(), parseDaily(body['daily']));
      final prev = now.value;
      if (prev != null && (prev.sky != w.sky || (prev.temp.round() - w.temp.round()).abs() >= 2)) {
        changedAt.value = DateTime.now();
      }
      now.value = w;
      await CtPrefs.weatherCache.set(jsonEncode({
        'k': c.key,
        't': w.temp,
        'c': w.code,
        'd': w.day,
        'at': w.at.millisecondsSinceEpoch,
        'days': [for (final d in w.days) d.toJson()],
      }));
    } catch (e) {
      _log.info('погода не получена: $e');
    } finally {
      _busy = false;
    }
  }

  static void _loadCache(CtCity c) {
    _cacheFor = c.key;
    now.value = null;
    try {
      final raw = CtPrefs.weatherCache.value;
      if (raw.isEmpty) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      if (j['k'] != c.key) return;
      final at = DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt());
      if (DateTime.now().difference(at) > _keepOld || at.isAfter(DateTime.now())) return;
      final days = (j['days'] as List? ?? const []).map(CtDay.tryParse).whereType<CtDay>().toList();
      now.value = CtWeatherNow((j['t'] as num).toDouble(), (j['c'] as num).toInt(), j['d'] == true, at, days);
    } catch (_) {}
  }

  /// Разбор блока daily из ответа Open-Meteo; дни с пропусками в данных пропускаются.
  @visibleForTesting
  static List<CtDay> parseDaily(Object? raw) {
    if (raw is! Map) return const [];
    final t = raw['time'], c = raw['weather_code'], hi = raw['temperature_2m_max'], lo = raw['temperature_2m_min'];
    if (t is! List || c is! List || hi is! List || lo is! List) return const [];
    final out = <CtDay>[];
    for (var i = 0; i < t.length && i < c.length && i < hi.length && i < lo.length; i++) {
      final d = t[i], code = c[i], max = hi[i], min = lo[i];
      if (d is! String || code is! num || max is! num || min is! num) continue;
      final date = DateTime.tryParse(d);
      if (date == null) continue;
      out.add(CtDay(DateTime(date.year, date.month, date.day), code.toInt(), max.toDouble(), min.toDouble()));
    }
    return out;
  }

  /// Поиск города по названию (по-русски тоже). Пустой список — ничего не найдено.
  static Future<List<CtCity>> search(String query) async {
    final q = query.trim();
    if (q.length < 2) return const [];
    final uri = Uri.https('geocoding-api.open-meteo.com', '/v1/search',
        {'name': q, 'count': '12', 'language': 'ru', 'format': 'json'});
    final r = await ctHttp.get(uri).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw 'сервис поиска ответил ${r.statusCode}';
    final list = (jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>)['results'] as List? ?? const [];
    final out = <CtCity>[];
    for (final e in list.whereType<Map<String, dynamic>>()) {
      final lat = e['latitude'], lon = e['longitude'], name = e['name'];
      if (lat is! num || lon is! num || name is! String) continue;
      final parts = <String>[name];
      for (final k in const ['admin1', 'country']) {
        final v = e[k];
        if (v is String && v.isNotEmpty && !parts.contains(v)) parts.add(v);
      }
      out.add(CtCity(name, parts.join(', '), lat.toDouble(), lon.toDouble()));
    }
    return out;
  }
}
