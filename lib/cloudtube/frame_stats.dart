import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';

import 'trace.dart';

/// Плавность интерфейса — в журнал воспроизведения: раз в 10 с, если были медленные кадры,
/// сколько кадров, сколько дольше 16 мс и где тратится время: сборка (UI-поток) или
/// отрисовка (GPU). Плюс размер экрана, на котором рисует приложение.
abstract final class CtFrameStats {
  static int _n = 0, _slow = 0, _buildMax = 0, _rasterMax = 0, _buildSum = 0, _rasterSum = 0;
  static Timer? _t;

  static void start() {
    if (_t != null) return;
    try {
      final v = ui.PlatformDispatcher.instance.views.first;
      final d = v.display;
      CtTrace.mark('экран: ${v.physicalSize.width.round()}×${v.physicalSize.height.round()} px, '
          'масштаб ${v.devicePixelRatio.toStringAsFixed(2)}, ${d.refreshRate.round()} Гц');
    } catch (_) {}
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _t = Timer.periodic(const Duration(seconds: 10), (_) => _flush());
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

  static void _flush() {
    if (_n > 0 && _slow > 0) {
      String ms(int us) => (us / 1000).toStringAsFixed(1);
      CtTrace.mark('кадры: $_n, медленных $_slow · сборка ср ${ms(_buildSum ~/ _n)} / макс ${ms(_buildMax)} мс · '
          'отрисовка ср ${ms(_rasterSum ~/ _n)} / макс ${ms(_rasterMax)} мс');
    }
    _n = _slow = _buildMax = _rasterMax = _buildSum = _rasterSum = 0;
  }
}
