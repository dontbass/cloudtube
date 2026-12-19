import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:youtube_explode_dart/js_challenge.dart';

import 'net.dart';
import 'trace.dart';

final _log = Logger('CtYtJs');

/// Решение «задачек» плеера YouTube (подпись ссылки и параметр n) во встроенном браузере
/// Android (WebView) — тот же решатель yt-dlp (EJS), что использует SmartTube.
///
/// Скрипт плеера (~2,5 МБ) передаётся в браузер и разбирается один раз; разобранный вариант
/// остаётся в браузере, дальше туда уходят только сами «задачки» — без пересылки мегабайтов
/// и без подвисаний. Вызовы — без eval строки: скрипт плеера включает в странице Trusted Types,
/// и после этого eval запрещён (так ломалось второе видео). Политика Trusted Types «default»
/// ставится заранее, чтобы и внутренние вычисления решателя оставались разрешены.
class CtWebViewEjsSolver {
  HeadlessInAppWebView? _view;
  InAppWebViewController? _c;
  Future<InAppWebViewController>? _starting;
  Timer? _idle;
  final _prepared = <String>{};
  final _cache = <String, String>{};
  final _sources = <String, String>{};

  /// Текст скрипта плеера, уже скачанный и прочитанный (не качать второй раз).
  void source(String playerUrl, String js) {
    _sources
      ..clear()
      ..[playerUrl] = js;
  }

  /// Браузер закрывается, если задачек не было 10 минут (он занимает память).
  static const _idleAfter = Duration(minutes: 10);

  Future<InAppWebViewController> _ready() {
    final c = _c;
    if (c != null) return Future.value(c);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<InAppWebViewController> _start() async {
    final lib = await rootBundle.loadString('assets/ejs/yt.solver.lib.min.js');
    final core = await rootBundle.loadString('assets/ejs/yt.solver.core.min.js');
    final loaded = Completer<InAppWebViewController>();
    final view = HeadlessInAppWebView(
      initialData: InAppWebViewInitialData(data: '<!DOCTYPE html><html><body></body></html>'),
      initialSettings: InAppWebViewSettings(javaScriptEnabled: true, cacheEnabled: false),
      onLoadStop: (c, _) {
        if (!loaded.isCompleted) loaded.complete(c);
      },
    );
    _view = view;
    _prepared.clear();
    await view.run();
    final c = await loaded.future.timeout(const Duration(seconds: 15));
    // 1) политика Trusted Types по умолчанию: строки-скрипты разрешены и после того, как плеер включит TT;
    // 2) модули решателя: lib → globalThis, затем core (объявляет jsc)
    final r = await c.callAsyncJavaScript(functionBody: r'''
      try {
        if (window.trustedTypes && trustedTypes.createPolicy && !trustedTypes.defaultPolicy) {
          try { trustedTypes.createPolicy('default', {createScript: s => s, createHTML: s => s, createScriptURL: s => s}); } catch (e) {}
        }
        (0, eval)(lib + "\n;Object.assign(globalThis, lib);\n" + core +
          "\n;globalThis.jsc = (typeof jsc !== 'undefined') ? jsc : globalThis.jsc;");
        globalThis.__ctPP = {};
        return typeof globalThis.jsc;
      } catch (e) { return "ERR " + (e && e.stack || e); }
    ''', arguments: {'lib': lib, 'core': core});
    if (r?.value != 'function') throw Exception('решатель не загрузился: ${r?.value ?? r?.error}');
    _c = c;
    CtTrace.mark('решатель YouTube: браузер готов');
    return c;
  }

  Future<String> _call(String body, Map<String, dynamic> args) async {
    final c = await _ready();
    final res = await c.callAsyncJavaScript(functionBody: body, arguments: args).timeout(const Duration(seconds: 40));
    final v = res?.value;
    if (v is! String) throw Exception('решатель вернул ${v.runtimeType}: ${res?.error}');
    if (v.startsWith('ERR ')) throw Exception('ошибка в решателе: ${v.length > 300 ? v.substring(0, 300) : v}');
    return v;
  }

  /// Разобрать скрипт плеера один раз; разобранный вариант остаётся в браузере.
  Future<void> _prepare(String playerUrl) async {
    if (_prepared.contains(playerUrl)) return;
    final player = _sources[playerUrl] ?? (await ctHttp.get(Uri.parse(playerUrl))).body;
    await _call(r'''
      try {
        const out = jsc({type: 'player', player: player, requests: [{type: 'n', challenges: ['AAAAAAAAAAAAAAAA']}], output_preprocessed: true});
        if (!out || !out.preprocessed_player) return "ERR нет разобранного плеера: " + JSON.stringify(out).slice(0, 200);
        (globalThis.__ctPP = globalThis.__ctPP || {})[url] = out.preprocessed_player;
        return "ok";
      } catch (e) { return "ERR " + (e && e.stack || e); }
    ''', {'player': player, 'url': playerUrl});
    _prepared.add(playerUrl);
  }

  Future<Map<String, String?>> _solve(String playerUrl, Map<JSChallengeType, List<String>> todo, {bool again = false}) async {
    await _prepare(playerUrl);
    final out = await _call(r'''
      try {
        const pp = (globalThis.__ctPP || {})[url];
        if (!pp) return "NOPP";
        const r = jsc({type: 'preprocessed', preprocessed_player: pp, requests: reqs});
        return JSON.stringify(r);
      } catch (e) { return "ERR " + (e && e.stack || e); }
    ''', {
      'url': playerUrl,
      'reqs': [
        for (final e in todo.entries) {'type': e.key.name, 'challenges': e.value}
      ],
    });
    if (out == 'NOPP') {
      // браузер потерял разобранный плеер — разобрать заново и повторить (один раз)
      if (again) throw Exception('решатель теряет разобранный плеер');
      _prepared.remove(playerUrl);
      return _solve(playerUrl, todo, again: true);
    }
    final data = jsonDecode(out) as Map<String, dynamic>;
    if (data['type'] != 'result') throw Exception('решатель: ${data['error'] ?? data['type']}');
    final res = <String, String?>{};
    for (final r in (data['responses'] as List? ?? const [])) {
      if (r is! Map || r['type'] != 'result') continue;
      (r['data'] as Map?)?.forEach((k, v) => res['$k'] = v is String ? v : null);
    }
    return res;
  }

  /// Расшифровать подписи и n. Повторяет один раз в новом браузере, если старый сломался.
  Future<Map<String, String?>> solveBulk(String playerUrl, Map<JSChallengeType, List<String>> requests) async {
    _idle?.cancel();
    try {
      final out = <String, String?>{};
      final todo = <JSChallengeType, List<String>>{};
      for (final e in requests.entries) {
        for (final ch in e.value) {
          final hit = _cache['${e.key.name}|$playerUrl|$ch'];
          if (hit != null) {
            out[ch] = hit;
          } else {
            (todo[e.key] ??= []).add(ch);
          }
        }
      }
      if (todo.isEmpty) return out;
      Map<String, String?> got;
      try {
        got = await _solve(playerUrl, todo);
      } catch (e) {
        _log.warning('ejs (повтор в новом браузере): $e');
        CtTrace.mark('решатель: ${'$e'.split('\n').first} — повтор в новом браузере');
        dispose();
        got = await _solve(playerUrl, todo);
      }
      for (final e in todo.entries) {
        for (final ch in e.value) {
          final v = got[ch];
          out[ch] = v;
          if (v != null) _cache['${e.key.name}|$playerUrl|$ch'] = v;
        }
      }
      if (_cache.length > 2000) _cache.clear();
      return out;
    } finally {
      _idle = Timer(_idleAfter, dispose);
    }
  }

  /// Запустить браузер и разобрать скрипт плеера заранее.
  Future<void> warmUp(String playerUrl) async {
    _idle?.cancel();
    try {
      await _prepare(playerUrl);
    } finally {
      _idle = Timer(_idleAfter, dispose);
    }
  }

  void dispose() {
    _idle?.cancel();
    final v = _view;
    _view = null;
    _c = null;
    _prepared.clear();
    if (v != null) unawaited(v.dispose());
  }
}
