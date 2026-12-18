import 'dart:convert';

import 'package:logging/logging.dart';

final _log = Logger('CtTrace');

/// Ход открытия видео (клиенты YouTube, выбранный поток, сбои): в журнал приложения
/// и в короткую память последних событий — её видно на ТВ в «Настройки → Журнал воспроизведения».
class CtTrace {
  static const _max = 300;
  static final List<String> _lines = [];

  static String _ts() {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${t.millisecond.toString().padLeft(3, '0')}';
  }

  static void _add(String s) {
    _lines.add('${_ts()} $s');
    if (_lines.length > _max) _lines.removeRange(0, _lines.length - _max);
  }

  static void start(String what) {
    _add('━━ $what');
    _log.fine(what);
  }

  static void mark(String what) {
    _add(what);
    _log.fine(what);
  }

  /// Предупреждения и ошибки всего приложения (из общего журнала): только первая строка
  /// (у ошибок YoutubeExplode следом идёт длинная справка), не длиннее 220 знаков.
  static void note(String what) {
    final parts = what.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    // строка «Reason: …» — самая полезная в ошибках YouTube, её сохраняем
    final reason = parts.where((l) => l.startsWith('Reason:')).firstOrNull;
    var line = parts.isEmpty ? what : parts.first;
    if (reason != null && !line.contains(reason)) line = '$line | $reason';
    if (line.length > 220) line = '${line.substring(0, 220)}…';
    // одинаковые подряд (повторы клиента) — одной строкой
    if (_lines.isNotEmpty && _lines.last.endsWith('⚠ $line')) return;
    _add('⚠ $line');
  }

  /// События последнего открытого видео (с последней отметки «━━»), а если их мало — и предыдущего.
  static List<String> get lastSession {
    var i = _lines.lastIndexWhere((l) => l.contains('━━'));
    if (i < 0) return lines;
    if (_lines.length - i < 8) {
      final j = _lines.sublist(0, i).lastIndexWhere((l) => l.contains('━━'));
      if (j >= 0) i = j;
    }
    return List.unmodifiable(_lines.sublist(i));
  }

  static List<String> get lines => List.unmodifiable(_lines);

  static void clear() => _lines.clear();
}

/// Журнал по страницам для QR-кодов: самые свежие события — на первой странице.
/// В каждом коде не больше [maxBytes] байт UTF-8 (с запасом, чтобы телефон читал код с экрана ТВ).
List<String> ctTracePages(List<String> lines, String header, {int maxBytes = 900}) {
  int bytes(String s) => utf8.encode(s).length;
  final pages = <List<String>>[];
  var cur = <String>[];
  var size = 0;
  for (final raw in lines.reversed) {
    var l = raw;
    // слишком длинная строка (адрес потока и т. п.) — обрезаем
    while (bytes(l) > maxBytes ~/ 2) {
      l = '${l.substring(0, (l.length * 0.8).floor())}…';
    }
    final b = bytes(l) + 1;
    if (size + b > maxBytes - 120 && cur.isNotEmpty) {
      pages.add(cur);
      cur = <String>[];
      size = 0;
    }
    cur.insert(0, l);
    size += b;
  }
  if (cur.isNotEmpty) pages.add(cur);
  final n = pages.length;
  return [for (var i = 0; i < n; i++) '$header · стр. ${i + 1}/$n\n${pages[i].join('\n')}'];
}
