import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

import 'nodpi.dart';

/// Защита от мешающего обхода замедления.
///
/// Обход нужен только там, где YouTube тормозят. Если он включён (случайно, после проверки
/// в другой сети и т.п.) там, где не нужен, запросы к YouTube виснут без ошибки — лента
/// бесконечно грузится. Защита это замечает и сама исправляет:
///  1. сразу после запуска (если обход включён) и после двух сетевых ошибок YouTube за 2 минуты
///     проверяет, отвечает ли YouTube через обход;
///  2. если через обход не отвечает, а без обхода — отвечает, обход для текущей сети выключается
///     и пользователь видит сообщение, почему.
/// Если без обхода YouTube тоже не отвечает — дело не в обходе, ничего не меняем.
/// Выключает не чаще раза за запуск: если пользователь включил обход снова, это его решение.
abstract final class CtDpiGuard {
  static final _log = Logger('CtDpiGuard');

  static const message = 'Обход замедления мешал загрузке YouTube и был выключен. '
      'Включить снова: Настройки → Обход замедления YouTube.';

  static bool _done = false;
  static bool _checking = false;
  static final _fails = <DateTime>[];

  /// Отвечает ли YouTube: [viaBypass] — через обход, иначе напрямую (подменяется в тестах).
  static Future<bool> Function({required bool viaBypass}) probe = _probe;

  /// Включён ли сейчас обход (подменяется в тестах).
  static bool Function() active = () => CtNoDpi.active;

  /// Выключить обход для текущей сети (подменяется в тестах).
  static Future<void> Function() disable = () => CtNoDpi.setMode(0);

  /// Показать сообщение пользователю (подставляет приложение).
  static void Function(String text) notify = (_) {};

  /// Запрос к YouTube прошёл.
  static void ok() => _fails.clear();

  /// Запрос к YouTube не прошёл. Считаются только сетевые ошибки (нет соединения, таймаут,
  /// обрыв), а не ответы YouTube вроде «видео недоступно».
  static void fail(Object error) {
    if (_done || !isNetError(error) || !active()) return;
    final now = DateTime.now();
    _fails
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 2))
      ..add(now);
    if (_fails.length >= 2) unawaited(check());
  }

  static bool isNetError(Object e) {
    if (e is SocketException || e is TimeoutException || e is HandshakeException || e is HttpException) {
      return true;
    }
    if (e is http.ClientException) return true;
    final s = '$e';
    return s.contains('SocketException') ||
        s.contains('Connection closed') ||
        s.contains('Connection reset') ||
        s.contains('timed out') ||
        s.contains('TimeoutException') ||
        s.contains('HandshakeException');
  }

  /// Проверить и при необходимости выключить обход. Возвращает true, если выключили.
  static Future<bool> check() async {
    if (_done || _checking || !active()) return false;
    _checking = true;
    try {
      if (await probe(viaBypass: true)) {
        _fails.clear();
        return false;
      }
      if (!await probe(viaBypass: false)) {
        _log.info('обход: YouTube не отвечает ни через обход, ни без него — обход не трогаем');
        return false;
      }
      _done = true;
      _fails.clear();
      _log.warning('обход: через обход YouTube не отвечает, без обхода — отвечает. Обход выключен');
      await disable();
      notify(message);
      return true;
    } catch (e) {
      _log.info('обход: проверка не удалась: $e');
      return false;
    } finally {
      _checking = false;
    }
  }

  static Future<bool> _probe({required bool viaBypass}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..findProxy = viaBypass ? CtNoDpi.findProxy : ((_) => 'DIRECT');
    try {
      final req = await client.getUrl(Uri.parse('https://www.youtube.com/generate_204')).timeout(const Duration(seconds: 8));
      final res = await req.close().timeout(const Duration(seconds: 8));
      await res.drain<void>().timeout(const Duration(seconds: 4), onTimeout: () {});
      return res.statusCode == 204 || res.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Для тестов.
  static void reset() {
    _done = false;
    _checking = false;
    _fails.clear();
  }
}
