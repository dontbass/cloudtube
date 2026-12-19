import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:youtube_explode_dart/js_challenge.dart';

import 'trace.dart';

final _log = Logger('CtYtJs');

/// Решение «задачек» плеера YouTube (подпись ссылки и параметр n) во встроенном
/// браузере Android (WebView) — без Deno/Node. Тот же решатель yt-dlp (EJS), что и в
/// YoutubeExplode; нужен для клиента TVHTML5 со входом в аккаунт (как в SmartTube):
/// его ссылки на потоки без этого не открываются.
class CtWebViewEjsSolver extends BaseEJSSolver {
  HeadlessInAppWebView? _view;
  InAppWebViewController? _c;
  Future<InAppWebViewController>? _starting;
  Timer? _idle;

  /// Браузер закрывается, если задачек не было 5 минут (он занимает память).
  static const _idleAfter = Duration(minutes: 5);

  Future<InAppWebViewController> _ready() {
    final c = _c;
    if (c != null) return Future.value(c);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<InAppWebViewController> _start() async {
    // модули решателя встроены в приложение (assets/ejs) — GitHub может быть медленным или недоступным
    try {
      EJSBuilder.preload(await rootBundle.loadString('assets/ejs/yt.solver.lib.min.js'),
          await rootBundle.loadString('assets/ejs/yt.solver.core.min.js'));
    } catch (_) {}
    final modules = await EJSBuilder.getJSModules();
    final loaded = Completer<InAppWebViewController>();
    final view = HeadlessInAppWebView(
      initialData: InAppWebViewInitialData(data: '<!DOCTYPE html><html><body></body></html>'),
      initialSettings: InAppWebViewSettings(javaScriptEnabled: true, cacheEnabled: false),
      onLoadStop: (c, _) {
        if (!loaded.isCompleted) loaded.complete(c);
      },
    );
    _view = view;
    await view.run();
    final c = await loaded.future.timeout(const Duration(seconds: 15));
    await c.evaluateJavascript(source: '$modules\n;true');
    _c = c;
    CtTrace.mark('решатель YouTube: браузер готов');
    return c;
  }

  /// Запустить браузер и разобрать скрипт плеера заранее (решатель кэширует разбор по адресу).
  Future<void> warmUp(String playerUrl) async {
    await _ready();
    try {
      await solveBulk(playerUrl, {JSChallengeType.n: ['AAAAAAAAAAAAAAAA']});
    } catch (_) {}
  }

  @override
  Future<String> executeJavaScript(String jsCode) async {
    _idle?.cancel();
    try {
      final c = await _ready();
      final r = await c.evaluateJavascript(source: jsCode).timeout(const Duration(seconds: 30));
      if (r is! String) throw Exception('решатель вернул ${r.runtimeType}');
      return r;
    } catch (e) {
      _log.warning('ejs: $e');
      rethrow;
    } finally {
      _idle = Timer(_idleAfter, dispose);
    }
  }

  @override
  void dispose() {
    _idle?.cancel();
    final v = _view;
    _view = null;
    _c = null;
    if (v != null) unawaited(v.dispose());
  }
}
