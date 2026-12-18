import 'package:flutter/material.dart';

import 'net.dart';

/// Раскадровка YouTube (storyboard): листы-«сетки» маленьких кадров через равные промежутки.
/// По ней при перемотке на ТВ показывается кадр того места, куда перематываем (как в SmartTube).
class CtStoryboard {
  final String template; // адрес листа, $M — номер листа
  final int width, height, count, cols, rows;
  final int intervalMs;

  const CtStoryboard(this.template, this.width, this.height, this.count, this.cols, this.rows, this.intervalMs);

  /// Лист и место кадра на нём для позиции [pos].
  (String url, int col, int row) frameAt(Duration pos) {
    final i = intervalMs <= 0 ? 0 : (pos.inMilliseconds ~/ intervalMs).clamp(0, count - 1);
    final perSheet = cols * rows;
    final sheet = i ~/ perSheet, inSheet = i % perSheet;
    return (template.replaceAll(r'$M', '$sheet'), inSheet % cols, inSheet ~/ cols);
  }
}

/// Разбор spec из ответа плеера YouTube (playerStoryboardSpecRenderer.spec):
/// «шаблон|w#h#count#cols#rows#interval#name#sigh|…» — уровни от мелких к крупным; берём
/// самый крупный с листами «M$M». [lengthMs] — для уровней, где интервал 0 (равномерно по ролику).
CtStoryboard? ctParseStoryboardSpec(String spec, int lengthMs) {
  final parts = spec.split('|');
  if (parts.length < 2) return null;
  final base = parts.first;
  CtStoryboard? best;
  for (var level = 0; level < parts.length - 1; level++) {
    final f = parts[level + 1].split('#');
    if (f.length < 8) continue;
    final w = int.tryParse(f[0]) ?? 0, h = int.tryParse(f[1]) ?? 0, count = int.tryParse(f[2]) ?? 0;
    final cols = int.tryParse(f[3]) ?? 0, rows = int.tryParse(f[4]) ?? 0;
    var interval = int.tryParse(f[5]) ?? 0;
    final name = f[6], sigh = f[7];
    if (w <= 0 || h <= 0 || count <= 0 || cols <= 0 || rows <= 0 || !name.contains(r'$M')) continue;
    if (interval <= 0 && lengthMs > 0) interval = (lengthMs / count).ceil();
    final url = '${base.replaceAll(r'$L', '$level').replaceAll(r'$N', name)}&sigh=$sigh';
    final sb = CtStoryboard(url, w, h, count, cols, rows, interval);
    if (best == null || w > best.width) best = sb;
  }
  return best;
}

/// Раскадровка из ответа Invidious (/api/v1/videos …"storyboards": [...]) — самая крупная.
CtStoryboard? ctParseInvidiousStoryboards(Object? list) {
  if (list is! List) return null;
  CtStoryboard? best;
  for (final e in list.whereType<Map>()) {
    final t = e['templateUrl'];
    if (t is! String || !t.contains(r'$M')) continue;
    int i(String k) => (e[k] as num?)?.toInt() ?? 0;
    final sb = CtStoryboard(t, i('width'), i('height'), i('count'), i('storyboardWidth'), i('storyboardHeight'), i('interval'));
    if (sb.width <= 0 || sb.cols <= 0 || sb.rows <= 0 || sb.count <= 0) continue;
    if (best == null || sb.width > best.width) best = sb;
  }
  return best;
}

/// Раскадровки недавних роликов.
abstract final class CtStoryboards {
  static final _cache = CtLru<String, CtStoryboard>(30);

  static void remember(String videoId, CtStoryboard? sb) {
    if (sb != null) _cache[videoId] = sb;
  }

  static CtStoryboard? of(String videoId) => _cache[videoId];
}

/// Кадр раскадровки для позиции: вырезка из листа, увеличенная до [width].
class CtStoryboardThumb extends StatelessWidget {
  final CtStoryboard sb;
  final Duration position;
  final double width;

  const CtStoryboardThumb({super.key, required this.sb, required this.position, this.width = 320});

  @override
  Widget build(BuildContext context) {
    final (url, col, row) = sb.frameAt(position);
    final k = width / sb.width;
    final h = sb.height * k;
    return Container(
      width: width,
      height: h,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white, width: 2),
        color: Colors.black,
        boxShadow: const [BoxShadow(blurRadius: 12, color: Colors.black54)],
      ),
      clipBehavior: Clip.antiAlias,
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: 0,
        minHeight: 0,
        maxWidth: double.infinity,
        maxHeight: double.infinity,
        child: Transform.translate(
          offset: Offset(-col * sb.width * k, -row * sb.height * k),
          child: Image.network(
            url,
            width: sb.width * sb.cols * k,
            height: sb.height * sb.rows * k,
            fit: BoxFit.fill,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}
