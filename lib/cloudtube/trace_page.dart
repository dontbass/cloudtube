import 'package:cloudtube/main.dart' show isTv;
import 'package:share_plus/share_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:river_player/river_player.dart' show RiverSurface;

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
  String _version = '';

  @override
  void initState() {
    super.initState();
    const MethodChannel('cloudtube/net').invokeMethod<String>('device').then((d) {
      if (mounted && d != null) setState(() => _device = d);
    }, onError: (_) {});
    PackageInfo.fromPlatform().then((p) {
      if (mounted) setState(() => _version = '${p.version} (${p.buildNumber})');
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
        if (isTv)
          TextButton.icon(
            icon: const Icon(Icons.qr_code_2),
            label: const Text('QR для телефона'),
            onPressed: lines.isEmpty ? null : () => _showQr(context),
          )
        else
          IconButton(
            tooltip: 'Поделиться',
            icon: const Icon(Icons.share_outlined),
            onPressed: lines.isEmpty
                ? null
                : () => SharePlus.instance.share(ShareParams(text: '${_header()}\n${CtTrace.lastSession.join('\n')}')),
          ),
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
                (isTv
                    ? 'Откройте видео, которое не запускается, вернитесь сюда и нажмите «QR для телефона»: '
                        'отсканируйте коды камерой телефона и перешлите текст. Стрелки вверх/вниз — прокрутка.'
                    : 'Откройте видео, которое не запускается, вернитесь сюда и нажмите «Поделиться» вверху.') +
                    (_device.isEmpty ? '' : '\nУстройство: $_device'),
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

  String _header() => 'CloudTube ${_version.isEmpty ? '' : _version} · ${_device.isEmpty ? (isTv ? 'ТВ' : 'телефон') : _device}'
      '${isTv ? ' · вывод: ${RiverSurface.direct ? 'SurfaceView' : 'текстура'}' : ''}';

  void _showQr(BuildContext context) {
    final pages = ctTracePages(CtTrace.lastSession, _header());
    showDialog<void>(context: context, builder: (_) => _QrPages(pages: pages));
  }
}

/// Коды по одному на экран: ← → — соседние страницы (1 — самые свежие события).
class _QrPages extends StatefulWidget {
  final List<String> pages;
  const _QrPages({required this.pages});

  @override
  State<_QrPages> createState() => _QrPagesState();
}

class _QrPagesState extends State<_QrPages> {
  int _i = 0;

  void _go(int d) => setState(() => _i = (_i + d).clamp(0, widget.pages.length - 1));

  @override
  Widget build(BuildContext context) {
    final n = widget.pages.length;
    final size = (MediaQuery.sizeOf(context).shortestSide * 0.62).clamp(220.0, 560.0);
    return Focus(
      autofocus: true,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.arrowRight || e.logicalKey == LogicalKeyboardKey.arrowDown) {
          _go(1);
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft || e.logicalKey == LogicalKeyboardKey.arrowUp) {
          _go(-1);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Страница ${_i + 1} из $n', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(n > 1 ? 'Отсканируйте камерой телефона, затем ← → — следующая страница' : 'Отсканируйте камерой телефона',
                style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 14),
            GestureDetector(
              onTap: () => _go(_i + 1 < n ? 1 : -_i),
              child: QrImageView(
                data: widget.pages[_i],
                size: size,
                backgroundColor: Colors.white,
                errorCorrectionLevel: QrErrorCorrectLevel.L,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
