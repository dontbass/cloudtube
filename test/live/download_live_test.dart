// Временная живая проверка на YouTube (только в отдельной ветке CI, в main не попадает).
import 'dart:io';

import 'package:cloudtube/cloudtube/direct.dart';
import 'package:cloudtube/cloudtube/yt_fast.dart';
import 'package:cloudtube/downloads/download_pick.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;

Future<void> check(String id) async {
  final j = await CtYtFast.video(id);
  if (j == null) {
    for (final c in [yt.YoutubeApiClient.ios, yt.YoutubeApiClient.androidVr, yt.YoutubeApiClient.androidSdkless]) {
      final r = await CtYtFast.player(id, c).catchError((e) => <String, dynamic>{'err': '$e'});
      stdout.writeln('  $id ${c.payload['context']?['client']?['clientName']}: ${r?['playabilityStatus'] ?? r?['err']}');
    }
    final v = await CtYtFast.playerVision(id).catchError((e) => <String, dynamic>{'err': '$e'});
    stdout.writeln('  $id VISIONOS: ${v?['playabilityStatus'] ?? v?['err']}');
  }
  expect(j, isNotNull, reason: 'нет ответа YouTube для $id');
  final v = Video.fromJson(j!);
  final af = v.adaptiveFormats ?? const [];
  stdout.writeln('=== $id «${v.title}»');
  for (final f in af) {
    stdout.writeln('  ${f.itag.padRight(4)} ${(f.qualityLabel ?? '').padRight(12)} ${f.type}');
  }
  stdout.writeln('  высоты для загрузки: ${ctDownloadHeights(af)}');
  for (final want in [1080, 720, 360]) {
    final p = ctPickDownload(af, want);
    if (p == null) {
      stdout.writeln('  $want: нет выбора');
      continue;
    }
    stdout.writeln('  $want → ${p.video.itag} ${ctFmtHeight(p.video)}p ${p.mp4 ? "MP4" : "WebM"}'
        ' + звук ${p.audio.itag} ${p.audio.type}');
  }
  final p = ctPickDownload(af, 1080);
  expect(p, isNotNull);
  for (final u in [p!.video.url, p.audio.url]) {
    final r = await http.get(Uri.parse(u), headers: {...ctDirectStreamHeaders(u), 'Range': 'bytes=0-65535'});
    stdout.writeln('  GET ${u.substring(0, 60)}… → ${r.statusCode}, ${r.bodyBytes.length} байт');
    expect(r.statusCode, anyOf(200, 206));
    expect(r.bodyBytes.length, greaterThan(1000));
  }
}

void main() {
  Logger.root.level = Level.INFO;
  Logger.root.onRecord.listen((r) => stdout.writeln('  [log] ${r.loggerName}: ${r.message}'));
  ctDirectActive = true;
  CtYtFast.wantAdaptive = true;
  test('живая: популярный ролик', () => check('dQw4w9WgXcQ'), timeout: const Timeout(Duration(minutes: 2)));
  test('живая: вебинар 1С:EDI', () async {
    final e = yt.YoutubeExplode();
    final s = await e.search.search('Сервисы 1С:ИТС 1С:EDI поставщикам документооборот с торговыми сетями');
    e.close();
    var ok = 0;
    for (final r in s.take(4)) {
      stdout.writeln('--- найдено: ${r.id.value} «${r.title}» (${r.author})');
      try {
        await check(r.id.value);
        ok++;
      } catch (e) {
        stdout.writeln('  ОШИБКА: $e');
      }
    }
    expect(ok, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
