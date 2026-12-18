import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'clock.dart';

/// Затемнение экрана ТВ на долгой паузе (как в SmartTube): неподвижный кадр
/// не выжигает экран, а после [sleepAfter] телевизор снова может уснуть сам.
/// Любая кнопка пульта возвращает картинку (это нажатие больше ничего не делает).
class CtPauseDim extends StatefulWidget {
  final bool playing;

  static const dimAfter = Duration(minutes: 3);
  static const sleepAfter = Duration(minutes: 20);

  const CtPauseDim({super.key, required this.playing});

  @override
  State<CtPauseDim> createState() => _CtPauseDimState();
}

class _CtPauseDimState extends State<CtPauseDim> {
  Timer? _dim, _sleep;
  bool _dark = false;
  bool _released = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _arm();
  }

  @override
  void didUpdateWidget(CtPauseDim old) {
    super.didUpdateWidget(old);
    if (old.playing != widget.playing) _arm();
  }

  void _arm() {
    _dim?.cancel();
    _sleep?.cancel();
    if (widget.playing) {
      if (_dark) setState(() => _dark = false);
      if (_released) {
        _released = false;
        unawaited(WakelockPlus.enable());
      }
      return;
    }
    _dim = Timer(CtPauseDim.dimAfter, () {
      if (mounted) setState(() => _dark = true);
    });
    _sleep = Timer(CtPauseDim.sleepAfter, () {
      _released = true;
      unawaited(WakelockPlus.disable());
    });
  }

  bool _onKey(KeyEvent e) {
    if (!_dark) {
      // нажатие на паузе — отсчёт затемнения заново
      if (!widget.playing && e is KeyDownEvent) _arm();
      return false;
    }
    if (e is KeyDownEvent) {
      setState(() => _dark = false);
      _arm();
      if (_released) {
        _released = false;
        unawaited(WakelockPlus.enable());
      }
    }
    // проглатываем: первое нажатие только будит экран
    return true;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _dim?.cancel();
    _sleep?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !_dark,
      child: GestureDetector(
        onTap: () {
          setState(() => _dark = false);
          _arm();
        },
        child: AnimatedOpacity(
          opacity: _dark ? 1 : 0,
          duration: const Duration(milliseconds: 800),
          child: Container(
            color: Colors.black.withValues(alpha: 0.88),
            alignment: Alignment.center,
            child: _dark
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    CtClock(
                        style: Theme.of(context)
                            .textTheme
                            .displayMedium
                            ?.copyWith(color: Colors.white70, fontWeight: FontWeight.w300)),
                    const SizedBox(height: 12),
                    const Text('Пауза — нажмите любую кнопку',
                        style: TextStyle(color: Colors.white54, fontSize: 18)),
                  ])
                : null,
          ),
        ),
      ),
    );
  }
}
