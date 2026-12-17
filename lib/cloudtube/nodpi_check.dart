import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';

import 'direct.dart' show ctDirectStreamHeaders;
import 'nodpi.dart';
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
    if (error != null && !pageOk) return 'не работает: $error';
    final parts = <String>[
      pageOk ? 'youtube.com открылся' : 'youtube.com не открылся',
      imageOk ? 'картинки грузятся' : 'картинки не грузятся',
      if (mbps != null) 'видео ${mbps!.toStringAsFixed(1)} Мбит/с' else if (error != null) 'видео: $error',
    ];
    return parts.join(', ');
  }
}

/// Проверка соединения с YouTube: DNS, затем каждая стратегия обхода по очереди — открывается ли
/// youtube.com, грузятся ли картинки и с какой скоростью идёт видео. Лучшая стратегия
/// запоминается для текущей сети (Wi-Fi/провод или мобильная).
class CtDpiCheck {
  CtDpiCheck(this.onLine);

  final void Function(String line) onLine;
  static final _log = Logger('CtDpiCheck');
  final _lines = <String>[];
  final results = <CtDpiResult>[];
  CtDpiStrategy? best;
  String verdict = '';

  static const _testVideo = 'dQw4w9WgXcQ';
  static const _maxBytes = 6 * 1024 * 1024;
  static const _videoTime = Duration(seconds: 8);

  String get report => _lines.join('\n');

  void _say(String l) {
    _lines.add(l);
    _log.info(l);
    onLine(l);
  }

  Future<void> run() async {
    final net = await CtNoDpi.netType();
    await CtNoDpi.refreshNet(force: true);
    _say('Сеть: ${_netName(net)}. Сейчас: «${ctDpiStrategy(CtNoDpi.mode).title}».');

    // 1. DNS: провайдер и зашифрованный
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

    // 2. ссылка на тестовое видео (через обход, если YouTube без него не отвечает)
    String? videoUrl;
    for (final id in [CtNoDpi.mode, if (CtNoDpi.byeDpiAvailable) 10, 3]) {
      CtNoDpi.testMode = id;
      try {
        await CtNoDpi.apply();
        final j = await CtYtFast.video(_testVideo).timeout(const Duration(seconds: 20));
        final af = (j?['adaptiveFormats'] as List?) ?? const [];
        final f = af.cast<Map>().where((f) => '${f['type']}'.contains('avc1') && '${f['url'] ?? ''}'.isNotEmpty);
        videoUrl = f.isEmpty ? null : '${f.first['url']}';
      } catch (e) {
        _log.fine('ссылка на видео ($id): $e');
      }
      if (videoUrl != null) break;
    }
    CtNoDpi.testMode = null;
    await CtNoDpi.apply();
    _say(videoUrl == null
        ? 'Ссылку на тестовое видео получить не удалось — проверяю только youtube.com и картинки.'
        : 'Тестовое видео получено, проверяю скорость каждой стратегии (до ${_videoTime.inSeconds} с на каждую).');

    // 3. стратегии по очереди
    for (final st in ctDpiStrategies.where((s) => s.available)) {
      final r = CtDpiResult(st);
      results.add(r);
      final proxy = st.id == 0 ? null : CtDpiProxy(fixed: st.id, allTargets: true);
      try {
        await proxy?.start();
        await _probe(r, proxy?.port, videoUrl);
      } catch (e) {
        r.error ??= _short(e);
      } finally {
        if (st.byedpi != null && !r.ok && proxy != null && proxy.byeDpi.tail.isNotEmpty) {
          r.error = '${r.error ?? ''} [${proxy.byeDpi.tail.last}]'.trim();
        }
        await proxy?.stop();
      }
      _say('• ${st.title}: ${r.summary}');
    }

    // 4. вывод
    final working = results.where((r) => r.ok).toList();
    final off = results.firstWhere((r) => r.strategy.id == 0);
    if (working.isEmpty) {
      best = null;
      verdict = 'Ни одна стратегия не помогла. Похоже, YouTube в этой сети заблокирован по адресам '
          'или работают белые списки (часто на мобильном интернете) — здесь нужен VPN или сервер-посредник.';
    } else {
      working.sort((a, b) => (b.mbps ?? 0).compareTo(a.mbps ?? 0));
      final top = working.first;
      final offOk = off.ok && (videoUrl == null || (off.mbps ?? 0) >= 2 && (off.mbps ?? 0) >= (top.mbps ?? 0) * 0.7);
      best = offOk ? off.strategy : top.strategy;
      verdict = offOk
          ? 'Замедления в этой сети не видно — обход не нужен, он будет выключен.'
          : 'Лучшая стратегия: «${top.strategy.title}»'
              '${top.mbps != null ? ' (${top.mbps!.toStringAsFixed(1)} Мбит/с, без обхода — ${off.mbps?.toStringAsFixed(1) ?? 'не работает'})' : ''}. '
              'Она включена для ${CtNoDpi.cellular ? 'мобильной сети' : 'Wi-Fi и проводной сети'}.';
      await CtNoDpi.setMode(best!.id);
    }
    _say(verdict);
  }

  Future<void> _probe(CtDpiResult r, int? port, String? videoUrl) async {
    final client = HttpClient()
      ..findProxy = ((_) => port == null ? 'DIRECT' : 'PROXY 127.0.0.1:$port')
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 1);
    try {
      try {
        final rq = await client.getUrl(Uri.parse('https://www.youtube.com/generate_204'));
        final rs = await rq.close().timeout(const Duration(seconds: 10));
        await rs.drain<void>();
        r.pageOk = rs.statusCode == 204;
      } catch (e) {
        r.error = _short(e);
        return;
      }
      try {
        final rq = await client.getUrl(Uri.parse('https://i.ytimg.com/vi/$_testVideo/hqdefault.jpg'));
        final rs = await rq.close().timeout(const Duration(seconds: 10));
        var n = 0;
        await rs.forEach((c) => n += c.length).timeout(const Duration(seconds: 10));
        r.imageOk = rs.statusCode == 200 && n > 1000;
      } catch (_) {}
      if (videoUrl == null) return;
      final sw = Stopwatch()..start();
      var n = 0;
      try {
        final rq = await client.getUrl(Uri.parse(videoUrl));
        rq.headers.set('range', 'bytes=0-${_maxBytes - 1}');
        ctDirectStreamHeaders(videoUrl).forEach(rq.headers.set);
        final rs = await rq.close().timeout(_videoTime);
        if (rs.statusCode != 200 && rs.statusCode != 206) throw HttpException('HTTP ${rs.statusCode}');
        final done = Completer<void>();
        final sub = rs.listen((c) {
          n += c.length;
          if (n >= _maxBytes && !done.isCompleted) done.complete();
        }, onDone: () => done.isCompleted ? null : done.complete(), onError: (Object e) {
          if (!done.isCompleted) done.completeError(e);
        });
        final left = _videoTime - sw.elapsed;
        await done.future.timeout(left.isNegative ? Duration.zero : left, onTimeout: () {});
        await sub.cancel();
      } catch (e) {
        if (n == 0) r.error = _short(e);
      }
      r.bytes = n;
      r.took = sw.elapsed;
    } finally {
      client.close(force: true);
    }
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
