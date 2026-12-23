import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'weather.dart';

/// Объёмный значок погоды с заметной анимацией: солнце-шар с вращающимися «дышащими» лучами,
/// луна с кратерами, мерцающими звёздами и падающей звездой, тучи из объёмных клубов, которые
/// плывут слоями, капли-слёзы с брызгами, кружащиеся снежинки, молния со вспышкой всей тучи,
/// плывущие полосы тумана. Рисуется кодом и перерисовывается ~30 раз в секунду только сам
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

/// Шар туч: центр (x, y) и радиус — в долях ширины тучи / высоты / ширины.
const _puffs = [
  (0.31, 0.55, 0.25),
  (0.55, 0.40, 0.33),
  (0.77, 0.58, 0.22),
  (0.17, 0.76, 0.16),
  (0.36, 0.76, 0.19),
  (0.57, 0.76, 0.20),
  (0.80, 0.77, 0.16),
];

/// Звёзды вокруг луны: смещение в радиусах луны и период мерцания.
const _stars = [(1.15, 0.55, 1.6), (0.95, -1.0, 2.1), (-1.2, -0.9, 1.3), (1.45, -0.25, 2.7)];

/// Кратеры луны: смещение и радиус в радиусах луны.
const _craters = [(-0.3, 0.15, 0.18), (0.2, 0.4, 0.12), (0.05, -0.35, 0.1), (-0.45, -0.3, 0.07)];

/// Молния: точки в долях значка.
const _boltPoints = [(0.58, 0.4), (0.36, 0.7), (0.5, 0.7), (0.38, 0.98), (0.72, 0.6), (0.57, 0.6), (0.7, 0.4)];

class _SkyPainter extends CustomPainter {
  final CtSky sky;
  final bool day;
  final ValueNotifier<double> time;
  final double pulse;

  _SkyPainter(this.sky, this.day, this.time, this.pulse) : super(repaint: time);

  static const _sunCore = Color(0xFFFFFBE0);
  static const _sunMid = Color(0xFFFFC633);
  static const _sunEdge = Color(0xFFFF7A00);
  static const _sunDeep = Color(0xFFE05A00);
  static const _moon = Color(0xFFF6F1DC);
  static const _moonMid = Color(0xFFD9D3B8);
  static const _moonShade = Color(0xFF9C9784);
  static const _rain = Color(0xFF4FC8FF);
  static const _splash = Color(0xFFAAE6FF);
  static const _snow = Color(0xFFF2FAFF);
  static const _bolt = Color(0xFFFFE04A);
  static const _neon = Color(0xFF6FE7FF);
  static const _flashTint = Color(0xFFFFF6C8);
  static const _flashDeep = Color(0xFFE8D890);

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
        day ? _sun(canvas, s * 0.5, s * 0.5, s * 0.2) : _moonAndStars(canvas, s * 0.5, s * 0.5, s * 0.27);
      case CtSky.partly:
        day
            ? _sun(canvas, s * 0.38, s * 0.36, s * 0.16)
            : _moonAndStars(canvas, s * 0.4, s * 0.36, s * 0.22, stars: false);
        // туча заметно проплывает перед солнцем
        _cloud(canvas, s * 0.16 + _wave(7) * s * 0.09, s * 0.42 + _wave(3.5) * s * 0.015, s * 0.78, s * 0.44);
      case CtSky.cloudy:
        // два слоя с разной скоростью — объём за счёт параллакса
        _cloud(canvas, -_wave(8) * s * 0.07, s * 0.14 + _wave(4, 0.3) * s * 0.012, s * 0.66, s * 0.38, tone: 1);
        _cloud(canvas, s * 0.26 + _wave(6, 0.4) * s * 0.08, s * 0.4 + _wave(3.2) * s * 0.015, s * 0.72, s * 0.42);
      case CtSky.fog:
        _cloud(canvas, s * 0.16 + _wave(7) * s * 0.05, s * 0.04, s * 0.68, s * 0.34, tone: 1);
        _fog(canvas);
      case CtSky.drizzle:
      case CtSky.rain:
      case CtSky.sleet:
      case CtSky.snow:
      case CtSky.thunder:
        final thunder = sky == CtSky.thunder;
        final flash = thunder ? _flash() : 0.0;
        if (flash > 0) _glow(canvas, Offset(s * 0.5, s * 0.4), s * 0.5, _flashTint, 0.35 * flash, s * 0.2);
        switch (sky) {
          case CtSky.snow:
            _snowfall(canvas, 5, s * 0.14, s * 0.86, s * 0.42, s * 0.98);
          case CtSky.sleet:
            _drops(canvas, 3, 0.9, s * 0.15, s * 0.036, s * 0.16, s * 0.84, s * 0.46, s * 0.9, splash: true);
            _snowfall(canvas, 2, s * 0.25, s * 0.75, s * 0.44, s * 0.98);
          case CtSky.drizzle:
            _drops(canvas, 4, 1.4, s * 0.1, s * 0.028, s * 0.18, s * 0.86, s * 0.46, s * 0.88, splash: false);
          default:
            _drops(canvas, 5, 0.7, s * 0.17, s * 0.04, s * 0.14, s * 0.86, s * 0.46, s * 0.9, splash: true);
        }
        final tone = thunder ? 2 : (sky == CtSky.snow ? 0 : 1);
        _cloud(canvas, s * 0.06 + _wave(6) * s * 0.04, s * 0.02, s * 0.88, s * 0.46, tone: tone, flash: flash);
        if (thunder && flash > 0) _lightning(canvas, flash);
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

  /// Мягкое свечение.
  void _glow(Canvas c, Offset o, double r, Color color, double alpha, double blur) {
    c.drawCircle(
      o,
      r,
      Paint()
        ..color = color.withValues(alpha: alpha.clamp(0.0, 1.0))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur),
    );
  }

  /// Объёмный шар: свет сверху слева, тень справа снизу.
  void _sphere(Canvas c, double x, double y, double r, List<Color> colors, List<double> stops) {
    c.drawCircle(
      Offset(x, y),
      r,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset(x - r * 0.1, y - r * 0.12),
          r * 1.25,
          colors,
          stops,
          ui.TileMode.clamp,
          null,
          Offset(x - r * 0.38, y - r * 0.42),
          0,
        ),
    );
  }

  void _sun(Canvas c, double x, double y, double r) {
    final o = Offset(x, y);
    final breath = 0.5 + 0.5 * _wave(2.4);
    // дышащий ореол
    _glow(c, o, r * (1.7 + 0.35 * breath), _sunMid, 0.35 + 0.25 * breath, r * 0.6);
    // 12 лучей: длинные и короткие, вращаются и «дышат» волной
    final turn = t * 2 * math.pi / 9;
    for (var i = 0; i < 12; i++) {
      final a = turn + i * 2 * math.pi / 12;
      final long = i.isEven;
      final len = r * (long ? 0.62 : 0.38) * (0.75 + 0.45 * (0.5 + 0.5 * _wave(1.3, i / 12)));
      final d = Offset(math.cos(a), math.sin(a));
      final n = Offset(-d.dy, d.dx);
      final w = r * (long ? 0.17 : 0.12);
      final base = o + d * r * 1.22, tip = o + d * (r * 1.22 + len);
      c.drawPath(
        Path()
          ..moveTo(base.dx + n.dx * w, base.dy + n.dy * w)
          ..lineTo(tip.dx, tip.dy)
          ..lineTo(base.dx - n.dx * w, base.dy - n.dy * w)
          ..close(),
        Paint()..shader = ui.Gradient.linear(base, tip, [_sunMid, _sunEdge.withValues(alpha: 0.15)]),
      );
    }
    _sphere(c, x, y, r, const [_sunCore, _sunMid, _sunEdge, _sunDeep], const [0, 0.45, 0.85, 1]);
    // блик
    c.save();
    c.translate(x - r * 0.36, y - r * 0.42);
    c.rotate(-0.6);
    c.drawOval(Rect.fromCenter(center: Offset.zero, width: r * 0.52, height: r * 0.32),
        Paint()..color = Colors.white.withValues(alpha: 0.7));
    c.restore();
    // светлый ободок пульсирует вместе с ореолом
    c.drawCircle(
      o,
      r * 0.97,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.06
        ..color = Colors.white.withValues(alpha: 0.25 + 0.2 * breath),
    );
  }

  void _moonAndStars(Canvas c, double x, double y, double r, {bool stars = true}) {
    final o = Offset(x, y);
    final breath = 0.5 + 0.5 * _wave(3.5);
    _glow(c, o, r * (1.45 + 0.15 * breath), _moon, 0.25 + 0.15 * breath, r * 0.55);
    c.save();
    c.clipPath(Path()..addOval(Rect.fromCircle(center: o, radius: r)));
    _sphere(c, x, y, r, const [Colors.white, _moon, _moonMid, _moonShade], const [0, 0.35, 0.7, 1]);
    // кратеры: тень внутри, светлый край
    for (final (dx, dy, rr) in _craters) {
      final cc = Offset(x + dx * r, y + dy * r), cr = r * rr;
      c.drawCircle(
        cc,
        cr,
        Paint()
          ..shader = ui.Gradient.radial(
            cc,
            cr,
            const [Color(0x8C78725C), Color(0x59969078), Color(0x66FFFFFF)],
            const [0, 0.8, 1],
            ui.TileMode.clamp,
            null,
            cc + Offset(cr * 0.3, cr * 0.3),
            0,
          ),
      );
    }
    // тень, из-за которой виден серп
    final sc = Offset(x + r * 0.62, y - r * 0.3);
    c.drawRect(
      Rect.fromCircle(center: o, radius: r),
      Paint()
        ..shader = ui.Gradient.radial(
          sc,
          r * 1.05,
          const [Color(0xEB0A1228), Color(0xEB0A1228), Color(0x000A1228)],
          const [0, 0.52, 1],
        ),
    );
    c.restore();
    if (!stars) return;
    for (var i = 0; i < _stars.length; i++) {
      final (dx, dy, period) = _stars[i];
      final k = 0.5 + 0.5 * _wave(period, i / _stars.length);
      _sparkle(c, Offset(x + dx * r, y + dy * r), r * (0.1 + 0.16 * k), k);
    }
    // падающая звезда раз в 6 секунд
    final f = (t / 6) % 1.0;
    if (f < 0.18) {
      final q = f / 0.18;
      final head = Offset(x - r * 1.4 + q * r * 1.6, y - r * 1.5 + q * r * 0.9);
      final tail = head - Offset(r * 0.6, r * 0.34);
      c.drawLine(
        tail,
        head,
        Paint()
          ..shader = ui.Gradient.linear(
              tail, head, [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: math.sin(q * math.pi))])
          ..strokeWidth = r * 0.07
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  /// Четырёхлучевая искорка со свечением; [k] — яркость 0…1.
  void _sparkle(Canvas c, Offset o, double r, double k) {
    _glow(c, o, r * 0.7, const Color(0xFFB4E6FF), 0.5 * k, r * 0.5);
    final p = Path()
      ..moveTo(o.dx, o.dy - r)
      ..quadraticBezierTo(o.dx, o.dy, o.dx + r, o.dy)
      ..quadraticBezierTo(o.dx, o.dy, o.dx, o.dy + r)
      ..quadraticBezierTo(o.dx, o.dy, o.dx - r, o.dy)
      ..quadraticBezierTo(o.dx, o.dy, o.dx, o.dy - r)
      ..close();
    c.drawPath(p, Paint()..color = Colors.white.withValues(alpha: 0.35 + 0.65 * k));
  }

  /// Туча из отдельных объёмных «клубов» с мягкой тенью снизу.
  /// [tone]: 0 — белая, 1 — серая, 2 — грозовая; [flash] — подсветка молнией.
  void _cloud(Canvas c, double x, double y, double w, double h, {int tone = 0, double flash = 0}) {
    const his = [Colors.white, Color(0xFFEEF2F8), Color(0xFFB9C2D2)];
    const mids = [Color(0xFFE7EEF7), Color(0xFFB8C3D3), Color(0xFF6C778B)];
    const los = [Color(0xFF9FB1C8), Color(0xFF7D8BA1), Color(0xFF3A4356)];
    final shadow = Paint()
      ..color = Colors.black.withValues(alpha: 0.45)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, h * 0.1);
    for (final (px, py, pr) in _puffs) {
      c.drawCircle(Offset(x + px * w, y + py * h + h * 0.12), pr * w, shadow);
    }
    final colors = [
      Color.lerp(his[tone], Colors.white, flash)!,
      Color.lerp(mids[tone], _flashTint, flash * 0.8)!,
      Color.lerp(los[tone], _flashDeep, flash * 0.6)!,
    ];
    for (final (px, py, pr) in _puffs) {
      _sphere(c, x + px * w, y + py * h, pr * w, colors, const [0, 0.55, 1]);
    }
  }

  /// Капли-слёзы падают с ускорением; у ливня внизу расходятся брызги.
  void _drops(Canvas c, int n, double period, double len, double r, double x0, double x1, double yTop, double yBot,
      {required bool splash}) {
    for (var i = 0; i < n; i++) {
      final phase = (i * 0.618) % 1.0;
      final f = (t / period + phase) % 1.0;
      final x = x0 + (x1 - x0) * ((i + 0.5) / n) + f * s * 0.04;
      final y = yTop + (yBot - yTop) * math.pow(f, 1.3);
      final a = (math.min(1.0, f * 5) * math.min(1.0, (1 - f) * 6)).clamp(0.0, 1.0);
      final drop = Path()
        ..moveTo(x - len * 0.18, y - len)
        ..quadraticBezierTo(x + r, y - r * 0.5, x + r, y)
        ..arcTo(Rect.fromCircle(center: Offset(x, y), radius: r), 0, math.pi, false)
        ..quadraticBezierTo(x - r, y - r * 0.5, x - len * 0.18, y - len)
        ..close();
      c.drawPath(
        drop,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(x, y - len),
            Offset(x, y + r),
            [_rain.withValues(alpha: 0), _rain.withValues(alpha: 0.85 * a), const Color(0xFFEBFAFF).withValues(alpha: a)],
            const [0, 0.6, 1],
          ),
      );
      c.drawCircle(Offset(x - r * 0.35, y - r * 0.2), r * 0.3, Paint()..color = Colors.white.withValues(alpha: 0.8 * a));
      if (!splash) continue;
      final sf = (t / period + phase + 0.02) % 1.0;
      if (sf < 0.25) {
        final q = sf / 0.25;
        c.drawOval(
          Rect.fromCenter(
              center: Offset(x + s * 0.04, yBot + r), width: 2 * r * (0.6 + 2.2 * q), height: 2 * r * (0.25 + 0.7 * q)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = s * 0.02
            ..color = _splash.withValues(alpha: 0.8 * (1 - q)),
        );
      }
    }
  }

  /// Снежинки разного размера (ближе/дальше) кружатся и покачиваются.
  void _snowfall(Canvas c, int n, double x0, double x1, double yTop, double yBot) {
    for (var i = 0; i < n; i++) {
      final phase = (i * 0.618) % 1.0;
      final depth = 0.7 + 0.3 * ((i * 0.37) % 1.0);
      final f = (t / (3.2 / depth) + phase) % 1.0;
      final x = x0 + (x1 - x0) * ((i + 0.5) / n) + math.sin((t / 2.1 + i) * 2 * math.pi) * s * 0.05;
      final y = yTop + (yBot - yTop) * f;
      final a = (math.min(1.0, f * 5) * math.min(1.0, (1 - f) * 5)).clamp(0.0, 1.0);
      _flake(c, Offset(x, y), s * 0.075 * depth, t * 1.2 * (i.isOdd ? 1 : -1) + i, a * depth);
    }
  }

  void _flake(Canvas c, Offset o, double r, double angle, double alpha) {
    _glow(c, o, r * 1.1, _neon, 0.35 * alpha, r * 0.5);
    final p = Paint()
      ..color = _snow.withValues(alpha: alpha)
      ..strokeWidth = r * 0.24
      ..strokeCap = StrokeCap.round;
    for (var k = 0; k < 3; k++) {
      final a = angle + k * math.pi / 3;
      final d = Offset(math.cos(a), math.sin(a)) * r;
      c.drawLine(o - d, o + d, p);
      // веточки на каждом луче
      for (final sign in const [-1.0, 1.0]) {
        final b = o + d * 0.55 * sign;
        for (final bend in const [-0.7, 0.7]) {
          final a2 = a + bend + (sign < 0 ? math.pi : 0);
          c.drawLine(b, b + Offset(math.cos(a2), math.sin(a2)) * r * 0.35, p);
        }
      }
    }
    c.drawCircle(o, r * 0.2, Paint()..color = Colors.white.withValues(alpha: alpha));
  }

  /// Вспышка молнии: двойной удар и затухание, раз в 3,4 секунды.
  double _flash() {
    final f = (t / 3.4) % 1.0;
    if (f < 0.04) return 1;
    if (f < 0.07) return 0.25;
    if (f < 0.11) return 0.9;
    if (f < 0.2) return 0.9 * (1 - (f - 0.11) / 0.09);
    return 0;
  }

  void _lightning(Canvas c, double flash) {
    final path = Path();
    for (var i = 0; i < _boltPoints.length; i++) {
      final (px, py) = _boltPoints[i];
      i == 0 ? path.moveTo(px * s, py * s) : path.lineTo(px * s, py * s);
    }
    path.close();
    c.drawPath(
      path,
      Paint()
        ..color = _bolt.withValues(alpha: 0.8 * flash)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.05),
    );
    c.drawPath(
      path,
      Paint()
        ..shader = ui.Gradient.linear(Offset(0, s * 0.4), Offset(0, s),
            [Colors.white.withValues(alpha: flash), _bolt.withValues(alpha: flash)]),
    );
  }

  /// Полосы тумана плывут в разные стороны, по ним бежит перелив.
  void _fog(Canvas c) {
    for (var i = 0; i < 4; i++) {
      final y = s * (0.3 + i * 0.17) + _wave(3.0 + i, i / 4) * s * 0.015;
      final dx = _wave(4.5 + i, i / 3) * s * 0.07 * (i.isOdd ? 1 : -1);
      final x0 = s * (0.08 + (i % 2) * 0.06) + dx;
      final x1 = s * (0.92 - ((i + 1) % 2) * 0.06) + dx;
      final h = s * 0.085;
      final shine = 0.5 + 0.5 * _wave(2.6, i / 4);
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTRB(x0, y - h / 2, x1, y + h / 2), Radius.circular(h / 2)),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(x0, 0),
            Offset(x1, 0),
            const [
              Color(0x00E1EEFA),
              Color(0xBFE1EEFA),
              Colors.white,
              Color(0xBFCDDEF0),
              Color(0x00CDDEF0),
            ],
            [0, 0.15, 0.25 + 0.5 * shine, 0.85, 1],
          )
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.01),
      );
    }
  }

  @override
  bool shouldRepaint(_SkyPainter old) =>
      old.sky != sky || old.day != day || old.time != time || old.pulse != pulse;
}
