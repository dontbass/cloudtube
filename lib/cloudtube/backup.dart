import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import '../globals.dart';
import '../utils/sembast_sqflite_database.dart';
import 'platform.dart';
import 'prefs.dart';
import 'updater.dart' show CtUpdater;

/// Резервная копия и перенос: подписки, история и позиции просмотра, плейлисты и все настройки
/// (CloudTube хранит их в «settings»), серверы, фильтры, раскладка главной, история поиска —
/// одним файлом (JSON, сжатый gzip). Скачанные видео, журнал и кэши в копию не входят.
///
/// Восстановление кладёт записи поверх текущих (ничего не удаляет), затем нужен перезапуск.
abstract final class CtBackup {
  static final _log = Logger('CtBackup');

  static const stores = [
    'settings',
    'serviers',
    'videoFilters',
    'homeLayout',
    'searchHistory',
    'historyVideoCache',
    'progress',
    'offline_subscriptions',
  ];

  /// Настройки, которые описывают само устройство и в копию/из копии не переносятся.
  static const _deviceOnly = {'ct-backup-last', 'ct-nodpi', 'ct-nodpi-mobile', 'ct-win-geometry'};

  static Future<Uint8List> build() async {
    final d = db as SembastSqfDb;
    final data = await d.ctExportStores(stores);
    data['settings']?.removeWhere((kv) => _deviceOnly.contains(kv[0]));
    final json = {
      'app': 'CloudTube',
      'format': 1,
      'version': await CtUpdater.installedVersion().catchError((_) => '?'),
      'created': DateTime.now().toIso8601String(),
      'stores': data,
    };
    return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(json))));
  }

  /// Разбор файла копии (сжатого или нет) → хранилища. Чужой файл — FormatException.
  static Map<String, List<List<Object?>>> parse(List<int> bytes) {
    final raw = bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b ? gzip.decode(bytes) : bytes;
    final j = jsonDecode(utf8.decode(raw));
    if (j is! Map || j['app'] != 'CloudTube' || j['stores'] is! Map) {
      throw const FormatException('это не резервная копия CloudTube');
    }
    final out = <String, List<List<Object?>>>{};
    (j['stores'] as Map).forEach((k, v) {
      if (!stores.contains(k) || v is! List) return;
      out['$k'] = [
        for (final kv in v)
          if (kv is List && kv.length == 2) [kv[0], kv[1]]
      ];
    });
    out['settings']?.removeWhere((kv) => _deviceOnly.contains(kv[0]));
    return out;
  }

  static Future<int> restore(List<int> bytes) async {
    final n = await (db as SembastSqfDb).ctImportStores(parse(bytes));
    await fileDb.syncWithDb().catchError((_) {});
    _log.info('восстановлено записей: $n');
    return n;
  }

  static String fileName([DateTime? t]) {
    final d = (t ?? DateTime.now()).toIso8601String().substring(0, 16).replaceAll(':', '-').replaceAll('T', '_');
    return 'cloudtube-backup-$d.json.gz';
  }

  static const _files = MethodChannel('cloudtube/files');

  /// Папка копий: Android — папка приложения на общем хранилище (видна по USB и в файловых
  /// менеджерах), ПК — Документы/CloudTube/backups.
  static Future<Directory> folder() async {
    Directory d;
    if (Platform.isAndroid) {
      final p = await _files.invokeMethod<String>('backupDir');
      d = Directory(p ?? '${(await getApplicationDocumentsDirectory()).path}/backups');
    } else {
      d = Directory('${(await getApplicationDocumentsDirectory()).path}${Platform.pathSeparator}CloudTube'
          '${Platform.pathSeparator}backups');
    }
    await d.create(recursive: true);
    return d;
  }

  /// Копии в папке, новые первыми.
  static Future<List<File>> list() async {
    final d = await folder();
    final l = d.listSync().whereType<File>().where((f) => f.path.endsWith('.json.gz') || f.path.endsWith('.json')).toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return l;
  }

  static Future<File> saveToFolder({int keep = 5}) async {
    final f = File('${(await folder()).path}${Platform.pathSeparator}${fileName()}');
    await f.writeAsBytes(await build(), flush: true);
    final all = await list();
    for (final old in all.skip(keep)) {
      if (old.path.contains('cloudtube-backup-')) await old.delete().catchError((_) => old);
    }
    await CtPrefs.backupLast.set(DateTime.now().millisecondsSinceEpoch);
    return f;
  }

  /// Сохранить через системный выбор места (Android). false — отменено; null — выбора места
  /// на устройстве нет (часть ТВ): копия сохранена в папку приложения.
  static Future<bool?> saveAs() async {
    if (!Platform.isAndroid) {
      await saveToFolder(keep: 1000);
      return null;
    }
    final tmp = File('${(await getTemporaryDirectory()).path}/${fileName()}');
    await tmp.writeAsBytes(await build(), flush: true);
    try {
      return await _files.invokeMethod<bool>('save', {'path': tmp.path, 'name': fileName()}) ?? false;
    } on PlatformException catch (e) {
      if (e.code != 'nosaf') rethrow;
      await saveToFolder(keep: 1000);
      return null;
    }
  }

  /// Файл для восстановления через системный выбор (Android). null — отменено или выбора нет.
  static Future<List<int>?> pickFile() async {
    if (!Platform.isAndroid) return null;
    try {
      final p = await _files.invokeMethod<String>('open');
      return p == null ? null : await File(p).readAsBytes();
    } on PlatformException catch (e) {
      if (e.code == 'nosaf') return null;
      rethrow;
    }
  }

  /// При запуске: автоматическая копия, если подошёл срок.
  static Future<void> autoIfDue() async {
    final every = CtPrefs.backupEvery.value;
    if (every == 0) return;
    final last = DateTime.fromMillisecondsSinceEpoch(CtPrefs.backupLast.value);
    if (DateTime.now().difference(last) < Duration(days: every)) return;
    try {
      final f = await saveToFolder();
      _log.info('автокопия: ${f.path}');
    } catch (e) {
      _log.warning('автокопия не удалась: $e');
    }
  }

  static bool get canPick => Platform.isAndroid && !ctDesktop;
}
