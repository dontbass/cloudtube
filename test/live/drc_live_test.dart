// Временная живая проверка: есть ли у VISIONOS звук DRC (не для main).
import 'dart:io';

import 'package:cloudtube/cloudtube/audio_tracks.dart';
import 'package:cloudtube/cloudtube/direct.dart';
import 'package:cloudtube/cloudtube/yt_fast.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ctDirectActive = true;
  CtYtFast.wantAdaptive = true;
  for (final id in ['dQw4w9WgXcQ', 'kJQP7kiw5Fk', '9bZkp7q19f0']) {
    test('DRC $id', () async {
      final j = await CtYtFast.video(id);
      final af = ((j?['adaptiveFormats'] as List?) ?? const []).cast<Map>().where((f) => '${f['type']}'.startsWith('audio/'));
      for (final f in af) {
        stdout.writeln('  $id ${f['itag']} ${f['type']} drc=${CtAudio.isDrc(f)} br=${f['bitrate']}');
      }
    });
  }
}
