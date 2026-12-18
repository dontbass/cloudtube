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

  /// Предупреждения и ошибки всего приложения (из общего журнала).
  static void note(String what) => _add('⚠ $what');

  static List<String> get lines => List.unmodifiable(_lines);

  static void clear() => _lines.clear();
}
