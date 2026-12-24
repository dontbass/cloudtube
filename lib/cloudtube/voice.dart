import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Голосовой поиск: системное распознавание речи Android (микрофон пульта или телефона).
/// На устройствах без него (часть китайских приставок, Windows) кнопки микрофона не показываются.
class CtVoice {
  static const _channel = MethodChannel('cloudtube/voice');

  /// Есть ли распознавание речи. Проверяется один раз при запуске ([init]).
  static final available = ValueNotifier<bool>(false);

  /// Экран поиска ТВ должен сразу начать слушать (нажали микрофон на главной или кнопку на пульте).
  static bool _startOnOpen = false;

  static Future<void> init() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      available.value = await _channel.invokeMethod<bool>('available') ?? false;
    } catch (_) {
      available.value = false;
    }
  }

  /// Попросить экран поиска начать с голосового ввода.
  static void requestOnOpen() => _startOnOpen = true;

  /// Забрать просьбу (один раз): true — экран поиска сразу открывает распознавание.
  static bool takeOnOpen() {
    final v = _startOnOpen;
    _startOnOpen = false;
    return v && available.value;
  }

  /// Послушать и вернуть распознанный текст; null — отменили, ничего не сказали или ошибка.
  static Future<String?> listen() async {
    if (!available.value) return null;
    try {
      final text = await _channel.invokeMethod<String>('listen');
      final t = text?.trim() ?? '';
      return t.isEmpty ? null : t;
    } catch (_) {
      return null;
    }
  }

  /// Кнопки пульта, которые должны открывать голосовой поиск (микрофон / «Поиск»),
  /// если система передаёт их приложению, а не своему ассистенту.
  static bool isVoiceKey(LogicalKeyboardKey k) => k == LogicalKeyboardKey.browserSearch || k == LogicalKeyboardKey.find;
}
