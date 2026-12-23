import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'pause_saver.dart';

/// Заставка на долгой паузе (ТВ, телефон, планшет): экран затемняется, показываются часы,
/// дата, погода и перелистывающийся прогноз ([CtPauseSaver]). Неподвижный кадр не выжигает
/// экран, а после [sleepAfter] устройство снова может уснуть само.
/// Любая кнопка пульта или касание возвращает картинку (это нажатие больше ничего не делает).
class CtPauseDim extends StatefulWidget {
  final bool playing;

  /// ТВ: подсказка про пульт и крупнее; иначе — про касание.
  final bool tv;

  static const dimAfter = Duration(minutes: 3);
  static const sleepAfter = Duration(minutes: 20);

  const CtPauseDim({super.key, required this.playing, this.tv = true});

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
            color: Colors.black.withValues(alpha: 0.9),
            child: _dark ? CtPauseSaver(tv: widget.tv) : null,
          ),
        ),
      ),
    );
  }
}
