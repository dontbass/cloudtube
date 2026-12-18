import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'trace.dart';

/// Журнал воспроизведения: что происходило при открытии последних видео.
/// На ТВ — чтобы сфотографировать экран и прислать, когда видео не запускается.
class CtTracePage extends StatefulWidget {
  const CtTracePage({super.key});

  @override
  State<CtTracePage> createState() => _CtTracePageState();
}

class _CtTracePageState extends State<CtTracePage> {
  final _scroll = ScrollController();
  String _device = '';

  @override
  void initState() {
    super.initState();
    const MethodChannel('cloudtube/net').invokeMethod<String>('device').then((d) {
      if (mounted && d != null) setState(() => _device = d);
    }, onError: (_) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (!_scroll.hasClients) return KeyEventResult.ignored;
    final step = _scroll.position.viewportDimension * 0.8;
    double? to;
    if (e.logicalKey == LogicalKeyboardKey.arrowDown) to = _scroll.offset + step;
    if (e.logicalKey == LogicalKeyboardKey.arrowUp) to = _scroll.offset - step;
    if (to == null) return KeyEventResult.ignored;
    _scroll.animateTo(to.clamp(0.0, _scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final lines = CtTrace.lines;
    final mono = Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace', fontSize: 13, height: 1.25);
    return Scaffold(
      appBar: AppBar(title: const Text('Журнал воспроизведения'), actions: [
        IconButton(
          tooltip: 'Очистить',
          icon: const Icon(Icons.delete_sweep_outlined),
          onPressed: () => setState(CtTrace.clear),
        ),
      ]),
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                'Откройте видео, которое не запускается, вернитесь сюда и сфотографируйте экран. '
                'Стрелки вверх/вниз — прокрутка.${_device.isEmpty ? '' : '\nУстройство: $_device'}',
                style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 10),
            Expanded(
              child: lines.isEmpty
                  ? const Center(child: Text('Пока пусто — откройте любое видео'))
                  : ListView.builder(
                      controller: _scroll,
                      itemCount: lines.length,
                      itemBuilder: (_, i) => Text(lines[i], style: mono),
                    ),
            ),
          ]),
        ),
      ),
    );
  }
}
