import 'dart:convert';
import 'dart:io';

import 'package:cloudtube/cloudtube/backup.dart';
import 'package:cloudtube/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast.dart';

void main() {
  test('копия: выгрузка → файл → загрузка в пустую базу даёт те же записи', () async {
    final a = await SembastSqfDb.createInMemory();
    await StoreRef<String, Map<String, Object?>>('settings').record('ct-tv-quality').put(a.db, {'name': 'ct-tv-quality', 'value': '1080'});
    await StoreRef<String, Map<String, Object?>>('settings').record('ct-nodpi').put(a.db, {'name': 'ct-nodpi', 'value': '3'});
    await StoreRef<String, Map<String, Object?>>('offline_subscriptions').record('UC1').put(a.db, {'channelId': 'UC1', 'author': 'Канал'});
    await StoreRef<int, Map<String, Object?>>('homeLayout').record(1).put(a.db, {'dataSources': ['subscription']});
    await StoreRef<String, Map<String, Object?>>('appLogs').record('x').put(a.db, {'m': 'не в копию'});

    final data = await a.ctExportStores(CtBackup.stores);
    final file = gzip.encode(utf8.encode(jsonEncode({'app': 'CloudTube', 'format': 1, 'stores': data})));
    final parsed = CtBackup.parse(file);
    expect(parsed['settings']!.map((e) => e[0]), ['ct-tv-quality'], reason: 'стратегия обхода — своя у устройства');
    expect(parsed.containsKey('appLogs'), isFalse);

    final b = await SembastSqfDb.createInMemory();
    final n = await b.ctImportStores(parsed);
    expect(n, 3);
    expect(await StoreRef<String, Map<String, Object?>>('offline_subscriptions').record('UC1').get(b.db),
        {'channelId': 'UC1', 'author': 'Канал'});
    expect(await StoreRef<int, Map<String, Object?>>('homeLayout').record(1).get(b.db), {'dataSources': ['subscription']});
    expect((await StoreRef<String, Map<String, Object?>>('settings').record('ct-tv-quality').get(b.db))!['value'], '1080');
  });

  test('копия: несжатый JSON тоже читается, чужой файл — понятная ошибка', () {
    final plain = utf8.encode(jsonEncode({'app': 'CloudTube', 'format': 1, 'stores': {'settings': [['k', {'v': 1}]]}}));
    expect(CtBackup.parse(plain)['settings'], [['k', {'v': 1}]]);
    expect(() => CtBackup.parse(utf8.encode('{"hello":1}')), throwsFormatException);
    expect(CtBackup.fileName(DateTime(2026, 12, 18, 9, 5)), 'cloudtube-backup-2026-12-18_09-05.json.gz');
  });
}
