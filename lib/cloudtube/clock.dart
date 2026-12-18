import 'dart:async';

import 'package:flutter/material.dart';

/// Часы «ЧЧ:ММ» — в углу главной ТВ и в плеере (как в SmartTube): на ТВ под рукой нет
/// других часов. Обновляются ровно на смене минуты.
class CtClock extends StatefulWidget {
  final TextStyle? style;
  const CtClock({super.key, this.style});

  @override
  State<CtClock> createState() => _CtClockState();
}

class _CtClockState extends State<CtClock> {
  Timer? _t;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    final n = DateTime.now();
    _t = Timer(Duration(seconds: 60 - n.second, milliseconds: -n.millisecond + 50), () {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _schedule();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String two(int v) => v.toString().padLeft(2, '0');
    return Text('${two(_now.hour)}:${two(_now.minute)}',
        style: widget.style ??
            Theme.of(context).textTheme.titleLarge?.copyWith(
                color: Colors.white70, shadows: const [Shadow(blurRadius: 6, color: Colors.black54)]));
  }
}
