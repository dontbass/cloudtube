import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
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
  Future<void>? _preparing;
  String? _preparingUrl;
  Timer? _idle;
  final _prepared = <String>{};
  final _cache = <String, String>{};
  final _sources = <String, String>{};

  /// Браузер закрывается, если задачек не было 2 часа: пересоздание стоит секунд на ТВ,
  /// и после паузы видео стартовало то быстро, то медленно.
  static const _idleAfter = Duration(hours: 2);

  /// Текст скрипта плеера, уже скачанный и прочитанный (не качать второй раз).
  void source(String playerUrl, String js) {
    _sources
      ..clear()
      ..[playerUrl] = js;
  }

  static Directory? _dir;
  static Future<Directory> _folder() async {
    final d = _dir ??= Directory('${(await getApplicationSupportDirectory()).path}/ejs');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// Имя файла по адресу плеера: id плеера и вариант (tv-player-es6 и т. п.).
  static String _key(String playerUrl) =>
      playerUrl.replaceFirst(RegExp(r'^.*?/s/player/'), '').replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');

  Future<InAppWebViewController> _ready() {
    final c = _c;
    if (c != null) return Future.value(c);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<InAppWebViewController> _start() async {
    final dir = await _folder();
    // модули решателя — файлом рядом (браузер читает их сам, без пересылки через приложение)
    final mods = File('${dir.path}/ejs-0.8.0.js');
    if (!await mods.exists()) {
      final lib = await rootBundle.loadString('assets/ejs/yt.solver.lib.min.js');
      final core = await rootBundle.loadString('assets/ejs/yt.solver.core.min.js');
      await mods.writeAsString('$lib\n;Object.assign(globalThis, lib);\n$core\n;globalThis.jsc = jsc;\n');
    }
    final loaded = Completer<InAppWebViewController>();
    final view = HeadlessInAppWebView(
      initialData: InAppWebViewInitialData(
          data: '<!DOCTYPE html><html><head></head><body></body></html>', baseUrl: WebUri('file://${dir.path}/')),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        cacheEnabled: false,
        allowFileAccess: true,
        allowFileAccessFromFileURLs: true,
        allowUniversalAccessFromFileURLs: true,
      ),
      onLoadStop: (c, _) {
        if (!loaded.isCompleted) loaded.complete(c);
      },
    );
    _view = view;
    _prepared.clear();
    await view.run();
    final c = await loaded.future.timeout(const Duration(seconds: 15));
    await _init(c);
    _c = c;
    CtTrace.mark('решатель YouTube: браузер готов');
    return c;
  }

  /// Android мог сбросить страницу встроенного браузера (долго не использовался) — тогда наши
  /// функции пропали. Проверяем одним коротким вызовом и восстанавливаем в том же браузере.
  Future<void> _ensureAlive(InAppWebViewController c) async {
    final r = await c.callAsyncJavaScript(
        functionBody: 'return (typeof __ctLoad === "function" && typeof jsc === "function" && typeof __ctFn === "object") ? "ok" : "lost";');
    if (r?.value == 'ok') return;
    // страницу сбросили вместе с её адресом — файлы со скриптами из неё уже не грузятся;
    // новый браузер поднимается за ~0,1 с, а разобранный плеер берётся из файла
    CtTrace.mark('решатель: страница браузера сброшена — новый браузер');
    dispose();
    await _ready();
  }

  Future<void> _init(InAppWebViewController c) async {
    final mods = File('${(await _folder()).path}/ejs-0.8.0.js');
    // политика Trusted Types по умолчанию: строки-скрипты и адреса скриптов разрешены и после того,
    // как код плеера включит TT; функция загрузки файла-скрипта; модули решателя
    final r = await c.callAsyncJavaScript(functionBody: r"""
      try {
        if (window.trustedTypes && trustedTypes.createPolicy && !trustedTypes.defaultPolicy) {
          try { trustedTypes.createPolicy('default', {createScript: s => s, createHTML: s => s, createScriptURL: s => s}); } catch (e) {}
        }
        globalThis.__ctLoad = (src) => new Promise((res, rej) => {
          const s = document.createElement('script');
          s.src = src;
          s.onload = () => { s.remove(); res(true); };
          s.onerror = () => rej(new Error('не загрузился ' + src));
          document.head.appendChild(s);
        });
        await __ctLoad(mods);
        globalThis.__ctFn = {};
        return typeof globalThis.jsc;
      } catch (e) { return "ERR " + (e && e.stack || e); }
    """, arguments: {'mods': 'file://${mods.path}'});
    if (r?.value != 'function') throw Exception('решатель не загрузился: ${r?.value ?? r?.error}');
  }

  Future<String> _call(String body, Map<String, dynamic> args) async {
    final c = await _ready();
    final res = await c.callAsyncJavaScript(functionBody: body, arguments: args).timeout(const Duration(seconds: 60));
    final v = res?.value;
    if (v is! String) throw Exception('решатель вернул ${v.runtimeType}: ${res?.error}');
    if (v.startsWith('ERR ')) throw Exception('ошибка в решателе: ${v.length > 300 ? v.substring(0, 300) : v}');
    return v;
  }

  /// Подготовить расшифровку для плеера: функции n и sig собираются один раз и остаются в браузере.
  /// Разобранный плеер хранится в файле — при следующих запусках тяжёлый разбор (секунды на ТВ) не нужен.
  Future<void> _prepare(String playerUrl) {
    if (_prepared.contains(playerUrl)) return Future.value();
    if (_preparing != null && _preparingUrl == playerUrl) return _preparing!;
    _preparingUrl = playerUrl;
    return _preparing = _prepare0(playerUrl).whenComplete(() => _preparing = null);
  }

  Future<void> _prepare0(String playerUrl) async {
    await _ready();
    final sw = Stopwatch()..start();
    final dir = await _folder();
    final key = _key(playerUrl);
    final ppFile = File('${dir.path}/pp-$key.js');
    if (await ppFile.exists()) {
      await _call(r"""
        try {
          await __ctLoad(src);
          const fn = {n: null, sig: null};
          Function("_result", globalThis.__ctPPsrc)(fn);
          globalThis.__ctPPsrc = null;
          __ctFn[url] = fn;
          return "ok";
        } catch (e) { return "ERR " + (e && e.stack || e); }
      """, {'src': 'file://${ppFile.path}', 'url': playerUrl});
      _prepared.add(playerUrl);
      CtTrace.mark('решатель: плеер из файла за ${sw.elapsedMilliseconds} мс');
      return;
    }
    // первый раз для этого плеера: исходник — файлом в браузер, разбор там, результат — в файл
    final src = _sources[playerUrl] ?? (await ctHttp.get(Uri.parse(playerUrl))).body;
    final rawFile = File('${dir.path}/player-$key.js');
    final rawPath = rawFile.path;
    await Isolate.run(() => File(rawPath).writeAsStringSync('globalThis.__ctPlayerSrc = ${jsonEncode(src)};'));
    final pp = await _call(r"""
      try {
        await __ctLoad(src);
        const out = jsc({type: 'player', player: globalThis.__ctPlayerSrc, requests: [], output_preprocessed: true});
        globalThis.__ctPlayerSrc = null;
        if (!out || !out.preprocessed_player) return "ERR нет разобранного плеера";
        const fn = {n: null, sig: null};
        Function("_result", out.preprocessed_player)(fn);
        __ctFn[url] = fn;
        return out.preprocessed_player;
      } catch (e) { return "ERR " + (e && e.stack || e); }
    """, {'src': 'file://$rawPath', 'url': playerUrl});
    _prepared.add(playerUrl);
    CtTrace.mark('решатель: плеер разобран за ${sw.elapsedMilliseconds} мс');
    // сохранить разобранный плеер на следующие запуски; старые файлы — удалить
    final ppPath = ppFile.path, dirPath = dir.path, keep = key;
    unawaited(Isolate.run(() {
      for (final f in Directory(dirPath).listSync()) {
        final n = f.uri.pathSegments.last;
        if ((n.startsWith('pp-') || n.startsWith('player-')) && !n.contains(keep)) f.deleteSync();
      }
      File(ppPath).writeAsStringSync('globalThis.__ctPPsrc = ${jsonEncode(pp)};');
      File(rawPath).deleteSync();
    }).catchError((_) {}));
  }

  Future<Map<String, String?>> _solve(String playerUrl, Map<JSChallengeType, List<String>> todo, {bool again = false}) async {
    await _ensureAlive(await _ready());
    // (после _ensureAlive браузер мог смениться — _call сам возьмёт текущий)
    await _prepare(playerUrl);
    final out = await _call(r"""
      const fn = (globalThis.__ctFn || {})[url];
      if (!fn) return "NOPP";
      const res = {};
      for (const r of reqs) {
        const f = fn[r.type];
        for (const ch of r.challenges) {
          try { res[ch] = f ? f(ch) : null; } catch (e) { res[ch] = null; }
        }
      }
      return JSON.stringify(res);
    """, {
      'url': playerUrl,
      'reqs': [
        for (final e in todo.entries) {'type': e.key.name, 'challenges': e.value}
      ],
    });
    if (out == 'NOPP') {
      // браузер потерял подготовленные функции — подготовить заново и повторить (один раз)
      if (again) throw Exception('решатель теряет подготовленный плеер');
      _prepared.remove(playerUrl);
      return _solve(playerUrl, todo, again: true);
    }
    final data = jsonDecode(out) as Map<String, dynamic>;
    return {for (final e in data.entries) e.key: e.value is String ? e.value as String : null};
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

  /// Запустить браузер и подготовить расшифровку заранее.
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
