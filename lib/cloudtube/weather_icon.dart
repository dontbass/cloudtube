import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'weather.dart';

/// Объёмный «неоновый» значок погоды с анимацией: солнце с дышащим ореолом и вращающимися
/// лучами, луна со звёздами, тучи с бликом и тенью, светящиеся капли и снежинки, молния со
/// вспышкой, переливы тумана. Рисуется кодом и перерисовывается ~30 раз в секунду только сам
/// (отдельный слой) — видео и остальной экран это не трогает. [animate] = false — один кадр.
///
/// [pulse] — 0…1: всплеск при смене погоды (значок подрастает, вокруг расходится кольцо).
class CtWeatherIcon extends StatefulWidget {
  final CtSky sky;
  final bool day;
  final double size;
  final bool animate;
  final double pulse;

  const CtWeatherIcon(
      {super.key, required this.sky, this.day = true, this.size = 24, this.animate = true, this.pulse = 0});

  @override
  State<CtWeatherIcon> createState() => _CtWeatherIconState();
}

class _CtWeatherIconState extends State<CtWeatherIcon> {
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
      _timer = Timer.periodic(const Duration(milliseconds: 33), (_) => _t.value = _clock.elapsedMilliseconds / 1000);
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
  Widget build(BuildContext context) {
    final p = widget.pulse.clamp(0.0, 1.0);
    // всплеск: быстро вырос — плавно вернулся
    final grow = 1 + 0.35 * math.sin(p * math.pi);
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: Transform.scale(
          scale: grow,
          child: CustomPaint(painter: _SkyPainter(widget.sky, widget.day, _t, p)),
        ),
      ),
    );
  }
}

/// Значок погоды, который сам «пульсирует», когда погода заметно изменилась
/// ([CtWeather.changedAt]). Если перемена случилась, пока значок не был виден
/// ([active] = false), всплеск покажется, как только он появится (в течение получаса).
class CtWeatherBadge extends StatefulWidget {
  final CtSky sky;
  final bool day;
  final double size;
  final bool active;

  const CtWeatherBadge({super.key, required this.sky, required this.day, required this.size, this.active = true});

  @override
  State<CtWeatherBadge> createState() => _CtWeatherBadgeState();
}

class _CtWeatherBadgeState extends State<CtWeatherBadge> with SingleTickerProviderStateMixin {
  static DateTime _shownFor = DateTime(2000); // одна перемена — один всплеск на всех значках
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 3600));

  @override
  void initState() {
    super.initState();
    CtWeather.changedAt.addListener(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didUpdateWidget(CtWeatherBadge old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _check();
  }

  void _check() {
    final at = CtWeather.changedAt.value;
    if (!mounted || !widget.active || at == null || _c.isAnimating) return;
    if (!at.isAfter(_shownFor) || DateTime.now().difference(at) > const Duration(minutes: 30)) return;
    _shownFor = at;
    unawaited(_c.forward(from: 0));
  }

  @override
  void dispose() {
    CtWeather.changedAt.removeListener(_check);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (context, _) => CtWeatherIcon(
          sky: widget.sky,
          day: widget.day,
          size: widget.size,
          animate: widget.active,
          // три всплеска подряд
          pulse: _c.isAnimating ? (_c.value * 3) % 1.0 : 0,
        ),
      );
}

class _SkyPainter extends CustomPainter {
  final CtSky sky;
  final bool day;
  final ValueNotifier<double> time;
  final double pulse;

  _SkyPainter(this.sky, this.day, this.time, this.pulse) : super(repaint: time);

  static const _sunCore = Color(0xFFFFF6C2);
  static const _sunMid = Color(0xFFFFC233);
  static const _sunEdge = Color(0xFFFF8A00);
  static const _moon = Color(0xFFF3EDD3);
  static const _moonShade = Color(0xFFB9B39A);
  static const _rain = Color(0xFF52D2FF);
  static const _snow = Color(0xFFE9F7FF);
  static const _bolt = Color(0xFFFFE45C);
  static const _neon = Color(0xFF6FE7FF);

  late double s;
  late double t;

  /// Синус с периодом [period] секунд и сдвигом [phase] (0…1).
  double _wave(double period, [double phase = 0]) => math.sin((t / period + phase) * 2 * math.pi);

  @override
  void paint(Canvas canvas, Size size) {
    s = size.width;
    t = time.value;
    if (pulse > 0) _drawPulseRing(canvas);
    switch (sky) {
      case CtSky.clear:
        day ? _sun(canvas, Offset(s * 0.5, s * 0.5), s * 0.2) : _moonAndStars(canvas, Offset(s * 0.5, s * 0.5), s * 0.27);
      case CtSky.partly:
        day
            ? _sun(canvas, Offset(s * 0.36, s * 0.36), s * 0.16)
            : _moonAndStars(canvas, Offset(s * 0.38, s * 0.36), s * 0.21);
        _cloud(canvas, Rect.fromLTWH(s * 0.2 + _wave(6) * s * 0.03, s * 0.42, s * 0.76, s * 0.44));
      case CtSky.cloudy:
        _cloud(canvas, Rect.fromLTWH(s * 0.02 - _wave(7) * s * 0.03, s * 0.2, s * 0.62, s * 0.38), dark: true);
        _cloud(canvas, Rect.fromLTWH(s * 0.24 + _wave(6, 0.3) * s * 0.04, s * 0.38, s * 0.72, s * 0.44));
      case CtSky.fog:
        _fog(canvas);
      case CtSky.drizzle:
      case CtSky.rain:
      case CtSky.sleet:
      case CtSky.snow:
      case CtSky.thunder:
        final flash = sky == CtSky.thunder ? _flash() : 0.0;
        _fall(canvas);
        if (sky == CtSky.thunder) _lightning(canvas, flash);
        _cloud(canvas, Rect.fromLTWH(s * 0.08 + _wave(6) * s * 0.025, s * 0.08, s * 0.84, s * 0.48),
            dark: sky == CtSky.thunder || sky == CtSky.rain, flash: flash);
    }
  }

  /// Кольцо, расходящееся от значка при смене погоды.
  void _drawPulseRing(Canvas c) {
    final r = s * (0.3 + 0.45 * pulse);
    final a = (1 - pulse) * 0.9;
    c.drawCircle(
      Offset(s / 2, s / 2),
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.06 * (1 - pulse) + 0.5
        ..color = _neon.withValues(alpha: a)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.02),
    );
  }

  void _glow(Canvas c, Offset o, double r, Color color, double alpha) {
    c.drawCircle(
      o,
      r,
      Paint()
        ..color = color.withValues(alpha: alpha.clamp(0.0, 1.0))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.5),
    );
  }

  void _sun(Canvas c, Offset o, double r) {
    // дышащий ореол
    _glow(c, o, r * (1.75 + 0.2 * _wave(3)), _sunMid, 0.45 + 0.15 * _wave(3));
    // лучи: заострённые, с переливом, вращаются и меняют длину
    final turn = t * 2 * math.pi / 14;
    for (var i = 0; i < 10; i++) {
      final a = turn + i * math.pi / 5;
      final len = r * (0.55 + 0.25 * (0.5 + 0.5 * _wave(1.8, i / 10)));
      final d = Offset(math.cos(a), math.sin(a));
      final n = Offset(-d.dy, d.dx);
      final base = o + d * r * 1.28, tip = o + d * (r * 1.28 + len);
      final ray = Path()
        ..moveTo(base.dx + n.dx * r * 0.16, base.dy + n.dy * r * 0.16)
        ..lineTo(tip.dx, tip.dy)
        ..lineTo(base.dx - n.dx * r * 0.16, base.dy - n.dy * r * 0.16)
        ..close();
      c.drawPath(ray, Paint()..shader = LinearGradient(colors: [_sunMid, _sunEdge.withValues(alpha: 0.2)])
          .createShader(Rect.fromPoints(base, tip)));
    }
    // объёмный шар: свет сверху слева
    c.drawCircle(
      o,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.4),
          radius: 1.05,
          colors: const [_sunCore, _sunMid, _sunEdge],
          stops: const [0, 0.55, 1],
        ).createShader(Rect.fromCircle(center: o, radius: r)),
    );
    // блик
    c.drawCircle(o + Offset(-r * 0.35, -r * 0.38), r * 0.22, Paint()..color = Colors.white.withValues(alpha: 0.55));
  }

  void _moonAndStars(Canvas c, Offset o, double r) {
    _glow(c, o, r * (1.5 + 0.12 * _wave(4)), _moon, 0.28 + 0.1 * _wave(4));
    final moon = Path.combine(
      PathOperation.difference,
      Path()..addOval(Rect.fromCircle(center: o, radius: r)),
      Path()..addOval(Rect.fromCircle(center: o + Offset(r * 0.55, -r * 0.35), radius: r * 0.85)),
    );
    c.drawPath(
      moon,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.5, 0.2),
          radius: 1.1,
          colors: const [Colors.white, _moon, _moonShade],
          stops: const [0, 0.45, 1],
        ).createShader(Rect.fromCircle(center: o, radius: r)),
    );
    // три звезды мерцают вразнобой
    const stars = [Offset(1.05, 0.5), Offset(0.95, -0.95), Offset(-1.15, -0.85)];
    for (var i = 0; i < stars.length; i++) {
      final k = 0.5 + 0.5 * _wave(1.6 + i * 0.5, i / 3);
      _sparkle(c, o + stars[i] * r, r * (0.14 + 0.1 * k), Colors.white.withValues(alpha: 0.35 + 0.65 * k));
    }
  }

  /// Четырёхлучевая искорка.
  void _sparkle(Canvas c, Offset o, double r, Color color) {
    final p = Path()
      ..moveTo(o.dx, o.dy - r)
      ..quadraticBezierTo(o.dx, o.dy, o.dx + r, o.dy)
      ..quadraticBezierTo(o.dx, o.dy, o.dx, o.dy + r)
      ..quadraticBezierTo(o.dx, o.dy, o.dx - r, o.dy)
      ..quadraticBezierTo(o.dx, o.dy, o.dx, o.dy - r)
      ..close();
    c.drawPath(p, Paint()..color = color);
  }

  Path _cloudPath(Rect r) {
    final h = r.height;
    return Path()
      ..addRRect(RRect.fromRectAndRadius(
          Rect.fromLTRB(r.left, r.top + h * 0.45, r.right, r.bottom), Radius.circular(h * 0.28)))
      ..addOval(Rect.fromCircle(center: Offset(r.left + r.width * 0.3, r.top + h * 0.56), radius: h * 0.32))
      ..addOval(Rect.fromCircle(center: Offset(r.left + r.width * 0.58, r.top + h * 0.42), radius: h * 0.42))
      ..addOval(Rect.fromCircle(center: Offset(r.left + r.width * 0.8, r.top + h * 0.62), radius: h * 0.26));
  }

  /// Туча с объёмом: мягкая тень, переход от светлого верха к тёмному низу и неоновая кромка.
  void _cloud(Canvas c, Rect r, {bool dark = false, double flash = 0}) {
    final path = _cloudPath(r);
    c.drawPath(
      path.shift(Offset(0, r.height * 0.1)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.45)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r.height * 0.1),
    );
    final top = dark ? const Color(0xFFD3DBE6) : Colors.white;
    final bottom = dark ? const Color(0xFF6E7C92) : const Color(0xFFAFC0D6);
    c.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(top, Colors.white, flash)!, Color.lerp(bottom, const Color(0xFFFFF3B0), flash)!],
        ).createShader(r),
    );
    c.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.025
        ..color = _neon.withValues(alpha: 0.35 + 0.25 * (0.5 + 0.5 * _wave(3)) + 0.4 * flash),
    );
  }

  /// Капли и снежинки из тучи: четыре струи со своим ритмом.
  void _fall(Canvas c) {
    for (var i = 0; i < 4; i++) {
      final x0 = s * (0.24 + i * 0.17);
      final flake = sky == CtSky.snow || (sky == CtSky.sleet && i.isOdd);
      final period = flake ? 2.6 : (sky == CtSky.drizzle ? 1.4 : 0.9);
      final f = ((t / period) + i * 0.29) % 1.0;
      final y = s * (0.5 + f * 0.46);
      final fade = math.sin(f * math.pi).clamp(0.0, 1.0); // плавно появляется и тает
      if (flake) {
        final x = x0 + math.sin((t / 1.7 + i) * 2 * math.pi) * s * 0.045;
        _flake(c, Offset(x, y), s * 0.07, t * 1.5 + i, fade);
      } else {
        final len = sky == CtSky.drizzle ? s * 0.08 : s * 0.15;
        final a = Offset(x0, y), b = Offset(x0 - s * 0.035, y + len);
        c.drawLine(
            a,
            b,
            Paint()
              ..color = _rain.withValues(alpha: 0.55 * fade)
              ..strokeWidth = s * 0.09
              ..strokeCap = StrokeCap.round
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.03));
        c.drawLine(
            a,
            b,
            Paint()
              ..shader = LinearGradient(colors: [_rain.withValues(alpha: 0.1 * fade), Colors.white.withValues(alpha: fade)])
                  .createShader(Rect.fromPoints(a, b))
              ..strokeWidth = s * (sky == CtSky.drizzle ? 0.04 : 0.055)
              ..strokeCap = StrokeCap.round);
      }
    }
  }

  void _flake(Canvas c, Offset o, double r, double angle, double alpha) {
    _glow(c, o, r * 1.1, _neon, 0.35 * alpha);
    final p = Paint()
      ..color = _snow.withValues(alpha: alpha)
      ..strokeWidth = r * 0.28
      ..strokeCap = StrokeCap.round;
    for (var k = 0; k < 3; k++) {
      final a = angle + k * math.pi / 3;
      final d = Offset(math.cos(a), math.sin(a)) * r;
      c.drawLine(o - d, o + d, p);
    }
  }

  /// Вспышка молнии: два коротких удара каждые 3 секунды.
  double _flash() {
    final f = (t / 3) % 1.0;
    if (f > 0.08 && f < 0.13) return 1;
    if (f > 0.18 && f < 0.24) return 0.7;
    return 0;
  }

  void _lightning(Canvas c, double flash) {
    final path = Path()
      ..moveTo(s * 0.56, s * 0.42)
      ..lineTo(s * 0.36, s * 0.72)
      ..lineTo(s * 0.5, s * 0.72)
      ..lineTo(s * 0.4, s * 0.98)
      ..lineTo(s * 0.68, s * 0.62)
      ..lineTo(s * 0.54, s * 0.62)
      ..lineTo(s * 0.64, s * 0.42)
      ..close();
    c.drawPath(
      path,
      Paint()
        ..color = _bolt.withValues(alpha: 0.3 + 0.6 * flash)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.06),
    );
    c.drawPath(path, Paint()..color = Color.lerp(_bolt.withValues(alpha: 0.65), Colors.white, flash)!);
  }

  void _fog(Canvas c) {
    for (var i = 0; i < 4; i++) {
      final dx = _wave(4 + i, i / 4) * s * 0.08;
      final y = s * (0.24 + i * 0.17);
      final a = Offset(s * 0.12 + dx, y), b = Offset(s * 0.88 + dx, y);
      c.drawLine(
        a,
        b,
        Paint()
          ..shader = LinearGradient(colors: [
            Colors.white.withValues(alpha: 0.05),
            Colors.white.withValues(alpha: 0.95),
            _neon.withValues(alpha: 0.6),
            Colors.white.withValues(alpha: 0.05),
          ], stops: [0, 0.35 + 0.15 * _wave(3, i / 4), 0.7, 1])
              .createShader(Rect.fromPoints(a, b + Offset(0, 1)))
          ..strokeWidth = s * 0.085
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(_SkyPainter old) =>
      old.sky != sky || old.day != day || old.time != time || old.pulse != pulse;
}
