import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../player/states/player.dart';
import 'clock.dart';
import 'net_player.dart';
import 'prefs.dart';
import 'weather.dart';
import 'weather_icon.dart';

/// Плашка в правом верхнем углу плеера (телефон, планшет, ТВ): часы, сколько осталось
/// до конца ролика и погода — каждое включается отдельно. Видна только когда кнопки плеера скрыты ([visible]).
/// Что показывать — настройки «Плашка в плеере» ([CtPrefs.hud] и соседние).
///
/// Чтобы неподвижная картинка не отпечаталась на OLED-экране, плашка полупрозрачная
/// и раз в несколько минут сдвигается на пару пикселей.
class CtPlayerHud extends StatefulWidget {
  final bool visible;

  /// Крупнее — для телевизора.
  final bool tv;

  /// Мельче — для плеера не во весь экран (на телефоне в портрете).
  final bool compact;

  const CtPlayerHud({super.key, required this.visible, this.tv = false, this.compact = false});

  @override
  State<CtPlayerHud> createState() => _CtPlayerHudState();
}

class _CtPlayerHudState extends State<CtPlayerHud> {
  static const _shifts = [Offset.zero, Offset(-3, 0), Offset(-3, 3), Offset(0, 3)];
  Timer? _shiftTimer;
  int _shift = 0;

  @override
  void initState() {
    super.initState();
    _shiftTimer = Timer.periodic(const Duration(minutes: 3), (_) {
      if (!mounted) return;
      setState(() => _shift = (_shift + 1) % _shifts.length);
      _maybeRefreshWeather(); // долгий ролик: погода обновляется и без показа кнопок
    });
    _maybeRefreshWeather();
  }

  @override
  void didUpdateWidget(CtPlayerHud old) {
    super.didUpdateWidget(old);
    if (widget.visible && !old.visible) _maybeRefreshWeather();
  }

  void _maybeRefreshWeather() {
    if (CtPrefs.hud.value && CtPrefs.hudWeather.value) unawaited(CtWeather.refresh());
  }

  @override
  void dispose() {
    _shiftTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!CtPrefs.hud.value) return const SizedBox.shrink();
    final showClock = CtPrefs.hudClock.value;
    final showLeft = CtPrefs.hudRemaining.value;
    final showWeather = CtPrefs.hudWeather.value;
    final showBuffer = CtPrefs.hudBuffer.value;

    final pos = context.select((PlayerCubit c) => c.state.position.inSeconds);
    final speed = context.select((PlayerCubit c) => c.state.speed);
    final live = context.select((PlayerCubit c) => c.state.currentlyPlaying?.liveNow ?? false);
    final length = context.select((PlayerCubit c) =>
        c.state.currentlyPlaying?.lengthSeconds ?? c.state.offlineCurrentlyPlaying?.lengthSeconds ?? 0);

    // осталось в реальном времени: на скорости 1,5× ролик закончится раньше
    final leftSec = (length > 0 && !live && speed > 0) ? ((length - pos) / speed).ceil() : 0;

    final base = widget.tv ? 24.0 : (widget.compact ? 12.0 : 16.0);
    final fs = base * ctHudScale(CtPrefs.hudSize.value);
    final bg = CtPrefs.hudBg.value;
    final style = TextStyle(
      color: Colors.white,
      fontSize: fs,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
      // чёткая тёмная обводка + мягкая тень: текст читается и на белом снегу, и на ярком небе
      shadows: [
        Shadow(blurRadius: fs * 0.12, color: Colors.black),
        Shadow(blurRadius: fs * 0.35, color: Colors.black87),
        Shadow(offset: Offset(0, fs * 0.06), blurRadius: fs * 0.2, color: Colors.black),
      ],
      height: 1.1,
    );
    final gap = SizedBox(width: fs * 0.6);
    Widget dot() => Padding(
          padding: EdgeInsets.symmetric(horizontal: fs * 0.1),
          child: Text('·', style: style.copyWith(color: Colors.white70)),
        );

    // Каждый элемент включается отдельно: можно оставить, например, только погоду
    Widget plaque(CtWeatherNow? w) {
      final parts = <Widget>[
        if (showClock) CtClock(style: style),
        if (showLeft && leftSec > 0) Text(ctHudLeft(leftSec), style: style),
        if (showBuffer)
          ValueListenableBuilder<CtBufferInfo?>(
            valueListenable: ctBufferInfo,
            builder: (context, b, _) => b == null ? const SizedBox.shrink() : CtBufferBadge(info: b, fs: fs, style: style),
          ),
        if (showWeather && w != null)
          Row(mainAxisSize: MainAxisSize.min, children: [
            // значок крупнее текста — чтобы анимация была заметна
            CtWeatherBadge(sky: w.sky, day: w.day, size: fs * 2.2, active: widget.visible),
            SizedBox(width: fs * 0.25),
            Text(w.tempText, style: style),
          ]),
      ];
      if (parts.isEmpty) return const SizedBox.shrink();
      final items = <Widget>[
        for (var i = 0; i < parts.length; i++) ...[
          if (i > 0) ...[gap, dot(), gap],
          parts[i],
        ],
      ];
      return _frame(fs, bg, items);
    }

    if (!showWeather) return plaque(null);
    return ValueListenableBuilder<CtWeatherNow?>(
      valueListenable: CtWeather.now,
      builder: (context, w, _) => plaque(w),
    );
  }

  Widget _frame(double fs, int bg, List<Widget> items) {
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: widget.visible ? 1 : 0,
        duration: const Duration(milliseconds: 250),
        child: Transform.translate(
          offset: _shifts[_shift],
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: fs * 0.7, vertical: fs * 0.35),
            decoration: bg == 0
                ? null
                : BoxDecoration(
                    color: Colors.black.withValues(alpha: bg == 2 ? 0.72 : 0.48),
                    borderRadius: BorderRadius.circular(fs),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 1),
                    boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 8)],
                  ),
            child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: items),
          ),
        ),
      ),
    );
  }
}

/// «−12:34», у роликов от часа — «−1:02:15».
String ctHudLeft(int sec) {
  final h = sec ~/ 3600, m = (sec % 3600) ~/ 60, s = sec % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '\u2212$h:${two(m)}:${two(s)}' : '\u2212$m:${two(s)}';
}

/// Множитель размера плашки по настройке «Размер плашки» (0…3).
double ctHudScale(int size) => const [0.8, 1.0, 1.3, 1.65][size.clamp(0, 3)];

/// Подписи вариантов размера и фона — для экранов настроек.
const ctHudSizeNames = ['Маленький', 'Средний', 'Крупный', 'Очень крупный'];
const ctHudBgNames = ['Прозрачный', 'Полупрозрачный', 'Тёмный'];

/// Буфер в плашке: значок, полоска заполнения, сколько загружено вперёд и качество.
/// Цвет: зелёный — больше минуты, жёлтый — 20–60 с, красный — меньше 20 с или нет сети.
class CtBufferBadge extends StatelessWidget {
  final CtBufferInfo info;
  final double fs;
  final TextStyle style;

  const CtBufferBadge({super.key, required this.info, required this.fs, required this.style});

  @override
  Widget build(BuildContext context) {
    final a = info.ahead;
    final color = info.offline || a < 20
        ? const Color(0xFFFF6B6B)
        : a < 60
            ? const Color(0xFFFFD166)
            : const Color(0xFF7BE495);
    final w = fs * 3.2, h = fs * 0.36;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(info.offline ? Icons.cloud_off_rounded : Icons.downloading_rounded, size: fs * 1.15, color: color,
          shadows: style.shadows),
      SizedBox(width: fs * 0.3),
      Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(h),
          border: Border.all(color: Colors.black54, width: 0.6),
        ),
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: info.fill,
          heightFactor: 1,
          child: DecoratedBox(decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(h))),
        ),
      ),
      SizedBox(width: fs * 0.35),
      Text(ctMmss(a), style: style),
      if (info.height != null && info.height! > 0) Text(' · ${info.height}p', style: style.copyWith(color: Colors.white70)),
    ]);
  }
}

