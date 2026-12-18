import 'package:flutter/foundation.dart';

/// Глава ролика: с какого места и как называется.
class CtChapter {
  final Duration start;
  final String title;
  const CtChapter(this.start, this.title);

  @override
  bool operator ==(Object other) => other is CtChapter && other.start == start && other.title == title;
  @override
  int get hashCode => Object.hash(start, title);
  @override
  String toString() => '${ctChapterTime(start)} $title';
}

/// Главы из описания — по тем же правилам, что у YouTube: строки с отметкой времени,
/// первая — 0:00, не меньше трёх глав, время растёт, каждая глава не короче 10 секунд.
/// Отметка может стоять в начале или в конце строки («0:00 Вступление», «Вступление - 0:00»).
List<CtChapter> ctParseChapters(String? description, {Duration? length}) {
  if (description == null || description.isEmpty) return const [];
  final text = description
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
  const ts = r'((?:\d{1,2}:)?\d{1,2}:\d{2})';
  final head = RegExp('^[\\s\\-–—•*▶►(\\[]*$ts[\\])]?\\s*[-–—:|.)]*\\s*(.*)\$');
  final tail = RegExp('^(.*?)[\\s\\-–—:|(\\[]+$ts[\\])]?\\s*\$');
  final out = <CtChapter>[];
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    String? t, title;
    final h = head.firstMatch(line);
    if (h != null) {
      t = h.group(1);
      title = h.group(2);
    } else {
      final m = tail.firstMatch(line);
      if (m != null) {
        t = m.group(2);
        title = m.group(1);
      }
    }
    if (t == null) continue;
    final d = _parse(t);
    if (d == null) continue;
    if (out.isEmpty && d != Duration.zero) continue; // главы начинаются с 0:00
    if (out.isNotEmpty && d <= out.last.start) {
      // время пошло назад — это уже не список глав (например, второй список ниже)
      if (out.length >= 3) break;
      out.clear();
      if (d != Duration.zero) continue;
    }
    title = (title ?? '').replaceAll(RegExp(r'^[\s\-–—:|.)]+|[\s\-–—:|(]+$'), '').trim();
    out.add(CtChapter(d, title.isEmpty ? ctChapterTime(d) : title));
  }
  if (out.length < 3) return const [];
  if (length != null && length > Duration.zero && out.last.start >= length) return const [];
  for (var i = 1; i < out.length; i++) {
    if (out[i].start - out[i - 1].start < const Duration(seconds: 10)) return const [];
  }
  return List.unmodifiable(out);
}

Duration? _parse(String t) {
  final p = t.split(':').map(int.tryParse).toList();
  if (p.any((e) => e == null)) return null;
  if (p.length == 2) {
    if (p[1]! >= 60) return null;
    return Duration(minutes: p[0]!, seconds: p[1]!);
  }
  if (p[1]! >= 60 || p[2]! >= 60) return null;
  return Duration(hours: p[0]!, minutes: p[1]!, seconds: p[2]!);
}

String ctChapterTime(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// Глава, в которой сейчас [pos], или null.
CtChapter? ctChapterAt(List<CtChapter> list, Duration pos) {
  CtChapter? cur;
  for (final c in list) {
    if (c.start <= pos) {
      cur = c;
    } else {
      break;
    }
  }
  return cur;
}

/// Следующая глава после [pos] (с запасом в секунду — чтобы не «прыгать» в текущую).
CtChapter? ctNextChapter(List<CtChapter> list, Duration pos) {
  for (final c in list) {
    if (c.start > pos + const Duration(seconds: 1)) return c;
  }
  return null;
}

/// Главы ролика, который сейчас в плеере (для полосы перемотки и кнопки «вверх» на ТВ).
final ctChapters = ValueNotifier<List<CtChapter>>(const []);
