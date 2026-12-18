// Временная проверка: есть ли раскадровки (storyboards) в ответах клиентов (не для main).
import 'dart:io';

import 'package:cloudtube/cloudtube/direct.dart';
import 'package:cloudtube/cloudtube/yt_fast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;

void main() {
  ctDirectActive = true;
  test('storyboards', () async {
    for (final (n, c) in [('ios', yt.YoutubeApiClient.ios), ('tv', yt.YoutubeApiClient.tv)]) {
      final r = await CtYtFast.player('dQw4w9WgXcQ', c).catchError((e) => <String, dynamic>{'err': '$e'});
      final sb = r?['storyboards'];
      stdout.writeln('  $n: keys=${r?.keys.toList()} storyboards=${'$sb'.substring(0, '$sb'.length.clamp(0, 400))}');
    }
    final v = await CtYtFast.playerVision('dQw4w9WgXcQ').catchError((e) => <String, dynamic>{'err': '$e'});
    stdout.writeln('  vision: storyboards=${'${v?['storyboards']}'.substring(0, '${v?['storyboards']}'.length.clamp(0, 400))}');
  });
}
