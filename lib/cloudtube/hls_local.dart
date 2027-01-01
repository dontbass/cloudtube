import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

import '../videos/models/adaptive_format.dart';
import 'asr_vtt.dart';
import 'ahead.dart';
import 'live_hls.dart';
import 'audio_tracks.dart';
import 'direct.dart' show ctDirectStreamHeaders, kCtIosUserAgent;

final _log = Logger('CtHlsLocal');

/// ТВ: ExoPlayer по мастер-плейлисту HLS начинает с самого низкого качества (оценка скорости
/// на старте занижена), а на приставках часто так и остаётся на 360p.
/// Решение: отдаём плееру тот же мастер-плейлист, но без вариантов ниже нужной высоты.
/// Плейлист раздаётся с 127.0.0.1 — для плеера это обычный http, поэтому заголовки (User-Agent
/// клиента iOS, без него YouTube отвечает 403) уходят и на все дальнейшие запросы к googlevideo.
class CtHlsLocal {
  static HttpServer? _srv;
  static final _lists = <String, String>{};
  static var _n = 0;

  /// Порт локального сервера (общий для плейлистов, субтитров и запаса видео).
  static Future<int> port() => _port();

  static Future<int> _port() async {
    if (_srv != null) return _srv!.port;
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _srv = s;
    s.listen((req) {
      req.response.persistentConnection = false; // ffmpeg и keep-alive не дружат
      final name = req.uri.pathSegments.isNotEmpty ? req.uri.pathSegments.last : '';
      if (req.uri.pathSegments.length == 2 && req.uri.pathSegments.first == 'sub') {
        _serveSubtitle(req, name);
        return;
      }
      if (req.uri.pathSegments.isNotEmpty && req.uri.pathSegments.first == 'l') {
        CtLiveHls.serve(req, req.uri.pathSegments); // трансляция: свои плейлисты (live_hls.dart)
        return;
      }
      if (req.uri.pathSegments.isNotEmpty && req.uri.pathSegments.first == 'a') {
        CtAhead.serve(req, req.uri.pathSegments); // запас видео на диске (ahead.dart)
        return;
      }
      if (req.uri.pathSegments.length == 3 && req.uri.pathSegments.first == 'g') {
        _serveProxied(req, req.uri.pathSegments[1], req.uri.pathSegments[2]);
        return;
      }
      final body = _lists[name];
      if (body == null) {
        req.response.statusCode = 404;
      } else {
        req.response.headers.contentType = name.endsWith('.mpd')
            ? ContentType('application', 'dash+xml', charset: 'utf-8')
            : ContentType('application', 'vnd.apple.mpegurl');
        // с длиной: без неё плеер считал плейлист «неперематываемым потоком»
        final bytes = utf8.encode(body);
        req.response.contentLength = bytes.length;
        req.response.add(bytes);
      }
      req.response.close();
    });
    return s.port;
  }

  /// Мастер-плейлист с ОДНИМ вариантом видео — лучшим не выше [cap] (при равной высоте —
  /// 30 к/с, затем больший битрейт). ExoPlayer не может сам уйти на низкое качество.
  /// (адрес, высота) или null.
  static Future<(String, int)?> single(String masterUrl, Map<String, String> headers,
      {int cap = 2160, String? videoId}) async {
    try {
      final r = await http.get(Uri.parse(masterUrl), headers: headers).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200 || !_utf8(r).contains('#EXT-X-STREAM-INF')) return null;
      // несколько звуковых дорожек — только выбранная (по умолчанию оригинал, не автодубляж)
      final body = videoId == null ? _utf8(r) : CtAudio.filterHls(videoId, _utf8(r));
      final lines = body.split('\n');
      int h(String l) => int.tryParse(RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(l)?.group(1) ?? '') ?? 0;
      double fps(String l) => double.tryParse(RegExp(r'FRAME-RATE=([\d.]+)').firstMatch(l)?.group(1) ?? '') ?? 30;
      int bw(String l) => int.tryParse(RegExp(r'[^-]BANDWIDTH=(\d+)').firstMatch(l)?.group(1) ?? '') ?? 0;
      int? best;
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        if (!l.startsWith('#EXT-X-STREAM-INF') || h(l) > cap || h(l) <= 0) continue;
        if (best == null) {
          best = i;
          continue;
        }
        final b = lines[best];
        final better = h(l) > h(b) ||
            (h(l) == h(b) && (fps(l) <= 30) && fps(b) > 30) ||
            (h(l) == h(b) && (fps(l) > 30) == (fps(b) > 30) && bw(l) > bw(b));
        if (better) best = i;
      }
      if (best == null || best + 1 >= lines.length) return null;
      final out = <String>[];
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        if (l.startsWith('#EXT-X-STREAM-INF')) {
          if (i == best) out..add(_abs(masterUrl, l))..add(_absUri(masterUrl, lines[i + 1]));
          i++;
          continue;
        }
        out.add(_abs(masterUrl, l));
      }
      final id = '${++_n}.m3u8';
      _lists[id] = out.join('\n');
      if (_lists.length > 20) _lists.remove(_lists.keys.first);
      final port = await _port();
      return ('http://127.0.0.1:$port/$id', h(lines[best]));
    } catch (e) {
      _log.info('HLS single: $e');
      return null;
    }
  }

  // ---------- прокси googlevideo для плеера Windows ----------
  // mpv ходит в сеть через свой TLS (mbedTLS), и с ноября 2026 серверы видео googlevideo
  // обрывают ему соединение («tls: mbedtls_ssl_read returned -0x0», первый кусок не грузится),
  // хотя запросы самого приложения (TLS Dart) проходят. Поэтому плеер берёт плейлисты и куски
  // видео с 127.0.0.1, а приложение скачивает их с YouTube само — так играет и Stream Tube.

  /// Секрет в адресе: к порту на 127.0.0.1 может обратиться любая программа на компьютере.
  static final _token = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  static HttpClient? _upstream;

  /// Что отдаёт прокси: номер → (адрес YouTube, User-Agent, плейлист ли это).
  /// Адреса для плеера короткие и с расширением: ffmpeg проверяет расширение каждого куска HLS
  /// (у YouTube кусок часто без него — так прокси ставит .ts / .m4s), а длинные адреса не нужны.
  static final _proxy = <int, (String, String, bool)>{};
  static var _proxyN = 0;

  static Future<String> proxied(String upstream, String ua, {required bool playlist, bool fmp4 = false}) async {
    final port = await _port();
    final id = ++_proxyN;
    _proxy[id] = (upstream, ua, playlist);
    // по куску на каждые несколько секунд видео — держим с запасом, старое забываем
    if (_proxy.length > 20000) _proxy.remove(_proxy.keys.first);
    final String ext;
    if (playlist) {
      ext = 'm3u8';
    } else {
      final last = Uri.parse(upstream).pathSegments.lastOrNull ?? '';
      final dot = last.lastIndexOf('.');
      final e = dot > 0 ? last.substring(dot + 1) : '';
      ext = e.isNotEmpty && e.length <= 8 && RegExp(r'^[A-Za-z0-9]+$').hasMatch(e) ? e : (fmp4 ? 'm4s' : 'ts');
    }
    return 'http://127.0.0.1:$port/g/$_token/$id.$ext';
  }

  /// Мастер-плейлист HLS через прокси: выбранная звуковая дорожка, ОДИН вариант видео
  /// (лучший не выше [cap]; ffmpeg перед стартом открывает все плейлисты мастера — с 17
  /// вариантами запуск затягивался), все ссылки — на прокси. null — плейлист не получен.
  static Future<String?> proxiedMaster(String videoId, String masterUrl, Map<String, String> headers,
      {int cap = 1080}) async {
    try {
      final r = await http.get(Uri.parse(masterUrl), headers: headers).timeout(const Duration(seconds: 8));
      if (r.statusCode != 200 || !_utf8(r).contains('#EXT')) return null;
      final ua = headers['User-Agent'] ?? ctDirectStreamHeaders(masterUrl)['User-Agent'] ?? kCtIosUserAgent;
      final filtered = CtAudio.filterHls(videoId, _utf8(r));
      hlsHeights[videoId] = ({
        for (final m in RegExp(r'#EXT-X-STREAM-INF[^\n]*RESOLUTION=\d+x(\d+)').allMatches(filtered)) int.parse(m.group(1)!)
      }.toList()
        ..sort((a, b) => b.compareTo(a)));
      final master = ctHlsOneVariant(filtered, cap);
      final pick = RegExp(r'#EXT-X-STREAM-INF[^\n]*').firstMatch(master)?.group(0) ?? '';
      final ph = RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(pick)?.group(1);
      final pf = double.tryParse(RegExp(r'FRAME-RATE=([\d.]+)').firstMatch(pick)?.group(1) ?? '') ?? 0;
      if (ph != null) hlsPicked[videoId] = '${ph}p${pf > 30 ? pf.round() : ''}';
      final body = await rewritePlaylist(master, masterUrl, ua);
      final id = 'p${++_n}.m3u8';
      _lists[id] = body;
      if (_lists.length > 20) _lists.remove(_lists.keys.first);
      final port = await _port();
      return 'http://127.0.0.1:$port/$id';
    } catch (e) {
      _log.info('HLS через прокси: $e');
      return null;
    }
  }

  static final _uriAttr = RegExp(r'URI="([^"]+)"');

  /// Все ссылки плейлиста — на прокси (относительные — от [base]). Что за ссылка, решает тег:
  /// после #EXT-X-STREAM-INF и в #EXT-X-MEDIA — плейлисты, в #EXT-X-MAP и прочих — куски.
  static Future<String> rewritePlaylist(String text, String base, String ua) async {
    final b = Uri.parse(base);
    final fmp4 = text.contains('#EXT-X-MAP:');
    final out = <String>[];
    var nextIsPlaylist = false;
    for (final raw in text.split('\n')) {
      final l = raw.trimRight();
      if (l.isEmpty) {
        out.add(l);
      } else if (l.startsWith('#')) {
        // плейлисты I-кадров плееру не нужны
        if (l.startsWith('#EXT-X-I-FRAME-STREAM-INF')) continue;
        if (l.startsWith('#EXT-X-STREAM-INF')) nextIsPlaylist = true;
        final m = _uriAttr.firstMatch(l);
        if (m == null) {
          out.add(l);
        } else {
          final u = await proxied(b.resolve(m.group(1)!).toString(), ua,
              playlist: l.startsWith('#EXT-X-MEDIA'), fmp4: fmp4);
          out.add(l.replaceRange(m.start, m.end, 'URI="$u"'));
        }
      } else {
        out.add(await proxied(b.resolve(l).toString(), ua, playlist: nextIsPlaylist, fmp4: fmp4));
        nextIsPlaylist = false;
      }
    }
    return out.join('\n');
  }

  static Future<void> _serveProxied(HttpRequest req, String token, String file) async {
    final res = req.response;
    // без keep-alive: у ffmpeg ошибка с повторным использованием соединений
    // («Leaking nested connections»)
    res.persistentConnection = false;
    try {
      final e = _proxy[int.tryParse(file.split('.').first) ?? -1];
      if (token != _token || e == null) {
        res.statusCode = token != _token ? 403 : 404;
        return;
      }
      final (up, ua, playlist) = e;
      final client = _upstream ??= HttpClient()..autoUncompress = false;
      final rq = await client.getUrl(Uri.parse(up)).timeout(const Duration(seconds: 15));
      rq.headers.set(HttpHeaders.userAgentHeader, ua);
      // без сжатия: распаковку клиент не делает (куски отдаются плееру как есть), а плейлисты
      // YouTube присылал в gzip — плееру уходила мешанина («parse_playlist error Invalid data»)
      rq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null && !playlist) rq.headers.set(HttpHeaders.rangeHeader, range);
      final rs = await rq.close().timeout(const Duration(seconds: 15));
      if (playlist && rs.statusCode == 200) {
        // на случай, если сервер всё же сжал ответ
        final raw = await rs.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        final gz = (rs.headers.value(HttpHeaders.contentEncodingHeader) ?? '').contains('gzip') ||
            (raw.length > 2 && raw[0] == 0x1f && raw[1] == 0x8b);
        final text = utf8.decode(gz ? gzip.decode(raw) : raw, allowMalformed: true);
        if (!text.contains('#EXT')) _log.info('прокси: не плейлист (${raw.length} байт) от $up');
        final body = utf8.encode(await rewritePlaylist(text, up, ua));
        res.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        res.contentLength = body.length;
        res.add(body);
        return;
      }
      res.statusCode = rs.statusCode;
      if (rs.statusCode >= 400) _log.info('прокси: YouTube ответил ${rs.statusCode}');
      for (final h in const [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.contentEncodingHeader,
      ]) {
        final v = rs.headers.value(h);
        if (v != null) res.headers.set(h, v);
      }
      await res.addStream(rs);
    } catch (e) {
      // плеер оборвал загрузку (перемотка, закрытие) — это не ошибка, но в журнал пишем:
      // по нему видно, что не так, если видео не идёт
      _log.info('прокси $file: $e');
      try {
        res.statusCode = 502;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  // ---------- субтитры через локальный сервер ----------
  // Плеер (ExoPlayer на Android, mpv на Windows) берёт субтитры с 127.0.0.1: сервер сам
  // добавляет заголовки (пароль своего сервера) и очищает автоматические субтитры YouTube.

  static final _subs = <String, (String, Map<String, String>)>{};
  static final _subCache = <String, String>{};

  /// Локальный адрес субтитров для плеера.
  static Future<String> subtitleUrl(String upstream, Map<String, String> headers) async {
    final id = 's${++_n}.vtt';
    _subs[id] = (upstream, headers);
    if (_subs.length > 60) _subs.remove(_subs.keys.first);
    final port = await _port();
    return 'http://127.0.0.1:$port/sub/$id';
  }

  static Future<void> _serveSubtitle(HttpRequest req, String id) async {
    try {
      var body = _subCache[id];
      if (body == null) {
        final e = _subs[id];
        if (e == null) {
          req.response.statusCode = 404;
          return;
        }
        final r = await http.get(Uri.parse(e.$1), headers: e.$2).timeout(const Duration(seconds: 15));
        if (r.statusCode != 200) {
          req.response.statusCode = r.statusCode;
          return;
        }
        body = ctCleanAsrVtt(utf8.decode(r.bodyBytes, allowMalformed: true));
        _subCache[id] = body;
        if (_subCache.length > 10) _subCache.remove(_subCache.keys.first);
      }
      req.response.headers.contentType = ContentType('text', 'vtt', charset: 'utf-8');
      req.response.write(body);
    } catch (e) {
      _log.info('субтитры: $e');
      req.response.statusCode = 502;
    } finally {
      await req.response.close();
    }
  }

  /// HLS-мастер клиента VISIONOS (videoId → адрес). В нём, как и у iOS, есть все звуковые
  /// дорожки, включая автодубляж, но он не требует токена PO; ответ VISIONOS у ТВ и так есть,
  /// отдельный запрос к iOS ради дорожек не нужен (подсмотрено в Stream Tube).
  static final _visionHls = <String, String>{};

  static void rememberVisionHls(String videoId, String url) {
    _visionHls[videoId] = url;
    if (_visionHls.length > 30) _visionHls.remove(_visionHls.keys.first);
  }

  static String? visionHls(String videoId) => _visionHls[videoId];

  /// HLS-мастер клиента iOS: у него варианты с видео и звуком вместе — для скачивания на Windows.
  static final _iosHls = <String, String>{};

  static void rememberIosHls(String videoId, String url) {
    _iosHls[videoId] = url;
    if (_iosHls.length > 30) _iosHls.remove(_iosHls.keys.first);
  }

  static String? iosHls(String videoId) => _iosHls[videoId];

  /// Качества HLS ролика (высоты, по убыванию) и выбранное для плеера («1080p60») — для меню
  /// «Качество» на Windows.
  static final hlsHeights = <String, List<int>>{};
  static final hlsPicked = <String, String>{};

  /// Только узнать звуковые дорожки из HLS-мастера (для меню «Звук», когда свой DASH отдал одну).
  static Future<void> probeAudio(String videoId, String masterUrl, Map<String, String> headers) async {
    try {
      final r = await http.get(Uri.parse(masterUrl), headers: headers).timeout(const Duration(seconds: 6));
      if (r.statusCode == 200 && _utf8(r).contains('#EXT-X-STREAM-INF')) CtAudio.fromHls(videoId, _utf8(r));
    } catch (e) {
      _log.info('HLS дорожки: $e');
    }
  }

  /// Мастер-плейлист как есть, но только с выбранной звуковой дорожкой. null — дорожка одна
  /// (или плейлист не получен): играть исходный адрес.
  static Future<String?> audioFiltered(String videoId, String masterUrl, Map<String, String> headers) async {
    try {
      final r = await http.get(Uri.parse(masterUrl), headers: headers).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200 || !_utf8(r).contains('#EXT-X-STREAM-INF')) return null;
      if (CtAudio.fromHls(videoId, _utf8(r)).length < 2) return null;
      final body = CtAudio.filterHls(videoId, _utf8(r));
      final out = body.split('\n').map((l) => _abs(masterUrl, l)).join('\n');
      final id = 'a${++_n}.m3u8';
      _lists[id] = out;
      if (_lists.length > 20) _lists.remove(_lists.keys.first);
      final port = await _port();
      return 'http://127.0.0.1:$port/$id';
    } catch (e) {
      _log.info('HLS audio: $e');
      return null;
    }
  }

  /// Плейлист раздаётся с 127.0.0.1 — относительные адреса надо сделать абсолютными.
  static String _absUri(String base, String u) {
    final t = u.trim();
    if (t.isEmpty || t.startsWith('#') || t.startsWith('http')) return u;
    return Uri.parse(base).resolve(t).toString();
  }

  static String _abs(String base, String line) {
    if (!line.startsWith('#')) return _absUri(base, line);
    return line.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (m) {
      final u = m.group(1)!;
      return u.startsWith('http') ? m.group(0)! : 'URI="${Uri.parse(base).resolve(u)}"';
    });
  }
}

/// ТВ без сервера: свой DASH-манифест с ОДНИМ видеокачеством (как в SmartTube — по умолчанию
/// лучшее доступное, профиль качества лишь ограничивает сверху). ExoPlayer не может «съехать»
/// на 360p: другого видео в манифесте просто нет. Звук — лучшая дорожка mp4a.
class CtDashLocal {
  static final _raw = <String, (List, int)>{};

  /// Запомнить адаптивные форматы ролика (сырые, из ответа player) — вызывается адаптером.
  /// Сколько звуковых дорожек в своих DASH-форматах ролика (0 — форматов нет).
  static int audioTrackCount(String id) => CtAudio.formatTrackCount(_raw[id]?.$1 ?? const []);

  static void remember(String id, List? formats, int durationMs) {
    if (formats == null || formats.isEmpty) return;
    _raw[id] = (formats, durationMs);
    if (_raw.length > 30) _raw.remove(_raw.keys.first);
  }

  /// Свой сервер: форматы из ответа Invidious переводятся в тот же вид, что у YouTube, —
  /// и дальше всё как без сервера: одно качество, меню «Качество» со всеми форматами.
  /// [urlFor] — адрес потока (через прокси сервера или напрямую).
  static void rememberInvidious(
      String id, List<AdaptiveFormat> formats, int durationMs, String Function(AdaptiveFormat f) urlFor) {
    final out = <Map<String, Object?>>[];
    for (final f in formats) {
      final m = f.toJson();
      (int, int)? range(Object? s) {
        final p = '${s ?? ''}'.split('-');
        if (p.length != 2) return null;
        final a = int.tryParse(p[0]), b = int.tryParse(p[1]);
        return a == null || b == null ? null : (a, b);
      }

      final init = range(m['init']), index = range(m['index']);
      if (init == null || index == null) continue;
      final label = '${m['qualityLabel'] ?? ''}';
      final res = RegExp(r'(\d+)x(\d+)').firstMatch('${m['resolution'] ?? ''}');
      final h = int.tryParse(RegExp(r'(\d+)p').firstMatch(label)?.group(1) ?? '') ??
          int.tryParse(res?.group(2) ?? '') ??
          0;
      final fps = int.tryParse(RegExp(r'p(\d+)').firstMatch(label)?.group(1) ?? '') ?? 30;
      out.add({
        'itag': int.tryParse('${m['itag']}') ?? m['itag'],
        'height': h,
        'width': int.tryParse(res?.group(1) ?? '') ?? h * 16 ~/ 9,
        'fps': fps,
        'bitrate': int.tryParse('${m['bitrate'] ?? 0}') ?? 0,
        'mimeType': m['type'],
        'url': urlFor(f),
        'initRange': {'start': '${init.$1}', 'end': '${init.$2}'},
        'indexRange': {'start': '${index.$1}', 'end': '${index.$2}'},
        if (m['audioTrack'] is Map)
          'audioTrack': {
            ...(m['audioTrack'] as Map),
            'audioIsDefault': (m['audioTrack'] as Map)['audioIsDefault'] ?? (m['audioTrack'] as Map)['isDefault'],
          },
      });
    }
    remember(id, out, durationMs);
  }

  static int _h(Map f) => (f['height'] as num?)?.toInt() ?? 0;
  static int _fps(Map f) => (f['fps'] as num?)?.toInt() ?? 30;
  static int _br(Map f) => (f['bitrate'] as num?)?.toInt() ?? 0;

  static bool _ok(Map f) =>
      f['url'] is String && f['initRange'] is Map && f['indexRange'] is Map && f['mimeType'] is String;

  static bool _avc(Map f) => '${f['mimeType']}'.contains('avc1');
  static bool _vp9(Map f) => '${f['mimeType']}'.contains('vp9') || '${f['mimeType']}'.contains('vp09');

  /// Лучший видеоформат для каждой высоты: до 1080p — AVC (легче для приставок), выше — VP9
  /// (4K у YouTube только в VP9/AV1). При равной высоте 30 к/с важнее 60 к/с, затем битрейт.
  static Map<int, Map> _byHeight(String id) {
    final e = _raw[id];
    if (e == null) return const {};
    final out = <int, Map>{};
    int rank(Map f) {
      final h = _h(f);
      final codec = h <= 1080 ? (_avc(f) ? 0 : 1) : 0;
      return codec * 10 + (_fps(f) > 30 ? 1 : 0);
    }

    for (final f in e.$1.whereType<Map>().where(_ok)) {
      if (!'${f['mimeType']}'.startsWith('video/')) continue;
      final h = _h(f);
      if (h <= 0 || h > 2160) continue;
      if (!(_avc(f) || _vp9(f))) continue;
      if (h > 1080 && !_vp9(f)) continue;
      final cur = out[h];
      if (cur == null || rank(f) < rank(cur) || (rank(f) == rank(cur) && _br(f) > _br(cur))) out[h] = f;
    }
    return out;
  }

  static bool _av1(Map f) => '${f['mimeType']}'.contains('av01');

  /// Частота кадров выбранного формата (для автопереключения частоты экрана), 0 — неизвестна.
  static double fpsOf(String id, String? itag) {
    final e = _raw[id];
    if (e == null || itag == null) return 0;
    final f = e.$1.whereType<Map>().where((f) => '${f['itag']}' == itag).firstOrNull;
    return (f?['fps'] as num?)?.toDouble() ?? 0;
  }

  /// Все видеоформаты ролика для меню (как «Видеоформат» в SmartTube): выше качество — выше в списке.
  static List<Map> formats(String id) {
    final e = _raw[id];
    if (e == null) return const [];
    final out = e.$1
        .whereType<Map>()
        .where(_ok)
        .where((f) => '${f['mimeType']}'.startsWith('video/') && _h(f) > 0 && _h(f) <= 2160)
        .where((f) => _avc(f) || _vp9(f) || _av1(f))
        .toList()
      ..sort((a, b) {
        final c = _h(b).compareTo(_h(a));
        if (c != 0) return c;
        final fc = _fps(b).compareTo(_fps(a));
        if (fc != 0) return fc;
        return _br(b).compareTo(_br(a));
      });
    return out;
  }

  /// «(4K) 2160p, 25fps, 12.42Mbps, vp9»
  static String label(Map f) {
    final h = _h(f);
    final tag = h >= 2160 ? '(4K) ' : (h >= 1440 ? '(2K) ' : '');
    final codec = _avc(f) ? 'avc' : (_vp9(f) ? 'vp9' : 'av1');
    return '$tag${h}p, ${_fps(f)}fps, ${(_br(f) / 1e6).toStringAsFixed(2)}Mbps, $codec';
  }

  /// (адрес манифеста, высота кадра, адрес видеодорожки для заголовков) или null.
  /// [cap] — потолок качества (по умолчанию 4K: берётся лучшее, что есть у ролика).
  /// [itag] — конкретный формат, выбранный в меню (если есть у ролика).
  static Future<(String, int, String, String)?> build(String id, {int cap = 2160, String? itag}) async {
    final e = _raw[id];
    if (e == null) return null;
    final all = e.$1.whereType<Map>().where(_ok).toList();
    final byH = _byHeight(id);
    final hs = byH.keys.where((h) => h <= cap).toList()..sort((a, b) => b.compareTo(a));
    // несколько звуковых дорожек (оригинал, автодубляж…) — только выбранная, по умолчанию оригинал
    final audios = CtAudio.filterFormats(id, all.where((f) => '${f['mimeType']}'.startsWith('audio/mp4')).toList())
      ..sort((a, b) => _br(b).compareTo(_br(a)));
    if (audios.isEmpty) return null;
    Map? v = itag == null ? null : formats(id).where((f) => '${f['itag']}' == itag).firstOrNull;
    if (v == null) {
      if (hs.isEmpty) return null;
      v = byH[hs.first]!;
    }
    final a = audios.first;
    final url = await _publish(e.$2, [v], a);
    return (url, _h(v), v['url'] as String, '${v['itag']}');
  }

  /// Качество кадра — короткая сторона: у вертикального 1080p высота 1920, но это «1080p».
  static int _q(Map f) {
    final h = _h(f), w = (f['width'] as num?)?.toInt() ?? 0;
    return w > 0 && w < h ? w : h;
  }

  /// Качества AVC для режима «Авто»: качество (короткая сторона) → формат
  /// (при равном — до 30 к/с, затем битрейт).
  static Map<int, Map> _avcByHeight(String id, int cap) {
    final e = _raw[id];
    if (e == null) return const {};
    final out = <int, Map>{};
    for (final f in e.$1.whereType<Map>().where(_ok)) {
      if (!'${f['mimeType']}'.startsWith('video/') || !_avc(f)) continue;
      final h = _q(f);
      if (h <= 0 || h > cap || h > 1080) continue;
      final cur = out[h];
      final better = cur == null ||
          (_fps(f) <= 30 && _fps(cur) > 30) ||
          ((_fps(f) <= 30) == (_fps(cur) <= 30) && _br(f) > _br(cur));
      if (better) out[h] = f;
    }
    return out;
  }

  /// Высота → битрейт (бит/с) качеств, между которыми можно переключаться (для подсказки
  /// «вернуть качество» в ручном режиме).
  static Map<int, int> bitrates(String id, {int cap = 2160}) =>
      {for (final e in _byHeight(id).entries) if (e.key <= cap) e.key: _br(e.value)};

  /// Битрейт формата [itag] (бит/с), 0 — неизвестен.
  static int bitrateOf(String id, String? itag) {
    final f = _raw[id]?.$1.whereType<Map>().where((f) => '${f['itag']}' == itag).firstOrNull;
    return f == null ? 0 : _br(f);
  }

  /// «Авто»: манифест с несколькими качествами AVC (до [cap], не выше 1080p) — плеер сам
  /// переключает их по скорости сети без перезапуска. (адрес, высший кадр, адрес видеодорожки,
  /// число качеств) или null, если качеств меньше двух.
  static Future<(String, int, String, int)?> buildAuto(String id,
      {int cap = 1080, int minReps = 2, String Function(Map f)? urlFor}) async {
    final e = _raw[id];
    if (e == null) return null;
    final byH = _avcByHeight(id, cap);
    if (byH.isEmpty || byH.length < minReps) return null;
    final all = e.$1.whereType<Map>().where(_ok).toList();
    final audios = CtAudio.filterFormats(id, all.where((f) => '${f['mimeType']}'.startsWith('audio/mp4')).toList())
      ..sort((a, b) => _br(b).compareTo(_br(a)));
    if (audios.isEmpty) return null;
    final hs = byH.keys.toList()..sort();
    final vs = [for (final h in hs) byH[h]!];
    final url = await _publish(e.$2, vs, audios.first, urlFor: urlFor);
    return (url, hs.last, vs.last['url'] as String, vs.length);
  }

  /// Качества AVC (до [cap], не выше 1080p): высота → (itag, битрейт).
  static Map<int, (String, int)> avcLadder(String id, {int cap = 1080}) =>
      {for (final e in _avcByHeight(id, cap).entries) e.key: ('${e.value['itag']}', _br(e.value))};

  /// Звуковой формат, который попадает в манифест (itag).
  static String? audioItag(String id) {
    final e = _raw[id];
    if (e == null) return null;
    final audios = CtAudio.filterFormats(
        id, e.$1.whereType<Map>().where(_ok).where((f) => '${f['mimeType']}'.startsWith('audio/mp4')).toList())
      ..sort((a, b) => _br(b).compareTo(_br(a)));
    return audios.isEmpty ? null : '${audios.first['itag']}';
  }

  /// Текущий адрес формата [itag] (после обновления ссылок ролика).
  static String? urlOf(String id, String itag) {
    final f = _raw[id]?.$1.whereType<Map>().where((f) => '${f['itag']}' == itag).firstOrNull;
    final u = f?['url'];
    return u is String ? u : null;
  }

  /// Формат [itag] — AVC не выше 1080p (такие идут через запас на диске).
  static bool isAvcUpTo1080(String id, String itag) {
    final f = _raw[id]?.$1.whereType<Map>().where((f) => '${f['itag']}' == itag).firstOrNull;
    return f != null && _avc(f) && _q(f) > 0 && _q(f) <= 1080;
  }

  /// Записать манифест (видео [vs] — одно или несколько качеств, звук [a]) и вернуть его адрес.
  static Future<String> _publish(int durationMs, List<Map> vs, Map a, {String Function(Map f)? urlFor}) async {
    final v = vs.last;
    String esc(String s) => s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
    String codecs(Map f) => RegExp(r'codecs="([^"]+)"').firstMatch('${f['mimeType']}')?.group(1) ?? '';
    String mime(Map f) => '${f['mimeType']}'.split(';').first.trim();
    String rep(Map f, bool video) {
      final ir = f['initRange'] as Map, xr = f['indexRange'] as Map;
      final attrs = video
          ? 'width="${f['width'] ?? 0}" height="${_h(f)}" frameRate="${_fps(f)}"'
          : 'audioSamplingRate="${f['audioSampleRate'] ?? 44100}"';
      return '<Representation id="${f['itag']}" codecs="${codecs(f)}" bandwidth="${_br(f)}" $attrs>'
          '${video ? '' : '<AudioChannelConfiguration schemeIdUri="urn:mpeg:dash:23003:3:audio_channel_configuration:2011" value="${f['audioChannels'] ?? 2}"/>'}'
          '<BaseURL>${esc(urlFor != null ? urlFor(f) : '${f['url']}')}</BaseURL>'
          '<SegmentBase indexRange="${xr['start']}-${xr['end']}"><Initialization range="${ir['start']}-${ir['end']}"/></SegmentBase>'
          '</Representation>';
    }

    var durMs = durationMs;
    if (durMs <= 0) durMs = int.tryParse('${v['approxDurationMs'] ?? 0}') ?? 0;
    final mpd = '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" '
        'type="static" minBufferTime="PT1.5S" mediaPresentationDuration="PT${(durMs / 1000).toStringAsFixed(3)}S">'
        '<Period>'
        '<AdaptationSet mimeType="${mime(v)}" subsegmentAlignment="true" startWithSAP="1">${vs.map((f) => rep(f, true)).join()}</AdaptationSet>'
        '<AdaptationSet mimeType="${mime(a)}" lang="und" subsegmentAlignment="true" startWithSAP="1">${rep(a, false)}</AdaptationSet>'
        '</Period></MPD>';
    final name = 'd${++CtHlsLocal._n}.mpd';
    CtHlsLocal._lists[name] = mpd;
    if (CtHlsLocal._lists.length > 20) CtHlsLocal._lists.remove(CtHlsLocal._lists.keys.first);
    final port = await CtHlsLocal._port();
    return 'http://127.0.0.1:$port/$name';
  }
}

/// Мастер-плейлист с одним вариантом видео: лучший не выше [cap] (при равной высоте — 30 к/с,
/// затем больший битрейт); звуковые дорожки (#EXT-X-MEDIA) и прочие теги остаются.
/// Если вариантов нет — плейлист как есть.
String ctHlsOneVariant(String master, int cap) {
  final lines = master.split('\n');
  int h(String l) => int.tryParse(RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(l)?.group(1) ?? '') ?? 0;
  double fps(String l) => double.tryParse(RegExp(r'FRAME-RATE=([\d.]+)').firstMatch(l)?.group(1) ?? '') ?? 30;
  int bw(String l) => int.tryParse(RegExp(r'[^-]BANDWIDTH=(\d+)').firstMatch(l)?.group(1) ?? '') ?? 0;
  int? best;
  int? lowest;
  for (var i = 0; i < lines.length - 1; i++) {
    final l = lines[i];
    if (!l.startsWith('#EXT-X-STREAM-INF')) continue;
    if (lowest == null || h(l) < h(lines[lowest])) lowest = i;
    if (h(l) > cap) continue;
    if (best == null) {
      best = i;
      continue;
    }
    final b = lines[best];
    final better = h(l) > h(b) ||
        (h(l) == h(b) && fps(l) <= 30 && fps(b) > 30) ||
        (h(l) == h(b) && (fps(l) > 30) == (fps(b) > 30) && bw(l) > bw(b));
    if (better) best = i;
  }
  final pick = best ?? lowest;
  if (pick == null) return master;
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (l.startsWith('#EXT-X-STREAM-INF')) {
      if (i == pick) out..add(l)..add(lines[i + 1]);
      i++;
      continue;
    }
    out.add(l);
  }
  return out.join('\n');
}

/// Текст ответа в UTF-8. Пакет http без кодировки в заголовке читает текст как Latin-1 —
/// названия звуковых дорожек в плейлистах превращались в «Ð ÑƒÑ…» вместо «Русский».
String _utf8(http.Response r) => utf8.decode(r.bodyBytes, allowMalformed: true);
