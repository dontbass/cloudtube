import 'dart:io';

import 'package:cloudtube/cloudtube/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('замена exe: старый уходит в .old.exe, новый — на постоянное имя', () async {
    final d = await Directory.systemTemp.createTemp('ctupd');
    final exe = File('${d.path}/CloudTube.exe')..writeAsStringSync('old');
    final fresh = File('${d.path}/fresh.bin')..writeAsStringSync('new');
    await ctWinReplace(current: exe, target: File('${d.path}/CloudTube.exe'), fresh: fresh);
    expect(File('${d.path}/CloudTube.exe').readAsStringSync(), 'new');
    expect(File('${d.path}/CloudTube.old.exe').readAsStringSync(), 'old');
    await d.delete(recursive: true);
  });

  test('запущены как CloudTube.old.exe: новый кладётся на CloudTube.exe', () async {
    final d = await Directory.systemTemp.createTemp('ctupd');
    final running = File('${d.path}/CloudTube.old.exe')..writeAsStringSync('running');
    File('${d.path}/CloudTube.exe').writeAsStringSync('stale');
    final fresh = File('${d.path}/fresh.bin')..writeAsStringSync('new');
    await ctWinReplace(current: running, target: File('${d.path}/CloudTube.exe'), fresh: fresh);
    expect(File('${d.path}/CloudTube.exe').readAsStringSync(), 'new');
    expect(running.readAsStringSync(), 'running');
    expect(ctWinCanonicalName('CloudTube.1795944625123.old.exe'), 'CloudTube.exe');
    await d.delete(recursive: true);
  });
}
