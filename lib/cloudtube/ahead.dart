import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

final _log = Logger('CtAhead');

/// Запас видео на диске — провалы связи в дороге незаметны.
///
/// Плеер берёт видео не с YouTube, а с 127.0.0.1 (этот сервер). Приложение само качает поток
/// кусками по 256 КБ на диск на [aheadSeconds] вперёд от места, которое читает плеер, и отдаёт их
/// плееру. Нет сети — загрузчик повторяет попытки раз в 1–3 с без ограничения, а плеер тем временем
/// играет запас; ошибок сети плеер не видит вовсе. Просроченную ссылку (403) загрузчик обновляет
/// через [onExpired] — скачанные куски остаются (тот же формат — те же байты).
///
/// Сеть оценивается двумя числами: скорость во время загрузки и доля времени, когда сеть была
/// ([effectiveRate] — их произведение). По ней выбирается качество: при связи «5 минут есть,
/// 2–3 нет» средняя скорость ниже мгновенной, и качество берётся такое, чтобы запас успевал
/// пополняться.
abstract final class CtAhead {
  // 256 КБ: запуск не ждёт большой кусок на медленной сети (запрос к YouTube — до 16 кусков сразу)
  static const chunk = 256 << 10;

  /// Запас вперёд (секунд) и предел на один поток.
  static int aheadSeconds = 600;
  static int maxBytesPerStream = 400 << 20;

  /// Сзади оставляем (для перемотки назад), секунд.
  static const behindSeconds = 90;

  /// Для тестов: свой каталог вместо временного.
  static Directory? baseDirOverride;

  /// Для тестов: порт сервера (в приложении — общий локальный сервер CtHlsLocal).
  static Future<int> Function()? port;

  static final token = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  static final _streams = <String, CtAheadStream>{};
  static int? _port;
  static Directory? _base;
  static HttpClient? _client;

  /// Обновить ссылки ролика (видео [videoId]) — вернуть новый адрес формата [itag] или null.
  static Future<String?> Function(String videoId, String itag)? onExpired;

  // ---- состояние сети ----
  static bool _offline = false;
  static DateTime? _offlineSince;
  static DateTime _lastData = DateTime(2000);
  static final meter = CtNetMeter();

  /// Сети сейчас нет (загрузка не удаётся).
  static bool get offline => _offline;
  static DateTime? get offlineSince => _offlineSince;

  /// Данные приходили за последние [d].
  static bool dataWithin(Duration d) => DateTime.now().difference(_lastData) < d;

  /// Смена «сеть есть / нет» — для журнала и плашки.
  static void Function(bool offline)? onNetChange;

  static void _setOffline(bool v) {
    if (v == _offline) return;
    _offline = v;
    _offlineSince = v ? DateTime.now() : null;
    meter.setOffline(v);
    onNetChange?.call(v);
  }

  /// Подготовить сервер (до построения манифеста).
  static Future<void> ready() async {
    _port ??= await (port ?? () async => throw StateError('CtAhead.port не задан'))();
    if (_base == null) {
      final b = baseDirOverride ?? Directory('${(await getTemporaryDirectory()).path}/ct_ahead');
      // запас прошлых запусков не нужен
      try {
        if (await b.exists()) await b.delete(recursive: true);
      } catch (_) {}
      await b.create(recursive: true);
      _base = b;
    }
  }

  /// Адрес потока для плеера (после [ready]). [format] — сырой формат YouTube.
  static String localUrl(String videoId, Map format, Map<String, String> headers) {
    final itag = '${format['itag']}';
    final key = '$videoId/$itag';
    final s = _streams[key];
    final url = '${format['url']}';
    final br = (format['averageBitrate'] as num?)?.toInt() ?? (format['bitrate'] as num?)?.toInt() ?? 1000000;
    final total = int.tryParse('${format['contentLength'] ?? ''}');
    if (s == null) {
      _streams[key] = CtAheadStream._(videoId, itag, url, headers, br, total,
          Directory('${_base!.path}/$videoId/$itag'), '${format['mimeType'] ?? ''}'.split(';').first);
    } else {
      s.url = url;
      s.headers = headers;
    }
    return 'http://127.0.0.1:$_port/a/$token/$videoId/$itag';
  }

  static CtAheadStream? stream(String videoId, String itag) => _streams['$videoId/$itag'];

  /// Качать видео только формата [videoItag] (и звук): остальные видеоформаты ролика — стоп.
  static final _active = <String, String>{};

  static void setActiveVideo(String videoId, String videoItag) {
    _active[videoId] = videoItag;
    for (final s in _streams.values) {
      if (s.videoId != videoId || !s.mime.startsWith('video/')) continue;
      final was = s.wanted;
      s.wanted = s.itag == videoItag;
      if (!s.wanted && was) s.clear(); // запас прежнего качества не нужен — место на диске
    }
  }

  static int _gen = 0;

  /// Плеер закрыт: удалить запас через минуту, если за это время ролик не открыли снова
  /// (плеер пересоздаётся — мини-плеер, полный экран — и не должен терять запас).
  static void releaseLater() {
    final g = ++_gen;
    Timer(const Duration(minutes: 1), () {
      if (g == _gen) keepOnly(null);
    });
  }

  /// Оставить запас только ролика [videoId] (остальные удалить).
  static void keepOnly(String? videoId) {
    if (videoId != null) _gen++; // ролик открыт — отложенное удаление отменяется
    final gone = _streams.values.where((s) => s.videoId != videoId).toList();
    for (final s in gone) {
      s.dispose();
      _streams.remove(s.key);
    }
    final base = _base;
    if (base == null) return;
    unawaited(() async {
      try {
        await for (final d in base.list()) {
          if (d is Directory && d.uri.pathSegments.where((x) => x.isNotEmpty).last != videoId) {
            await d.delete(recursive: true);
          }
        }
      } catch (_) {}
    }());
  }

  /// Секунд запаса впереди у потока (подряд от места чтения).
  static double aheadOf(String videoId, String itag) => stream(videoId, itag)?.aheadSeconds ?? 0;

  /// Скорость с учётом провалов, бит/с (0 — мало данных).
  static int get effectiveRate => meter.effective;

  static HttpClient get client => _client ??= HttpClient()
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 20);

  /// Запрос плеера: /a/<token>/<videoId>/<itag>.
  static Future<void> serve(HttpRequest req, List<String> seg) async {
    final res = req.response;
    res.persistentConnection = false;
    try {
      if (seg.length != 4 || seg[1] != token) {
        res.statusCode = HttpStatus.forbidden;
        return;
      }
      final s = _streams['${seg[2]}/${seg[3]}'];
      if (s == null) {
        // не 404: для плеера это была бы окончательная ошибка, а 503 он просто повторит
        res.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(req.headers.value(HttpHeaders.rangeHeader) ?? '');
      final from = m == null ? 0 : int.parse(m.group(1)!);
      s.readAt(from);
      final total = await s.totalLength();
      if (total == null) {
        // длину не узнать — сети нет с самого начала; плеер повторит
        res.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      var to = m == null || m.group(2)!.isEmpty ? total - 1 : int.parse(m.group(2)!);
      if (to >= total) to = total - 1;
      if (from > to) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        return;
      }
      res.statusCode = m == null ? HttpStatus.ok : HttpStatus.partialContent;
      res.headers.set(HttpHeaders.contentTypeHeader, s.mime.isEmpty ? 'application/octet-stream' : s.mime);
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (m != null) res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$total');
      res.contentLength = to - from + 1;
      var pos = from;
      while (pos <= to) {
        final ci = pos ~/ chunk;
        s.readAt(pos);
        // куска ещё нет: ждём загрузчик. Дольше 12 с не держим — плеер переподключится сам
        // (у него таймаут чтения 15 с) и спросит с того места, где остановился
        final data = await s.chunkData(ci, wait: const Duration(seconds: 12));
        if (data == null) return; // соединение закроется недочитанным — плеер повторит
        final off = pos - ci * chunk;
        final end = min(data.length, to + 1 - ci * chunk);
        if (end <= off) return;
        res.add(Uint8List.sublistView(data, off, end));
        await res.flush();
        pos = ci * chunk + end;
      }
    } catch (e) {
      // плеер закрыл соединение (перемотка, смена качества) — обычное дело
      _log.fine('отдача ${seg.join('/')}: $e');
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  /// Для тестов: всё забыть.
  static Future<void> resetForTests() async {
    _active.clear();
    for (final s in _streams.values) {
      s.dispose();
    }
    _streams.clear();
    _offline = false;
    _offlineSince = null;
    meter.reset();
    _client?.close(force: true);
    _client = null;
  }
}

/// Один поток (формат ролика): куски на диске и загрузчик.
class CtAheadStream {
  final String videoId, itag, mime;
  String url;
  Map<String, String> headers;

  /// Битрейт (бит/с) — для перевода байтов в секунды.
  final int bitrate;
  int? _total;
  final Directory dir;

  final _have = <int>{};
  final _mem = <int, Uint8List>{}; // если диск не пишется
  bool _diskBroken = false;
  final _waiters = <int, List<Completer<void>>>{};
  int _readChunk = 0;
  bool wanted = true;
  bool _running = false, _disposed = false;
  Completer<void>? _kick;
  Completer<void>? _totalKnown;

  CtAheadStream._(this.videoId, this.itag, this.url, this.headers, this.bitrate, this._total, this.dir, this.mime);

  String get key => '$videoId/$itag';
  int? get total => _total;

  int get _window {
    final bytes = min(CtAhead.maxBytesPerStream, CtAhead.aheadSeconds * bitrate ~/ 8);
    final n = (bytes / CtAhead.chunk).ceil();
    return _diskBroken ? min(n, 96) : max(n, 8);
  }

  int get _behind => max(4, (CtAhead.behindSeconds * bitrate ~/ 8 / CtAhead.chunk).ceil());

  /// Сколько кусков подряд есть от места чтения.
  int get aheadChunks {
    var n = 0;
    while (_has(_readChunk + n)) {
      n++;
    }
    return n;
  }

  /// Запас впереди, секунд.
  double get aheadSeconds {
    if (bitrate <= 0) return 0;
    var bytes = aheadChunks * CtAhead.chunk.toDouble();
    final t = _total;
    if (t != null) bytes = min(bytes, (t - _readChunk * CtAhead.chunk).toDouble());
    return bytes * 8 / bitrate;
  }

  bool get complete {
    final t = _total;
    if (t == null) return false;
    final last = (t - 1) ~/ CtAhead.chunk;
    for (var i = _readChunk; i <= last; i++) {
      if (!_has(i)) return false;
    }
    return true;
  }

  bool _has(int i) => _have.contains(i) || _mem.containsKey(i);

  File _file(int i) => File('${dir.path}/$i.bin');

  /// Плеер читает с байта [pos].
  void readAt(int pos) {
    final c = pos ~/ CtAhead.chunk;
    if (c != _readChunk) {
      _readChunk = c;
      _evict();
    }
    // видео другого качества (плеер дочитывает его при смене) — отдаём по запросу, без запаса
    final act = CtAhead._active[videoId];
    if (!mime.startsWith('video/') || act == null || act == itag) wanted = true;
    _ensureRunning();
    _wake();
  }

  Future<int?> totalLength() async {
    if (_total != null) return _total;
    _ensureRunning();
    final c = _totalKnown ??= Completer<void>();
    try {
      await c.future.timeout(const Duration(seconds: 20));
    } catch (_) {}
    return _total;
  }

  /// Данные куска [i]; нет за [wait] — null.
  Future<Uint8List?> chunkData(int i, {required Duration wait}) async {
    if (!_has(i)) {
      _ensureRunning();
      _wake();
      final c = Completer<void>();
      (_waiters[i] ??= []).add(c);
      try {
        await c.future.timeout(wait);
      } catch (_) {
        _waiters[i]?.remove(c);
        return null;
      }
    }
    final m = _mem[i];
    if (m != null) return m;
    try {
      return await _file(i).readAsBytes();
    } catch (_) {
      _have.remove(i);
      return null;
    }
  }

  void _wake() {
    final k = _kick;
    if (k != null && !k.isCompleted) k.complete();
  }

  void stop() => _wake();

  /// Стереть скачанное (качество сменилось).
  void clear() {
    for (final i in _have.toList()) {
      unawaited(_file(i).delete().then((_) {}, onError: (_) {}));
    }
    _have.clear();
    _mem.clear();
    _wake();
  }

  void dispose() {
    _disposed = true;
    _wake();
    for (final l in _waiters.values) {
      for (final c in l) {
        if (!c.isCompleted) c.completeError(StateError('закрыт'));
      }
    }
    _waiters.clear();
  }

  void _ensureRunning() {
    if (_running || _disposed) return;
    _running = true;
    unawaited(_run().whenComplete(() => _running = false));
  }

  /// Кусок, который ждёт плеер (для потока без запаса).
  int? _nextWaited() {
    final waited = _waiters.entries.where((e) => e.value.isNotEmpty && !_has(e.key)).map((e) => e.key).toList()
      ..sort();
    return waited.firstOrNull;
  }

  /// Следующий недостающий кусок в окне (сначала тот, который ждёт плеер).
  int? _nextMissing() {
    final waited = _waiters.entries.where((e) => e.value.isNotEmpty).map((e) => e.key).toList()..sort();
    for (final w in waited) {
      if (!_has(w)) return w;
    }
    final t = _total;
    final last = t == null ? null : (t - 1) ~/ CtAhead.chunk;
    for (var i = _readChunk; i < _readChunk + _window; i++) {
      if (last != null && i > last) return null;
      if (!_has(i)) return i;
    }
    return null;
  }

  Future<void> _run() async {
    var fails = 0;
    while (!_disposed) {
      final next = wanted ? _nextMissing() : _nextWaited();
      if (next == null) {
        _kick = Completer<void>();
        await _kick!.future.timeout(const Duration(seconds: 3), onTimeout: () {});
        if (!wanted && _waiters.values.every((l) => l.isEmpty)) {
          if (_disposed) return;
          continue;
        }
        continue;
      }
      // до 16 кусков (4 МБ) подряд одним запросом; ждёт плеер — поменьше, чтобы быстрее
      var count = 1;
      final last = _total == null ? null : (_total! - 1) ~/ CtAhead.chunk;
      final most = _waiters.values.any((l) => l.isNotEmpty) ? 4 : 16;
      while (count < most && !_has(next + count) && (last == null || next + count <= last)) {
        count++;
      }
      final start = next * CtAhead.chunk;
      var end = (next + count) * CtAhead.chunk - 1;
      if (_total != null && end >= _total!) end = _total! - 1;
      final r = await _fetch(start, end);
      if (_disposed) return;
      switch (r) {
        case _Fetch.ok:
          fails = 0;
          CtAhead._setOffline(false);
        case _Fetch.expired:
          final fresh = await CtAhead.onExpired?.call(videoId, itag);
          if (fresh != null && fresh != url) {
            url = fresh;
            _log.info('$key: ссылка обновлена');
          } else {
            await Future<void>.delayed(const Duration(seconds: 3));
          }
        case _Fetch.net:
          fails++;
          if (fails >= 2) CtAhead._setOffline(true);
          // повторяем без ограничения: 1, 2, 3, 3… с
          await Future<void>.delayed(Duration(seconds: min(fails, 3)));
      }
    }
  }

  Future<_Fetch> _fetch(int start, int end) async {
    final sw = Stopwatch()..start();
    var got = 0;
    try {
      final rq = await CtAhead.client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 12));
      headers.forEach(rq.headers.set);
      rq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      rq.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      final rs = await rq.close().timeout(const Duration(seconds: 15));
      if (rs.statusCode == 403 || rs.statusCode == 410 || rs.statusCode == 404 || rs.statusCode == 401) {
        await rs.drain<void>().catchError((_) {});
        return _Fetch.expired;
      }
      if (rs.statusCode == 416 && _total != null) {
        await rs.drain<void>().catchError((_) {});
        return _Fetch.ok;
      }
      if (rs.statusCode != 206 && !(rs.statusCode == 200 && start == 0)) {
        await rs.drain<void>().catchError((_) {});
        return _Fetch.net;
      }
      final cr = rs.headers.value(HttpHeaders.contentRangeHeader);
      final tm = cr == null ? null : RegExp(r'/(\d+)').firstMatch(cr);
      if (tm != null) _total = int.parse(tm.group(1)!);
      if (_total == null && rs.statusCode == 200 && rs.contentLength > 0) _total = rs.contentLength;
      final tk = _totalKnown;
      if (_total != null && tk != null && !tk.isCompleted) tk.complete();
      var ci = start ~/ CtAhead.chunk;
      final buf = BytesBuilder(copy: false);
      final want = end - start + 1;
      await for (final part in rs.timeout(const Duration(seconds: 15))) {
        // сервер мог не учесть Range и слать весь файл — берём только запрошенное
        final room = want - got;
        if (room <= 0) break;
        buf.add(part.length > room ? Uint8List.sublistView(Uint8List.fromList(part), 0, room) : part);
        if (part.length >= room) {
          got += room;
          CtAhead._lastData = DateTime.now();
          while (buf.length >= CtAhead.chunk) {
            final all = buf.takeBytes();
            await _save(ci++, Uint8List.sublistView(all, 0, CtAhead.chunk));
            if (all.length > CtAhead.chunk) buf.add(Uint8List.sublistView(all, CtAhead.chunk));
          }
          break;
        }
        got += part.length;
        CtAhead._lastData = DateTime.now();
        while (buf.length >= CtAhead.chunk) {
          final all = buf.takeBytes();
          await _save(ci++, Uint8List.sublistView(all, 0, CtAhead.chunk));
          if (all.length > CtAhead.chunk) buf.add(Uint8List.sublistView(all, CtAhead.chunk));
        }
      }
      // последний (короткий) кусок файла
      if (buf.isNotEmpty && _total != null && ci * CtAhead.chunk + buf.length >= _total!) {
        await _save(ci, buf.takeBytes());
      }
      if (got == 0) return _Fetch.net;
      CtAhead.meter.transfer(got, sw.elapsed);
      return _Fetch.ok;
    } catch (e) {
      if (got > 0) CtAhead.meter.transfer(got, sw.elapsed);
      _log.fine('$key $start-$end: $e');
      return _Fetch.net;
    }
  }

  Future<void> _save(int i, Uint8List data) async {
    if (!_diskBroken) {
      try {
        await dir.create(recursive: true);
        final part = File('${dir.path}/$i.part');
        await part.writeAsBytes(data, flush: false);
        await part.rename(_file(i).path);
        _have.add(i);
      } catch (e) {
        _log.warning('$key: диск не пишется ($e) — запас в памяти');
        _diskBroken = true;
      }
    }
    if (_diskBroken) {
      _mem[i] = Uint8List.fromList(data);
    }
    final w = _waiters.remove(i);
    if (w != null) {
      for (final c in w) {
        if (!c.isCompleted) c.complete();
      }
    }
    _evict();
  }

  /// Удалить куски далеко позади и за окном (перемотка назад/вперёд).
  void _evict() {
    final lo = _readChunk - _behind, hi = _readChunk + _window + 4;
    for (final i in _have.where((i) => i < lo || i > hi).toList()) {
      _have.remove(i);
      unawaited(_file(i).delete().then((_) {}, onError: (_) {}));
    }
    _mem.removeWhere((i, _) => i < lo || i > hi);
  }
}

enum _Fetch { ok, net, expired }

/// Скорость сети: мгновенная (во время загрузки) и доля времени со связью за последние 10 минут.
class CtNetMeter {
  static const window = Duration(minutes: 10);

  double _rate = 0; // бит/с, сглаженная
  int _bytes = 0;
  final _changes = <(DateTime, bool)>[]; // (когда, офлайн ли) — смены состояния
  DateTime _start = DateTime.now();
  DateTime Function() now = DateTime.now;

  void reset() {
    _rate = 0;
    _bytes = 0;
    _changes.clear();
    _start = now();
  }

  /// Скорость во время загрузки, бит/с.
  int get rate => _rate.round();

  void transfer(int bytes, Duration took) {
    if (bytes < 64 * 1024 || took.inMilliseconds < 50) return;
    final r = bytes * 8 / (took.inMicroseconds / 1e6);
    // вес по объёму: маленькие куски меньше сдвигают оценку
    final w = min(1.0, bytes / (4 << 20)) * 0.5;
    _rate = _rate == 0 ? r : _rate * (1 - w) + r * w;
    _bytes += bytes;
  }

  void setOffline(bool off) {
    _changes.add((now(), off));
    final cut = now().subtract(window * 2);
    _changes.removeWhere((c) => c.$1.isBefore(cut));
  }

  /// Доля времени со связью за последние 10 минут (1 — провалов не было).
  double get availability {
    final t = now();
    final from = t.subtract(window).isAfter(_start) ? t.subtract(window) : _start;
    final span = t.difference(from).inMilliseconds;
    if (span <= 0) return 1;
    // состояние на начало окна
    var off = false;
    for (final c in _changes) {
      if (c.$1.isAfter(from)) break;
      off = c.$2;
    }
    var offMs = 0;
    var cur = from;
    for (final c in _changes.where((c) => c.$1.isAfter(from))) {
      if (off) offMs += c.$1.difference(cur).inMilliseconds;
      cur = c.$1;
      off = c.$2;
    }
    if (off) offMs += t.difference(cur).inMilliseconds;
    return 1 - offMs / span;
  }

  /// Провал связи был за последние [d].
  bool hadOutageWithin(Duration d) {
    final from = now().subtract(d);
    return _changes.any((c) => c.$2 && c.$1.isAfter(from)) || (_changes.isNotEmpty && _changes.last.$2);
  }

  /// Скорость с учётом провалов, бит/с (0 — мало данных: меньше 2 МБ скачано).
  int get effective => _bytes < (2 << 20) ? 0 : (_rate * availability).round();
}
