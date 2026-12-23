import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../player/states/player.dart';
import 'clock.dart';
import 'prefs.dart';
import 'weather.dart';

/// Плашка в правом верхнем углу плеера (телефон, планшет, ТВ): часы, сколько осталось
/// до конца ролика и погода. Видна только когда кнопки плеера скрыты ([visible]).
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
    final showLeft = CtPrefs.hudRemaining.value;
    final showWeather = CtPrefs.hudWeather.value;

    final pos = context.select((PlayerCubit c) => c.state.position.inSeconds);
    final speed = context.select((PlayerCubit c) => c.state.speed);
    final live = context.select((PlayerCubit c) => c.state.currentlyPlaying?.liveNow ?? false);
    final length = context.select((PlayerCubit c) =>
        c.state.currentlyPlaying?.lengthSeconds ?? c.state.offlineCurrentlyPlaying?.lengthSeconds ?? 0);

    // осталось в реальном времени: на скорости 1,5× ролик закончится раньше
    final leftSec = (length > 0 && !live && speed > 0) ? ((length - pos) / speed).ceil() : 0;

    final fs = widget.tv ? 24.0 : (widget.compact ? 12.0 : 15.0);
    final style = TextStyle(
      color: Colors.white.withValues(alpha: 0.92),
      fontSize: fs,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
      shadows: const [Shadow(blurRadius: 4, color: Colors.black54)],
      height: 1.1,
    );
    final gap = SizedBox(width: fs * 0.6);
    Widget dot() => Padding(
          padding: EdgeInsets.symmetric(horizontal: fs * 0.1),
          child: Text('·', style: style.copyWith(color: Colors.white54)),
        );

    final items = <Widget>[CtClock(style: style)];
    if (showLeft && leftSec > 0) items.addAll([gap, dot(), gap, Text(ctHudLeft(leftSec), style: style)]);
    if (showWeather) {
      items.add(ValueListenableBuilder<CtWeatherNow?>(
        valueListenable: CtWeather.now,
        builder: (context, w, _) => w == null
            ? const SizedBox.shrink()
            : Row(mainAxisSize: MainAxisSize.min, children: [
                gap,
                dot(),
                gap,
                CtWeatherIcon(sky: w.sky, day: w.day, size: fs * 1.45, animate: widget.visible),
                SizedBox(width: fs * 0.3),
                Text(w.tempText, style: style),
              ]),
      ));
    }

    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: widget.visible ? 1 : 0,
        duration: const Duration(milliseconds: 250),
        child: Transform.translate(
          offset: _shifts[_shift],
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: fs * 0.7, vertical: fs * 0.35),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(fs),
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
