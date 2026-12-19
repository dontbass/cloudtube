import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';

import 'trace.dart';

/// Плавность интерфейса — в журнал воспроизведения (ТВ). Первые 4 минуты после запуска —
/// каждые 5 с, дальше — раз в 10 с и только при медленных кадрах:
/// сколько кадров, сколько дольше 16 мс, где время — сборка (UI-поток Dart) или отрисовка (GPU),
/// и самая долгая «заморозка» UI-потока (тогда нажатия пульта копятся и курсор запаздывает).
abstract final class CtFrameStats {
  static int _n = 0, _slow = 0, _buildMax = 0, _rasterMax = 0, _buildSum = 0, _rasterSum = 0, _lagMax = 0;
  static Timer? _t;
  // ignore: unused_field
  static Timer? _probe;
  static final _started = DateTime.now();
  static DateTime _last = DateTime.now();

  static void start() {
    if (_t != null) return;
    try {
      final v = ui.PlatformDispatcher.instance.views.first;
      final d = v.display;
      CtTrace.mark('экран: ${v.physicalSize.width.round()}×${v.physicalSize.height.round()} px, '
          'масштаб ${v.devicePixelRatio.toStringAsFixed(2)}, ${d.refreshRate.round()} Гц');
    } catch (_) {}
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    // «пульс» UI-потока: таймер на 100 мс — насколько он опаздывает, настолько поток был занят
    _last = DateTime.now();
    _probe = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final now = DateTime.now();
      final lag = now.difference(_last).inMilliseconds - 100;
      if (lag > _lagMax) _lagMax = lag;
      // заметная «заморозка» — отдельной строкой: по соседним строкам видно, что её вызвало
      if (lag > 300) CtTrace.mark('⏸ интерфейс стоял $lag мс');
      _last = now;
    });
    _t = Timer.periodic(const Duration(seconds: 5), (_) => _flush());
  }

  static void _onTimings(List<ui.FrameTiming> ts) {
    for (final t in ts) {
      final b = t.buildDuration.inMicroseconds, r = t.rasterDuration.inMicroseconds;
      _n++;
      _buildSum += b;
      _rasterSum += r;
      if (b > _buildMax) _buildMax = b;
      if (r > _rasterMax) _rasterMax = r;
      if (t.totalSpan.inMicroseconds > 16700) _slow++;
    }
  }

  static int _ticks = 0;

  static void _flush() {
    final up = DateTime.now().difference(_started).inSeconds;
    final early = up < 240;
    _ticks++;
    // после 4 минут — раз в 10 с и только если есть что показать
    if (!early && _ticks.isOdd) return;
    if (early || _slow > 0 || _lagMax > 200) {
      String ms(int us) => (us / 1000).toStringAsFixed(0);
      CtTrace.mark('кадры (${up}с): ${_n == 0 ? 'нет' : '$_n, медл. $_slow · сборка ${ms(_buildSum ~/ _n)}/${ms(_buildMax)} мс · '
          'отрисовка ${ms(_rasterSum ~/ _n)}/${ms(_rasterMax)} мс'} · UI-поток занят до $_lagMax мс');
    }
    _n = _slow = _buildMax = _rasterMax = _buildSum = _rasterSum = _lagMax = 0;
  }
}
