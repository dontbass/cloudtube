import 'package:flutter/material.dart';

import '../main.dart' show scaffoldKey;
import 'yt_sync.dart';

/// Добавить ролик в «Смотреть позже» аккаунта YouTube или убрать — с сообщением внизу экрана.
Future<void> ctToggleWatchLater(String videoId) async {
  final add = !CtYtSync.inWatchLater(videoId);
  final ok = await CtYtSync.setWatchLater(videoId, add);
  final text = !ok
      ? 'Не получилось — проверьте вход в YouTube и интернет'
      : add
          ? 'Добавлено в «Смотреть позже»'
          : 'Убрано из «Смотреть позже»';
  scaffoldKey.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
}
