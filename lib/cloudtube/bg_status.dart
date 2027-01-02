import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../globals.dart' show fileDb;

/// Экран уведомлений: работает ли проверка по расписанию и кнопки разрешений.
///
/// Частая причина «уведомления приходят только по кнопке «Проверить сейчас»»: система не даёт
/// приложению работать в фоне (экономия батареи; на Xiaomi/Redmi/POCO ещё и «Автозапуск»).
/// По кнопке проверка идёт, пока приложение открыто, а по расписанию — нет.
class CtBgStatus extends StatefulWidget {
  final bool enabled;
  final int hours;

  const CtBgStatus({super.key, required this.enabled, required this.hours});

  @override
  State<CtBgStatus> createState() => _CtBgStatusState();
}

class _CtBgStatusState extends State<CtBgStatus> with WidgetsBindingObserver {
  static const _ch = MethodChannel('cloudtube/net');
  DateTime? _scheduled, _manual;
  bool _batteryFree = true;
  String _maker = '';

  bool get _xiaomi => const ['xiaomi', 'redmi', 'poco'].any(_maker.contains);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // вернулись из настроек системы — обновить
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    if (!Platform.isAndroid) return;
    final (sch, man) = await fileDb.lastBackgroundRuns();
    var free = true;
    var maker = '';
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('bgState');
      free = m?['batteryFree'] == true;
      maker = '${m?['maker'] ?? ''}';
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _scheduled = sch;
      _manual = man;
      _batteryFree = free;
      _maker = maker;
    });
  }

  String _when(DateTime? t) {
    if (t == null) return 'ещё не было';
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(t.hour)}:${two(t.minute)}';
    final d = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    if (d == 0) return 'сегодня $hm';
    if (d == 1) return 'вчера $hm';
    return '${two(t.day)}.${two(t.month)} $hm';
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid || !widget.enabled) return const SizedBox.shrink();
    final late = _scheduled == null
        ? (_manual != null && DateTime.now().difference(_manual!) > Duration(hours: widget.hours * 2 + 1))
        : DateTime.now().difference(_scheduled!) > Duration(hours: widget.hours * 2 + 1);
    final warn = !_batteryFree || late || (_xiaomi && _scheduled == null);
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Проверка по расписанию: ${_when(_scheduled)} · по кнопке: ${_when(_manual)}',
            style: TextStyle(color: cs.onSurfaceVariant)),
        if (warn) ...[
          const SizedBox(height: 6),
          Text(
              _batteryFree
                  ? 'Если проверка по расписанию не идёт, система не даёт приложению работать в фоне. '
                      '${_xiaomi ? 'На Xiaomi включите «Автозапуск» и в «Контроле активности» — «Нет ограничений».' : 'Разрешите работу без ограничений батареи.'}'
                  : 'Система экономит батарею и не запускает проверку, пока приложение закрыто. '
                      'Разрешите CloudTube работать в фоне${_xiaomi ? ', а на Xiaomi включите ещё и «Автозапуск»' : ''}.',
              style: TextStyle(color: cs.error)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, children: [
            if (!_batteryFree || _xiaomi)
              FilledButton.tonal(
                onPressed: () => _ch.invokeMethod('bgBattery', {'details': _batteryFree}),
                child: Text(_batteryFree ? 'Батарея: без ограничений' : 'Разрешить работу в фоне'),
              ),
            if (_xiaomi)
              FilledButton.tonal(
                onPressed: () => _ch.invokeMethod('bgAutostart'),
                child: const Text('Автозапуск'),
              ),
          ]),
        ],
      ]),
    );
  }
}
