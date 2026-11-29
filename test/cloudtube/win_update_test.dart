import 'dart:io';

import 'package:cloudtube/cloudtube/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('копирование с повторами: ждёт, пока файл освободится', () async {
    final d = await Directory.systemTemp.createTemp('ctupd');
    final src = File('${d.path}/new.exe')..writeAsStringSync('new');
    final dst = File('${d.path}/CloudTube.exe')..writeAsStringSync('old');
    expect(await ctCopyWithRetry(src, dst, tries: 3, delay: const Duration(milliseconds: 10)), isTrue);
    expect(dst.readAsStringSync(), 'new');
    // некуда копировать (папки нет) — после попыток false, без исключения
    expect(await ctCopyWithRetry(src, File('${d.path}/нет/CloudTube.exe'), tries: 2, delay: Duration.zero), isFalse);
    await d.delete(recursive: true);
  });

  test('обычный запуск — не обновление', () async {
    expect(await ctWinFinishUpdate(const []), isFalse);
    expect(await ctWinFinishUpdate(const ['--other']), isFalse);
  });

  test('имена остатков прошлых обновлений сводятся к CloudTube.exe', () {
    expect(ctWinCanonicalName('CloudTube.1795944625123.old.exe'), 'CloudTube.exe');
    expect(ctWinCanonicalName('CloudTube.new.exe'), 'CloudTube.exe');
  });
}
