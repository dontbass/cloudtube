/// Автоматические субтитры YouTube (ASR) в формате WebVTT устроены как «бегущая строка»:
/// каждая реплика повторяет предыдущую строку и добавляет новую со словами по времени
/// (`<00:00:01.500><c> слово</c>`), а между ними вставлены служебные реплики по 10 мс.
/// Плеер показывает это как есть — строки двоятся и прыгают.
///
/// Здесь — то же, что делают SmartTube и Stream Tube (MIT): из каждой реплики остаётся только
/// новая строка, служебные короткие реплики и теги времени выбрасываются. Обычные (ручные)
/// субтитры не трогаются.
library;

/// Похоже на автоматические субтитры YouTube: внутри реплик есть теги времени слов.
/// Только по ним: ручные субтитры тоже бывают с тегами `<c.цвет>`, их трогать нельзя
/// (иначе от многострочной реплики осталась бы одна строка).
bool ctIsAsrVtt(String raw) => _inlineTime.hasMatch(raw);

final _inlineTime = RegExp(r'<\d{1,2}:\d{2}(?::\d{2})?\.\d{3}>');
final _tags = RegExp(r'<[^>]*>');
final _timing = RegExp(r'^\s*((?:\d+:)?\d{1,2}:\d{2}\.\d{3})\s+-->\s+((?:\d+:)?\d{1,2}:\d{2}\.\d{3})');

/// Реплики короче этого — служебные «переходы» YouTube (обычно 10 мс).
const _minCueMs = 50;

int? _ms(String t) {
  final p = t.split(':');
  final sec = double.tryParse(p.last);
  if (sec == null) return null;
  var ms = (sec * 1000).round();
  if (p.length >= 2) ms += (int.tryParse(p[p.length - 2]) ?? 0) * 60000;
  if (p.length >= 3) ms += (int.tryParse(p[p.length - 3]) ?? 0) * 3600000;
  return ms;
}

String _fmt(int ms) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = ms ~/ 3600000, m = ms ~/ 60000 % 60, s = ms ~/ 1000 % 60, r = ms % 1000;
  return '${two(h)}:${two(m)}:${two(s)}.${r.toString().padLeft(3, '0')}';
}

String _plain(String s) => s
    .replaceAll(_tags, '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .trim();

/// Очистить автоматические субтитры; ручные и непонятные — вернуть как есть.
String ctCleanAsrVtt(String raw) {
  if (!raw.contains('-->') || !ctIsAsrVtt(raw)) return raw;
  final lines = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final out = StringBuffer('WEBVTT\n\n');
  String? last;
  var i = 0;
  while (i < lines.length) {
    final m = _timing.firstMatch(lines[i]);
    if (m == null) {
      i++;
      continue;
    }
    final start = _ms(m.group(1)!), end = _ms(m.group(2)!);
    final text = <String>[];
    i++;
    // реплика кончается пустой строкой; строка из одного пробела у YouTube — часть реплики
    while (i < lines.length && lines[i].isNotEmpty && !_timing.hasMatch(lines[i])) {
      final t = _plain(lines[i]);
      if (t.isNotEmpty) text.add(t);
      i++;
    }
    if (start == null || end == null || end - start < _minCueMs || text.isEmpty) continue;
    // новая строка реплики — последняя; первая повторяет предыдущую реплику
    final line = text.last;
    if (line == last) continue;
    last = line;
    out
      ..write('${_fmt(start)} --> ${_fmt(end)}\n')
      ..write('$line\n\n');
  }
  return out.toString();
}
