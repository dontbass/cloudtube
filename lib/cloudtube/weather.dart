import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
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

/// Погода сейчас.
class CtWeatherNow {
  final double temp;
  final int code;
  final bool day;
  final DateTime at;

  const CtWeatherNow(this.temp, this.code, this.day, this.at);

  CtSky get sky => ctSkyFromWmo(code);

  /// «−3°», «0°», «12°» — без плюса, как на обычных часах с погодой.
  String get tempText {
    final t = temp.round();
    return t < 0 ? '\u2212${-t}°' : '$t°';
  }
}

/// Погода через бесплатный Open-Meteo (без ключа и регистрации).
/// Запрашиваем не чаще раза в 20 минут; последний ответ запоминаем — после перезапуска
/// приложения значок появляется сразу, не дожидаясь сети.
abstract final class CtWeather {
  static final now = ValueNotifier<CtWeatherNow?>(null);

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
        'timezone': 'auto',
      });
      final r = await ctHttp.get(uri).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw 'ответ ${r.statusCode}';
      final j = (jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>)['current'] as Map<String, dynamic>;
      if (city?.key != c.key) return; // пока ждали ответ, город сменили
      final w = CtWeatherNow((j['temperature_2m'] as num).toDouble(), (j['weather_code'] as num).toInt(),
          (j['is_day'] as num? ?? 1) != 0, DateTime.now());
      now.value = w;
      await CtPrefs.weatherCache.set(jsonEncode(
          {'k': c.key, 't': w.temp, 'c': w.code, 'd': w.day, 'at': w.at.millisecondsSinceEpoch}));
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
      now.value = CtWeatherNow((j['t'] as num).toDouble(), (j['c'] as num).toInt(), j['d'] == true, at);
    } catch (_) {}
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

/// Анимированный значок погоды: солнце, луна, тучи, дождь, снег, гроза, туман.
/// Рисуется кодом (без картинок) и перерисовывается ~15 раз в секунду только сам —
/// видео и остальной экран это не трогает. [animate] = false — неподвижный кадр.
class CtWeatherIcon extends StatefulWidget {
  final CtSky sky;
  final bool day;
  final double size;
  final bool animate;

  const CtWeatherIcon({super.key, required this.sky, this.day = true, this.size = 24, this.animate = true});

  @override
  State<CtWeatherIcon> createState() => _CtWeatherIconState();
}

class _CtWeatherIconState extends State<CtWeatherIcon> {
  static const _period = 4000; // мс на полный цикл анимации
  final _t = ValueNotifier<double>(0);
  final _clock = Stopwatch();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(CtWeatherIcon old) {
    super.didUpdateWidget(old);
    if (old.animate != widget.animate) _sync();
  }

  void _sync() {
    if (widget.animate && _timer == null) {
      _clock.start();
      _timer = Timer.periodic(const Duration(milliseconds: 66), (_) {
        _t.value = (_clock.elapsedMilliseconds % _period) / _period;
      });
    } else if (!widget.animate) {
      _timer?.cancel();
      _timer = null;
      _clock.stop();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _SkyPainter(widget.sky, widget.day, _t),
        ),
      );
}

class _SkyPainter extends CustomPainter {
  final CtSky sky;
  final bool day;
  final ValueNotifier<double> t;

  _SkyPainter(this.sky, this.day, this.t) : super(repaint: t);

  static const _sun = Color(0xFFFFC94A);
  static const _moon = Color(0xFFEDE6C8);
  static const _cloud = Color(0xFFF1F4F8);
  static const _darkCloud = Color(0xFFB9C2CF);
  static const _rain = Color(0xFF7CC4FF);
  static const _bolt = Color(0xFFFFE066);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final p = t.value;
    final wave = math.sin(p * 2 * math.pi);
    switch (sky) {
      case CtSky.clear:
        day ? _drawSun(canvas, Offset(s / 2, s / 2), s * 0.22, p) : _drawMoon(canvas, Offset(s / 2, s / 2), s * 0.3, p);
      case CtSky.partly:
        day
            ? _drawSun(canvas, Offset(s * 0.36, s * 0.36), s * 0.17, p)
            : _drawMoon(canvas, Offset(s * 0.38, s * 0.36), s * 0.22, p);
        _drawCloud(canvas, Rect.fromLTWH(s * 0.22 + wave * s * 0.025, s * 0.42, s * 0.72, s * 0.42), _cloud);
      case CtSky.cloudy:
        _drawCloud(canvas, Rect.fromLTWH(s * 0.04 - wave * s * 0.02, s * 0.22, s * 0.6, s * 0.36), _darkCloud);
        _drawCloud(canvas, Rect.fromLTWH(s * 0.26 + wave * s * 0.03, s * 0.38, s * 0.7, s * 0.42), _cloud);
      case CtSky.fog:
        final paint = Paint()
          ..color = _cloud.withValues(alpha: 0.9)
          ..strokeWidth = s * 0.08
          ..strokeCap = StrokeCap.round;
        for (var i = 0; i < 3; i++) {
          final dx = math.sin((p + i / 3) * 2 * math.pi) * s * 0.07;
          final y = s * (0.3 + i * 0.2);
          canvas.drawLine(Offset(s * 0.16 + dx, y), Offset(s * 0.84 + dx, y), paint);
        }
      case CtSky.drizzle:
      case CtSky.rain:
      case CtSky.sleet:
      case CtSky.snow:
      case CtSky.thunder:
        final top = Rect.fromLTWH(s * 0.1 + wave * s * 0.02, s * 0.1, s * 0.8, s * 0.46);
        if (sky == CtSky.thunder) _drawBolt(canvas, s, p);
        _drawFall(canvas, s, p);
        _drawCloud(canvas, top, sky == CtSky.thunder || sky == CtSky.rain ? _darkCloud : _cloud);
    }
  }

  void _drawSun(Canvas c, Offset o, double r, double p) {
    final rays = Paint()
      ..color = _sun
      ..strokeWidth = r * 0.32
      ..strokeCap = StrokeCap.round;
    final turn = p * 2 * math.pi / 8; // лучи медленно поворачиваются (на одну восьмую за цикл)
    final pulse = 1 + 0.08 * math.sin(p * 2 * math.pi);
    for (var i = 0; i < 8; i++) {
      final a = turn + i * math.pi / 4;
      final d = Offset(math.cos(a), math.sin(a));
      c.drawLine(o + d * r * 1.45, o + d * r * (1.45 + 0.55 * pulse), rays);
    }
    c.drawCircle(o, r, Paint()..color = _sun);
  }

  void _drawMoon(Canvas c, Offset o, double r, double p) {
    final moon = Path.combine(
      PathOperation.difference,
      Path()..addOval(Rect.fromCircle(center: o, radius: r)),
      Path()..addOval(Rect.fromCircle(center: o + Offset(r * 0.55, -r * 0.35), radius: r * 0.85)),
    );
    c.drawPath(moon, Paint()..color = _moon);
    // звёздочка мерцает
    final a = (0.35 + 0.65 * (0.5 + 0.5 * math.sin(p * 2 * math.pi))).clamp(0.0, 1.0);
    final star = o + Offset(r * 1.05, r * 0.55);
    final sp = Paint()
      ..color = _moon.withValues(alpha: a)
      ..strokeWidth = r * 0.12
      ..strokeCap = StrokeCap.round;
    c.drawLine(star - Offset(r * 0.22, 0), star + Offset(r * 0.22, 0), sp);
    c.drawLine(star - Offset(0, r * 0.22), star + Offset(0, r * 0.22), sp);
  }

  void _drawCloud(Canvas c, Rect r, Color color) {
    final h = r.height;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Rect.fromLTRB(r.left, r.top + h * 0.45, r.right, r.bottom), Radius.circular(h * 0.28)))
      ..addOval(Rect.fromCircle(center: Offset(r.left + r.width * 0.32, r.top + h * 0.55), radius: h * 0.32))
      ..addOval(Rect.fromCircle(center: Offset(r.left + r.width * 0.6, r.top + h * 0.42), radius: h * 0.42));
    c.drawShadow(path, Colors.black, 1.5, false);
    c.drawPath(path, Paint()..color = color);
  }

  /// Капли / снежинки из тучи: три струи, каждая со своим сдвигом по времени.
  void _drawFall(Canvas c, double s, double p) {
    for (var i = 0; i < 3; i++) {
      final x0 = s * (0.3 + i * 0.2);
      final snowFlake = sky == CtSky.snow || (sky == CtSky.sleet && i == 1);
      final speed = snowFlake ? 1.0 : 2.0; // снег падает медленнее
      final f = ((p * speed) + i * 0.37) % 1.0;
      final y = s * (0.5 + f * 0.42);
      final fade = (1 - f).clamp(0.0, 1.0);
      if (snowFlake) {
        final x = x0 + math.sin((f + i) * 2 * math.pi) * s * 0.04;
        c.drawCircle(Offset(x, y), s * 0.055, Paint()..color = Colors.white.withValues(alpha: fade));
      } else {
        final len = sky == CtSky.drizzle ? s * 0.07 : s * 0.13;
        c.drawLine(
          Offset(x0, y),
          Offset(x0 - s * 0.03, y + len),
          Paint()
            ..color = _rain.withValues(alpha: fade)
            ..strokeWidth = s * (sky == CtSky.drizzle ? 0.045 : 0.06)
            ..strokeCap = StrokeCap.round,
        );
      }
    }
  }

  /// Молния вспыхивает дважды за цикл.
  void _drawBolt(Canvas c, double s, double p) {
    final flash = (p > 0.1 && p < 0.16) || (p > 0.22 && p < 0.3);
    final path = Path()
      ..moveTo(s * 0.55, s * 0.42)
      ..lineTo(s * 0.38, s * 0.7)
      ..lineTo(s * 0.5, s * 0.7)
      ..lineTo(s * 0.42, s * 0.95)
      ..lineTo(s * 0.66, s * 0.62)
      ..lineTo(s * 0.53, s * 0.62)
      ..lineTo(s * 0.62, s * 0.42)
      ..close();
    c.drawPath(path, Paint()..color = _bolt.withValues(alpha: flash ? 1 : 0.55));
  }

  @override
  bool shouldRepaint(_SkyPainter old) => old.sky != sky || old.day != day || old.t != t;
}
