import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';

import 'direct.dart' show ctDirectStreamHeaders;
import 'nodpi.dart';
import 'updater.dart' show CtUpdater;
import 'yt_fast.dart';

/// Результат проверки одной стратегии.
class CtDpiResult {
  final CtDpiStrategy strategy;
  bool pageOk = false;
  bool imageOk = false;
  int? bytes;
  Duration? took;
  String? error;
  CtDpiResult(this.strategy);

  /// Мбит/с по загрузке куска видео (null — видео не проверялось или не пошло).
  double? get mbps =>
      bytes == null || took == null || took!.inMilliseconds == 0 ? null : bytes! * 8 / took!.inMilliseconds / 1000;

  bool get ok => pageOk && (bytes == null || bytes! > 0);

  String get summary {
    if (!pageOk) return 'не работает: ${error ?? 'нет ответа'}';
    final parts = <String>[
      pageOk ? 'youtube.com открылся' : 'youtube.com не открылся',
      imageOk ? 'картинки грузятся' : 'картинки не грузятся',
      if (bytes != null && bytes! > 0)
        'видео ${mbps!.toStringAsFixed(1)} Мбит/с'
      else if (bytes != null)
        'видео не идёт${error != null ? ': $error' : ''}',
    ];
    return parts.join(', ');
  }
}

/// Проверка соединения с YouTube: DNS, затем каждая стратегия обхода по очереди — открывается ли
/// youtube.com, грузятся ли картинки и с какой скоростью идёт видео. Лучшая стратегия
/// запоминается для текущей сети (Wi-Fi/провод или мобильная).
class CtDpiCheck {
  CtDpiCheck(this.onLine, {this.onStatus = _noStatus});

  final void Function(String line) onLine;

  /// Что проверяется сейчас (строка под кнопкой, чтобы было видно, что проверка идёт).
  final void Function(String status) onStatus;
  static void _noStatus(String _) {}
  static final _log = Logger('CtDpiCheck');
  final _lines = <String>[];
  final results = <CtDpiResult>[];
  CtDpiStrategy? best;
  String verdict = '';

  static const _testVideo = 'dQw4w9WgXcQ';
  static const _maxBytes = 6 * 1024 * 1024;
  static const _videoTime = Duration(seconds: 15);

  String get report => _lines.join('\n');

  void _say(String l) {
    _lines.add(l);
    _log.info(l);
    onLine(l);
  }

  Future<void> run() async {
    final net = await CtNoDpi.netType();
    await CtNoDpi.refreshNet(force: true);
    final ver = await CtUpdater.installedVersion().catchError((_) => '?');
    final dev = await CtNoDpi.deviceName();
    _say('CloudTube $ver, $dev.');
    _say('Сеть: ${_netName(net)}. Сейчас: «${ctDpiStrategy(CtNoDpi.mode).title}».');

    // 1. DNS: провайдер и зашифрованный
    onStatus('Проверяю DNS…');
    for (final h in ['www.youtube.com', 'redirector.googlevideo.com', 'i.ytimg.com']) {
      String sys, doh;
      try {
        final a = await InternetAddress.lookup(h).timeout(const Duration(seconds: 5));
        sys = a.map((e) => e.address).take(2).join(', ');
      } catch (e) {
        sys = 'не найден';
      }
      try {
        final a = await CtDoh.resolve(h);
        doh = a.map((e) => e.address).take(2).join(', ');
      } catch (e) {
        doh = 'не найден';
      }
      _say('DNS $h: провайдер — $sys; зашифрованный — $doh');
    }

    // 2. каждая стратегия: открывается ли youtube.com и картинки (жёсткий предел на каждую)
    final list = ctDpiStrategies.where((s) => s.available).toList();
    for (final (n, st) in list.indexed) {
      onStatus('Проверяю ${n + 1} из ${list.length}: «${st.title}»');
      final r = CtDpiResult(st);
      results.add(r);
      await _withProxy(st, r, (port) => _probePage(r, port));
      _say('• ${st.title}: ${r.summary}');
    }

    // 3. скорость видео — только у тех, что открыли youtube.com; ссылку берём через рабочую стратегию
    final working = results.where((r) => r.ok).toList();
    String? videoUrl;
    if (working.isNotEmpty) {
      onStatus('Получаю тестовое видео…');
      videoUrl = await _videoUrl(working.first.strategy.id);
      _say(videoUrl == null
          ? 'Ссылку на тестовое видео получить не удалось — сравниваю только по youtube.com и картинкам.'
          : 'Сравниваю скорость видео (до ${_videoTime.inSeconds} с на стратегию).');
      if (videoUrl != null) {
        for (final (n, r) in working.indexed) {
          onStatus('Скорость ${n + 1} из ${working.length}: «${r.strategy.title}»');
          await _withProxy(r.strategy, r, (port) => _probeVideo(r, port, videoUrl!));
          _say('• ${r.strategy.title}: ${r.summary}');
        }
      }
    }
    onStatus('');

    // 4. вывод
    final off = results.firstWhere((r) => r.strategy.id == 0);
    final good = results.where((r) => r.ok && (videoUrl == null || (r.bytes ?? 0) > 0)).toList();
    // открывали сайт (видео могло не пойти): r.ok после проверки видео — уже «сайт и видео»
    final pageOnly = results.where((r) => r.pageOk && r.strategy.id != 0).toList();
    if (videoUrl != null) {
      _say('Видеосерверы: ${CtVideoNodes.liveCount} адресов отвечали, ${CtVideoNodes.deadCount} не отвечали.');
    }
    if (good.isEmpty && pageOnly.isNotEmpty && videoUrl != null) {
      // сайт открывается, видео — нет: оставим стратегию для сайта, плеер сам перебирает видеосерверы
      best = pageOnly.first.strategy;
      verdict = 'youtube.com открывается («${best!.title}»), но видео не пошло: видеосерверы не отвечают — '
          'похоже, их адреса заблокированы. Эта стратегия включена: при просмотре приложение само ищет '
          'живой видеосервер, иногда это помогает. Если видео не пойдёт — здесь нужен VPN.';
      await CtNoDpi.setMode(best!.id);
    } else if (good.isEmpty) {
      best = null;
      verdict = 'Ни одна стратегия не помогла. Похоже, YouTube в этой сети заблокирован по адресам '
          'или работают белые списки (часто на мобильном интернете) — здесь нужен VPN или сервер-посредник. '
          'Стратегия не менялась.';
    } else {
      good.sort((a, b) => (b.mbps ?? 0).compareTo(a.mbps ?? 0));
      final top = good.first;
      final offOk = off.ok && (videoUrl == null || (off.mbps ?? 0) >= 2 && (off.mbps ?? 0) >= (top.mbps ?? 0) * 0.7);
      best = offOk ? off.strategy : top.strategy;
      verdict = offOk
          ? 'Замедления в этой сети не видно — обход не нужен, он будет выключен.'
          : 'Лучшая стратегия: «${top.strategy.title}»'
              '${top.mbps != null ? ' (${top.mbps!.toStringAsFixed(1)} Мбит/с, без обхода — ${(off.bytes ?? 0) > 0 ? off.mbps!.toStringAsFixed(1) : 'не работает'})' : ''}. '
              'Она включена для ${CtNoDpi.cellular ? 'мобильной сети' : 'Wi-Fi и проводной сети'}.';
      await CtNoDpi.setMode(best!.id);
    }
    _say(verdict);
  }

  /// Временный прокси со стратегией (для «выключен» — без прокси), с пределом времени на всё.
  Future<void> _withProxy(CtDpiStrategy st, CtDpiResult r, Future<void> Function(int? port) body) async {
    final proxy = st.id == 0 ? null : CtDpiProxy(fixed: st.id, allTargets: true);
    try {
      await proxy?.start();
      await body(proxy?.port).timeout(const Duration(seconds: 25));
    } on TimeoutException {
      r.error ??= 'нет ответа';
    } catch (e) {
      r.error ??= _short(e);
    } finally {
      if (st.byedpi != null && !r.ok && proxy != null && proxy.byeDpi.tail.isNotEmpty) {
        r.error = '${r.error ?? ''} [${proxy.byeDpi.tail.last}]'.trim();
      }
      await proxy?.stop().timeout(const Duration(seconds: 3), onTimeout: () {});
    }
  }

  HttpClient _client(int? port) => HttpClient()
    ..findProxy = ((_) => port == null ? 'DIRECT' : 'PROXY 127.0.0.1:$port')
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 1);

  /// GET с пределом на всё сразу: соединение, рукопожатие и ответ (фильтр может «молча» глотать
  /// пакеты — без предела рукопожатие ждёт бесконечно, на этом раньше и зависала проверка).
  static Future<(int, int)> _get(HttpClient c, String url, Duration limit) async {
    final rq = await c.getUrl(Uri.parse(url)).timeout(limit);
    final rs = await rq.close().timeout(limit);
    var n = 0;
    await rs.forEach((d) => n += d.length).timeout(limit);
    return (rs.statusCode, n);
  }

  Future<void> _probePage(CtDpiResult r, int? port) async {
    final c = _client(port);
    try {
      try {
        final (code, _) = await _get(c, 'https://www.youtube.com/generate_204', const Duration(seconds: 10));
        r.pageOk = code == 204;
        if (!r.pageOk) r.error = 'HTTP $code';
      } catch (e) {
        r.error = _short(e);
        return;
      }
      try {
        final (code, n) = await _get(c, 'https://i.ytimg.com/vi/$_testVideo/hqdefault.jpg', const Duration(seconds: 8));
        r.imageOk = code == 200 && n > 1000;
      } catch (_) {}
    } finally {
      c.close(force: true);
    }
  }

  Future<String?> _videoUrl(int strategy) async {
    CtNoDpi.testMode = strategy;
    try {
      await CtNoDpi.apply();
      final j = await CtYtFast.video(_testVideo).timeout(const Duration(seconds: 20));
      final af = (j?['adaptiveFormats'] as List?) ?? const [];
      final f = af.cast<Map>().where((f) => '${f['type']}'.contains('avc1') && '${f['url'] ?? ''}'.isNotEmpty);
      return f.isEmpty ? null : '${f.first['url']}';
    } catch (e) {
      _log.fine('ссылка на видео: $e');
      return null;
    } finally {
      CtNoDpi.testMode = null;
      await CtNoDpi.apply();
    }
  }

  /// Скорость видео. Несколько попыток в пределах [_videoTime], как делает плеер: прокси
  /// отбрасывает мёртвые видеосерверы и при повторе идёт на другой адрес.
  Future<void> _probeVideo(CtDpiResult r, int? port, String videoUrl) async {
    final sw = Stopwatch()..start();
    var n = 0;
    var tries = 0;
    while (n == 0 && sw.elapsed < _videoTime - const Duration(seconds: 2)) {
      tries++;
      final c = _client(port);
      try {
        final left = _videoTime - sw.elapsed;
        final rq = await c.getUrl(Uri.parse(videoUrl)).timeout(left);
        rq.headers.set('range', 'bytes=0-${_maxBytes - 1}');
        ctDirectStreamHeaders(videoUrl).forEach(rq.headers.set);
        final rs = await rq.close().timeout(_videoTime - sw.elapsed);
        if (rs.statusCode != 200 && rs.statusCode != 206) throw HttpException('HTTP ${rs.statusCode}');
        final done = Completer<void>();
        final sub = rs.listen((d) {
          n += d.length;
          if (n >= _maxBytes && !done.isCompleted) done.complete();
        }, onDone: () => done.isCompleted ? null : done.complete(), onError: (Object e) {
          if (!done.isCompleted) done.completeError(e);
        });
        final rest = _videoTime - sw.elapsed;
        await done.future.timeout(rest.isNegative ? Duration.zero : rest, onTimeout: () {});
        await sub.cancel();
      } catch (e) {
        if (n == 0) r.error = '${_short(e)}${tries > 1 ? ' (попыток: $tries)' : ''}';
      } finally {
        c.close(force: true);
      }
    }
    r.bytes = n;
    r.took = sw.elapsed;
  }

  static String _netName(String t) => switch (t) {
        'wifi' => 'Wi-Fi',
        'ethernet' => 'проводная',
        'cellular' => 'мобильная',
        _ => 'неизвестно',
      };

  static String _short(Object e) {
    final s = '$e'.replaceAll('\n', ' ');
    if (e is TimeoutException) return 'нет ответа';
    if (s.contains('Connection reset')) return 'соединение сброшено';
    if (s.contains('Connection refused')) return 'соединение отклонено';
    if (s.contains('HandshakeException')) return 'ошибка шифрования';
    return s.length > 90 ? '${s.substring(0, 90)}…' : s;
  }
}
