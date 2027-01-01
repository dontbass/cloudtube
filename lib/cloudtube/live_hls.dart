import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:logging/logging.dart';

import 'trace.dart';

final _log = Logger('CtLiveHls');

/// Прямая трансляция без манифеста: свой HLS из отдельных потоков.
///
/// Клиент ТВ (он работает, когда YouTube отказывает остальным из-за проверки «я не бот») присылает
/// для трансляции только отдельные потоки видео и звука. Трансляция в них идёт фрагментами:
/// фрагмент N — это адрес потока с `&sq=N`, а номер последнего готового фрагмента YouTube пишет
/// в заголовке ответа `X-Head-Seqnum` (так трансляции качает yt-dlp). Здесь строятся плейлисты HLS:
/// мастер (качества видео + звук) и по плейлисту на поток с последними фрагментами. Плейлисты
/// отдаёт локальный сервер, фрагменты плеер берёт прямо у YouTube.
abstract final class CtLiveHls {
  static final token = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  static final _lives = <String, _Live>{};

  /// Для тестов: время.
  static DateTime Function() now = DateTime.now;

  /// Для тестов: узнать номер последнего фрагмента (по умолчанию — запросом к YouTube).
  static Future<int?> Function(String url, Map<String, String> headers) head = _headFromYoutube;

  static HttpClient? _client;

  /// Отставание от прямого эфира, секунд (0 — как можно ближе к эфиру). В дороге — 2 минуты:
  /// из будущего буфер не набрать, а отставание даёт плееру запас на провал связи.
  /// Задаёт плеер перед запуском потока; действует, только если у трансляции есть перемотка (DVR).
  static int delay = 0;

  /// Мастер-плейлист трансляции [videoId] из потоков [formats] (сырые форматы ответа player)
  /// или null, если потоков трансляции нет. [port] — порт локального сервера.
  static Future<String?> master(
      String videoId, List formats, Map<String, String> Function(String url) headersFor, int port,
      {int cap = 1080}) async {
    final fs = formats.whereType<Map>().where((f) => f['url'] is String).toList();
    Map? audio;
    final videos = <Map>[];
    for (final f in fs) {
      final mime = '${f['mimeType'] ?? ''}';
      if (mime.startsWith('audio/mp4')) {
        if (audio == null || _br(f) > _br(audio)) audio = f;
      } else if (mime.startsWith('video/mp4') && mime.contains('avc1')) {
        final h = _q(f);
        if (h > 0 && h <= cap) videos.add(f);
      }
    }
    if (audio == null || videos.isEmpty) {
      CtTrace.mark('трансляция: нет потоков AVC со звуком (потоков ${fs.length})');
      return null;
    }
    // по одному потоку на качество (при равном — больший битрейт)
    final byQ = <int, Map>{};
    for (final v in videos) {
      final q = _q(v);
      if (byQ[q] == null || _br(v) > _br(byQ[q]!)) byQ[q] = v;
    }
    final td = ((audio['targetDurationSec'] as num?) ?? (videos.first['targetDurationSec'] as num?) ?? 5).toDouble();
    final dvr = ((audio['maxDvrDurationSec'] as num?) ?? (videos.first['maxDvrDurationSec'] as num?) ?? 0).toInt();
    final live = _Live(videoId, td, headersFor, dvr);
    for (final f in [audio, ...byQ.values]) {
      live.streams['${f['itag']}'] = '${f['url']}';
    }
    // номер последнего фрагмента — по звуку (он маленький)
    final h = await head('${audio['url']}', headersFor('${audio['url']}'));
    if (h == null) {
      CtTrace.mark('трансляция: YouTube не сообщил номер последнего фрагмента');
      return null;
    }
    live.sync(h);
    _lives[videoId] = live;
    if (_lives.length > 4) _lives.remove(_lives.keys.first);
    CtTrace.mark('трансляция: свой HLS — качеств ${byQ.length}, фрагмент ${td.toStringAsFixed(0)} с, последний №$h'
        '${dvr > 0 ? ', перемотка ${dvr ~/ 60} мин' : ', без перемотки'}');

    final base = 'http://127.0.0.1:$port/l/$token/$videoId';
    final b = StringBuffer('#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-INDEPENDENT-SEGMENTS\n');
    final ac = _codecs(audio) ?? 'mp4a.40.2';
    b.writeln('#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="audio",DEFAULT=YES,AUTOSELECT=YES,'
        'URI="$base/${audio['itag']}.m3u8"');
    final qs = byQ.keys.toList()..sort();
    for (final q in qs) {
      final v = byQ[q]!;
      final vc = _codecs(v) ?? 'avc1.4d401f';
      b.writeln('#EXT-X-STREAM-INF:BANDWIDTH=${_br(v) + _br(audio)},RESOLUTION=${v['width'] ?? 0}x${v['height'] ?? q},'
          'CODECS="$vc,$ac",AUDIO="a"${v['fps'] != null ? ',FRAME-RATE=${v['fps']}' : ''}');
      b.writeln('$base/${v['itag']}.m3u8');
    }
    masters[videoId] = b.toString();
    if (masters.length > 4) masters.remove(masters.keys.first);
    return '$base/master.m3u8';
  }

  /// Тексты мастер-плейлистов.
  static final masters = <String, String>{};

  /// Заголовки для фрагментов трансляции [videoId] (плееру: фрагменты он берёт у YouTube).
  static Map<String, String> headersOf(String videoId) {
    final l = _lives[videoId];
    if (l == null || l.streams.isEmpty) return const {};
    return l.headersFor(l.streams.values.first);
  }

  /// Запрос плеера: /l/<token>/<videoId>/<itag>.m3u8 или master.m3u8.
  static Future<void> serve(HttpRequest req, List<String> seg) async {
    final res = req.response;
    try {
      if (seg.length != 4 || seg[1] != token) {
        res.statusCode = HttpStatus.forbidden;
        return;
      }
      final live = _lives[seg[2]];
      final name = seg[3];
      String? body;
      if (name == 'master.m3u8') {
        body = masters[seg[2]];
      } else if (live != null && name.endsWith('.m3u8')) {
        await live.maybeResync();
        body = live.playlist(name.substring(0, name.length - 5));
      }
      if (body == null) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      res.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
      res.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final bytes = body.codeUnits;
      res.contentLength = bytes.length;
      res.add(bytes);
    } catch (e) {
      _log.info('live ${seg.join('/')}: $e');
      try {
        res.statusCode = HttpStatus.serviceUnavailable;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  static int _br(Map f) => (f['bitrate'] as num?)?.toInt() ?? 0;

  static int _q(Map f) {
    final h = (f['height'] as num?)?.toInt() ?? 0, w = (f['width'] as num?)?.toInt() ?? 0;
    return w > 0 && w < h ? w : h;
  }

  static String? _codecs(Map f) => RegExp(r'codecs="([^"]+)"').firstMatch('${f['mimeType']}')?.group(1);

  /// Номер последнего фрагмента: заголовок X-Head-Seqnum ответа на любой фрагмент.
  static Future<int?> _headFromYoutube(String url, Map<String, String> headers) async {
    final c = _client ??= HttpClient()..connectionTimeout = const Duration(seconds: 8);
    for (final u in [url, '$url&sq=0']) {
      try {
        final rq = await c.getUrl(Uri.parse(u)).timeout(const Duration(seconds: 8));
        headers.forEach(rq.headers.set);
        rq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
        final rs = await rq.close().timeout(const Duration(seconds: 8));
        final h = int.tryParse(rs.headers.value('x-head-seqnum') ?? '');
        await rs.drain<void>().catchError((_) {});
        if (h != null) return h;
        CtTrace.mark('трансляция: ответ ${rs.statusCode} без номера фрагмента (${u == url ? 'без sq' : 'sq=0'})');
      } catch (e) {
        CtTrace.mark('трансляция: запрос номера фрагмента — ${'$e'.split('\n').first}');
      }
    }
    return null;
  }
}

class _Live {
  final String videoId;
  final double td;
  final Map<String, String> Function(String url) headersFor;
  final int dvr;
  final streams = <String, String>{};
  int _head = 0;
  DateTime _at = DateTime(2000);
  bool _syncing = false;

  _Live(this.videoId, this.td, this.headersFor, this.dvr);

  /// Отставание, которое можно дать: нужно, чтобы YouTube хранил фрагменты (перемотка) с запасом.
  int get delay => CtLiveHls.delay > 0 && dvr >= CtLiveHls.delay + 60 ? CtLiveHls.delay : 0;

  void sync(int head) {
    _head = head;
    _at = CtLiveHls.now();
  }

  /// Последний готовый фрагмент сейчас (по времени с последней сверки, с запасом в один).
  int get current {
    final passed = CtLiveHls.now().difference(_at).inMilliseconds / 1000 / td;
    return _head + max(0, passed.floor() - 1);
  }

  /// Раз в минуту сверить номер с YouTube (время фрагментов немного плавает).
  Future<void> maybeResync() async {
    if (_syncing || CtLiveHls.now().difference(_at) < const Duration(seconds: 60)) return;
    final url = streams.values.first;
    _syncing = true;
    try {
      final h = await CtLiveHls.head(url, headersFor(url)).timeout(const Duration(seconds: 5));
      if (h != null) sync(h);
    } catch (_) {
    } finally {
      _syncing = false;
    }
  }

  /// Плейлист потока [itag] без конца (трансляция идёт): последние 6 фрагментов, а с отставанием —
  /// ещё и фрагменты на отставание плюс 2 минуты (после провала связи плеер продолжит с того же места).
  String? playlist(String itag) {
    final url = streams[itag];
    if (url == null) return null;
    final last = current;
    final d = delay;
    final count = d > 0 ? ((d + 120) / td).ceil() : 6;
    final first = max(0, last - count + 1);
    final b = StringBuffer('#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-TARGETDURATION:${td.ceil()}\n'
        '#EXT-X-MEDIA-SEQUENCE:$first\n');
    if (d > 0) b.writeln('#EXT-X-START:TIME-OFFSET=-$d,PRECISE=YES');
    for (var n = first; n <= last; n++) {
      b.writeln('#EXTINF:${td.toStringAsFixed(3)},');
      b.writeln('$url&sq=$n');
    }
    return b.toString();
  }
}
