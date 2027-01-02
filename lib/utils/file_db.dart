import 'dart:async';
import 'package:cloudtube/cloudtube/platform.dart';
import 'dart:convert';
import 'dart:io';

import 'package:cloudtube/downloads/models/downloaded_video.dart';
import 'package:cloudtube/extensions.dart';
import 'package:cloudtube/globals.dart';
import 'package:cloudtube/home/models/db/home_layout.dart';
import 'package:cloudtube/offline_subscriptions/models/offline_subscription.dart';
import 'package:cloudtube/search/models/db/search_history_item.dart';
import 'package:cloudtube/settings/models/db/app_logs.dart';
import 'package:cloudtube/settings/models/db/settings.dart';
import 'package:cloudtube/settings/models/db/video_filter.dart';
import 'package:cloudtube/videos/models/db/dearrow_cache.dart';
import 'package:cloudtube/videos/models/db/history_video_cache.dart';
import 'package:cloudtube/videos/models/db/progress.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../notifications/models/db/channel_notifications.dart';
import '../notifications/models/db/playlist_notifications.dart';
import '../notifications/models/db/subscription_notifications.dart';
import '../settings/models/db/server.dart';
import 'interfaces/db.dart';

part 'file_db.g.dart';

/// this is probably far from the best way to do this but issues with DBs not working on multiple isolates
/// this will just read and write plain json to files
/// methods will follow whatever used to be in the DB
/// this has very low read/write, it should be fine

const _subNotifsFile = 'subscription_notifications.json',
    _channelNotifFile = 'channel_notifications.json',
    _playlistNotifsFile = "playlist_notifications.json",
    _genericSettings = "generic_settings.json",
    _offlineSubsFile = "offline_subscriptions.json",
    _offlineSeenFile = "offline_subscriptions_seen.json",
    _fileDbFolder = 'fileDb';

final _log = Logger('FileDb');

class FileDB extends IDbClient {
  FileDB();

  /// Настройки в памяти (фоновый изолят): загружаются [loadSettingsMirror].
  final Map<String, String> _settings = {};

  /// Журнал фоновой проверки: пишется в фоне, при запуске приложения переносится в «Журнал».
  Future<void> appendBackgroundLog(String line) async {
    try {
      final f = await _openAppFile('background.log');
      if (await f.exists() && await f.length() > 64 * 1024) await f.writeAsString('');
      await f.writeAsString('$line\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  /// Когда фоновая проверка работала: по расписанию и по кнопке «Проверить сейчас».
  Future<void> markBackgroundRun({required bool scheduled}) async {
    try {
      final f = await _openAppFile('background_runs.json');
      Map<String, dynamic> m = {};
      if (await f.exists()) m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      m[scheduled ? 'scheduled' : 'manual'] = DateTime.now().toIso8601String();
      await f.writeAsString(jsonEncode(m), flush: true);
    } catch (_) {}
  }

  /// (по расписанию, по кнопке) — время последних запусков фоновой проверки.
  Future<(DateTime?, DateTime?)> lastBackgroundRuns() async {
    try {
      final f = await _openAppFile('background_runs.json');
      if (!await f.exists()) return (null, null);
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return (DateTime.tryParse('${m['scheduled'] ?? ''}'), DateTime.tryParse('${m['manual'] ?? ''}'));
    } catch (_) {
      return (null, null);
    }
  }

  Future<List<String>> takeBackgroundLog() async {
    try {
      final f = await _openAppFile('background.log');
      if (!await f.exists()) return const [];
      final lines = (await f.readAsLines()).where((l) => l.trim().isNotEmpty).toList();
      await f.delete();
      return lines;
    } catch (_) {
      return const [];
    }
  }

  Future<void> loadSettingsMirror() async {
    _settings
      ..clear()
      ..addAll((await getGenericSettings()).settings);
  }

  Future<void> setSubscriptionNotifications(bool b) => _modify((s) => s.subscriptionNotifications = b);

  Future<bool> getSubscriptionNotifications() async {
    return (await getGenericSettings()).subscriptionNotifications;
  }

  Future<void> setLocale(String? l) => _modify((s) => s.locale = l);

  Future<String?> getLocale() async {
    return (await getGenericSettings()).locale;
  }

  static Future<void> _writing = Future.value();

  /// Изменения файла настроек — строго по очереди, «прочитать → изменить → записать» целиком:
  /// одновременные записи перемешивали содержимое, а две параллельные правки затирали друг друга
  /// (например, копия настроек могла вернуть старый сервер или выключить уведомления подписок).
  Future<void> _modify(FutureOr<void> Function(FileDbGenericSettings s) change) {
    final next = _writing.then((_) async {
      final s = await getGenericSettings();
      await change(s);
      File f = await _openAppFile(_genericSettings);
      await _writeMapToFile(f, s.toJson());
    });
    _writing = next.catchError((_) {});
    return next;
  }

  Future<FileDbGenericSettings> getGenericSettings() async {
    File f = await _openAppFile(_genericSettings);
    var content = await _readFileAsMap(f);
    try {
      if (content.isNotEmpty) return FileDbGenericSettings.fromJson(content);
    } catch (e) {
      _log.info('generic settings: $e');
    }
    return FileDbGenericSettings();
  }

  Future<SubscriptionNotification?> getLastSubscriptionNotification() async {
    File f = await _openAppFile(_subNotifsFile);
    var content = await _readFileAsMap(f);
    if (content.isNotEmpty) {
      return SubscriptionNotification.fromJson(content);
    } else {
      return null;
    }
  }

  Future<void> setLastSubscriptionNotification(
      SubscriptionNotification sub) async {
    File f = await _openAppFile(_subNotifsFile);
    await _writeMapToFile(f, sub.toJson());
  }

  Future<ChannelNotification?> getChannelNotification(String channelId) async {
    return (await getAllChannelNotifications())
        .firstWhereOrNull((element) => element.channelId == channelId);
  }

  Future<List<ChannelNotification>> getAllChannelNotifications() async {
    File f = await _openAppFile(_channelNotifFile);
    var contents = await _readFileAsMap(f);
    return contents.values.map((e) => ChannelNotification.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<void> deleteChannelNotification(ChannelNotification notif) async {
    var notifs = await getAllChannelNotifications();
    notifs.removeWhere((element) => element.channelId == notif.channelId);
    await _updateChannelNotifications(notifs);
  }

  Future<void> upsertChannelNotification(ChannelNotification notif) async {
    List<ChannelNotification> notifs = await getAllChannelNotifications();
    notifs.removeWhere((element) => element.channelId == notif.channelId);
    notifs.add(notif);
    await _updateChannelNotifications(notifs);
  }

  Future<void> setChannelNotificationLastViewedVideo(
      String channelId, String videoId) async {
    var notif = await getChannelNotification(channelId);
    if (notif != null) {
      notif.lastSeenVideoId = videoId;
      notif.timestamp = DateTime.now().millisecondsSinceEpoch;
      await upsertChannelNotification(notif);
    }
  }

  Future<PlaylistNotification?> getPlaylistNotification(
      String playlistId) async {
    return (await getAllPlaylistNotifications())
        .firstWhereOrNull((element) => element.playlistId == playlistId);
  }

  Future<List<PlaylistNotification>> getAllPlaylistNotifications() async {
    File f = await _openAppFile(_playlistNotifsFile);
    var contents = await _readFileAsMap(f);
    return contents.values
        .map((e) => PlaylistNotification.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> deletePlaylistNotification(PlaylistNotification notif) async {
    var notifs = await getAllPlaylistNotifications();
    notifs.removeWhere((element) => element.playlistId == notif.playlistId);
    await _updatePlayListNotifications(notifs);
  }

  Future<void> upsertPlaylistNotification(PlaylistNotification notif) async {
    List<PlaylistNotification> notifs = await getAllPlaylistNotifications();
    notifs.removeWhere((element) => element.playlistId == notif.playlistId);
    notifs.add(notif);
    await _updatePlayListNotifications(notifs);
  }

  Future<void> setPlaylistNotificationLastViewedVideo(
      String playlistId, int videoCount) async {
    var notif = await getPlaylistNotification(playlistId);
    if (notif != null) {
      notif.lastVideoCount = videoCount;
      notif.timestamp = DateTime.now().millisecondsSinceEpoch;
      await upsertPlaylistNotification(notif);
    }
  }

  Future<void> _updateChannelNotifications(
      List<ChannelNotification> notifications) async {
    Map<String, ChannelNotification> map = {};
    for (var element in notifications) {
      map[element.channelId] = element;
    }

    File f = await _openAppFile(_channelNotifFile);
    await _writeMapToFile(f, map);
  }

  Future<void> _updatePlayListNotifications(
      List<PlaylistNotification> notifications) async {
    Map<String, PlaylistNotification> map = {};
    for (var element in notifications) {
      map[element.playlistId] = element;
    }

    File f = await _openAppFile(_playlistNotifsFile);
    await _writeMapToFile(f, map);
  }

  Future<File> _openAppFile(String path) async {
    late Directory docsDir;
    try {
      docsDir = await ctDataDir();
    } catch (e) {
      docsDir = Directory.current;
    }

    docsDir = Directory(p.join(docsDir.path, _fileDbFolder));

    if (!(await docsDir.exists())) {
      await docsDir.create(recursive: true);
    }

    var dbPath = p.join(docsDir.path, path);

    return File(dbPath);
  }

  Future<void> _writeMapToFile(File f, Map<String, dynamic> map) async {
    var string = jsonEncode(map);
    _log.fine("Writing json to ${f.path}: $string");
    await f.writeAsString(string, mode: FileMode.write);
  }

  Future<Map<String, dynamic>> _readFileAsMap(File f) async {
    try {
      final contents = await f.readAsString();

      return jsonDecode(contents) as Map<String, dynamic>;
    } catch (e) {
      return {};
    }
  }

  Future<void> clearDb() async {
    var f = await _openAppFile(_channelNotifFile);
    try {
      await f.delete();
    } catch (e) {
      log.fine('file doesn\'t exist');
    }

    f = await _openAppFile(_playlistNotifsFile);
    try {
      await f.delete();
    } catch (e) {
      log.fine('file doesn\'t exist');
    }

    f = await _openAppFile(_subNotifsFile);
    try {
      await f.delete();
    } catch (e) {
      log.fine('file doesn\'t exist');
    }

    f = await _openAppFile(_genericSettings);
    try {
      await f.delete();
    } catch (e) {
      log.fine('file doesn\'t exist');
    }
  }

  /*
  * This is getting worst and worst. we will only implement the required things for the work manager.
   */
  @override
  Future<void> useServer(Server server) => _modify((s) => s.server = server);

  @override
  Future<Server> getCurrentlySelectedServer() async {
    return (await getGenericSettings()).server!;
  }

  @override
  Future<List<Server>> getServers() async {
    return [(await getGenericSettings()).server!];
  }

  @override
  Future<void> addToSearchHistory(SearchHistoryItem searchHistoryItem) async {}

  /// Копия настроек основной базы для фоновой проверки (без неё она падала на первом же
  /// обращении к настройке). Длинные значения (кэши, списки) не нужны фону — пропускаем.
  Future<void> mirrorSettings() async {
    final m = <String, String>{};
    for (final v in db.getAllSettings()) {
      if (v.value.length <= 2048) m[v.name] = v.value;
    }
    // вход в аккаунт YouTube хранится у записи youtube.direct (не у текущего сервера) — без этой
    // копии фоновая проверка со своим сервером не видела вход и смотрела только подписки
    // на устройстве: уведомлений о подписках аккаунта не было
    final yt = db.getServer(_ytUrl)?.authToken;
    if (yt != null && yt.isNotEmpty) m[_ytKey] = yt;
    await _modify((s) => s.settings = m);
  }

  static const _ytKey = '__ct_yt_refresh';
  static const _ytUrl = 'https://youtube.direct';

  Future<void> syncWithDb() async {
    _log.fine('Syncing file settings with DB');
    try {
      await setOfflineSubscriptions(await db.getOfflineSubscriptions());
    } catch (err) {
      _log.fine('offline subs mirror: $err');
    }
    final locale = db.getSettings(localeSettingName)?.value;
    Server? server;
    try {
      server = await db.getCurrentlySelectedServer();
    } catch (err) {
      _log.fine("No server selected in the DB settings, we proceed without");
    }
    await _modify((s) {
      s.locale = locale;
      if (server != null) s.server = server;
    });
  }

  /*
  We don't care about anything below this
   */
  @override
  Future<void> cleanOldLogs() async {}

  @override
  Future<void> clearExcessSearchHistory() async {}

  @override
  Future<void> clearSearchHistory() {
    // TODO: implement clearSearchHistory
    throw UnimplementedError();
  }

  @override
  close() {}

  @override
  Future<void> deleteDownload(DownloadedVideo vid) {
    // TODO: implement deleteDownload
    throw UnimplementedError();
  }

  @override
  Future<void> deleteFilter(VideoFilter filter) {
    // TODO: implement deleteFilter
    throw UnimplementedError();
  }

  @override
  deleteServerById(Server server) {
    // TODO: implement deleteServerById
    throw UnimplementedError();
  }

  @override
  deleteSetting(String name) {
    _settings.remove(name);
  }

  @override
  List<DownloadedVideo> getAllDownloads() => const [];

  @override
  List<VideoFilter> getAllFilters() => const [];

  @override
  List<SettingsValue> getAllSettings() => [for (final e in _settings.entries) SettingsValue(e.key, e.value)];

  @override
  List<AppLog> getAppLogs() => const [];

  @override
  DeArrowCache? getDeArrowCache(String videoId) => null;

  @override
  DownloadedVideo? getDownloadByVideoId(String videoId) => null;

  @override
  HistoryVideoCache? getHistoryVideoByVideoId(String videoId) => null;

  @override
  HomeLayout getHomeLayout() {
    // TODO: implement getHomeLayout
    throw UnimplementedError();
  }

  @override
  List<String> getSearchHistory() => const [];

  @override
  Server? getServer(String url) {
    // фоновая проверка: вход в аккаунт YouTube (копия из основной базы, см. mirrorSettings)
    final yt = _settings[_ytKey];
    if (url == _ytUrl && yt != null && yt.isNotEmpty) return Server(url: url, authToken: yt);
    return null;
  }

  @override
  SettingsValue? getSettings(String name) {
    final v = _settings[name];
    if (v != null) return SettingsValue(name, v);
    return name == useProxySettingName ? SettingsValue(useProxySettingName, "false") : null;
  }

  @override
  double getVideoProgress(String videoId) => 0;

  @override
  Future<void> insertLogs(AppLog log) async {
    await super.insertLogs(log);
  }

  @override
  Future<void> saveFilter(VideoFilter filter) {
    // TODO: implement saveFilter
    throw UnimplementedError();
  }

  @override
  saveProgress(Progress progress) {}

  @override
  saveSetting(SettingsValue setting) {
    _settings[setting.name] = setting.value;
  }

  @override
  Future<void> upsertDeArrowCache(DeArrowCache cache) async {}

  @override
  Future<void> upsertDownload(DownloadedVideo vid) {
    // TODO: implement upsertDownload
    throw UnimplementedError();
  }

  @override
  Future<void> upsertHistoryVideo(HistoryVideoCache vid) async {}

  @override
  Future<void> upsertHomeLayout(HomeLayout layout) {
    // TODO: implement upsertHomeLayout
    throw UnimplementedError();
  }

  @override
  upsertServer(Server server) async {
    await super.upsertServer(server);
  }

  @override
  Future<void> deleteFromSearchHistory(String search) {
    // TODO: implement deleteFromSearchHistory
    throw UnimplementedError();
  }

  @override
  Future<void> addOfflineSubscription(OfflineSubscription sub) {
    // TODO: implement addOfflineSubscription
    throw UnimplementedError();
  }

  @override
  Future<void> deleteOfflineSubscription(String channelId) {
    // TODO: implement deleteOfflineSubscription
    throw UnimplementedError();
  }

  /// Подписки «на устройстве» — копия для фоновой проверки (основная база не работает
  /// в фоновом изоляте). Обновляется при каждой подписке/отписке и при запуске.
  @override
  Future<List<OfflineSubscription>> getOfflineSubscriptions() async {
    final m = await _readFileAsMap(await _openAppFile(_offlineSubsFile));
    return [
      for (final e in m.entries) OfflineSubscription(channelId: e.key, channelName: '${e.value}'),
    ];
  }

  Future<void> setOfflineSubscriptions(List<OfflineSubscription> subs) async {
    await _writeMapToFile(
        await _openAppFile(_offlineSubsFile), {for (final s in subs) s.channelId: s.channelName});
  }

  /// Последний известный ролик каждого канала из подписок на устройстве: канал → id ролика.
  Future<Map<String, String>> getOfflineSeen() async {
    final m = await _readFileAsMap(await _openAppFile(_offlineSeenFile));
    return m.map((k, v) => MapEntry(k, '$v'));
  }

  Future<void> setOfflineSeen(Map<String, String> seen) async {
    await _writeMapToFile(await _openAppFile(_offlineSeenFile), seen);
  }

  @override
  Future<bool> isOfflineSubscribed(String channelId) async =>
      (await getOfflineSubscriptions()).any((s) => s.channelId == channelId);
}

@JsonSerializable()
class FileDbGenericSettings {
  Server?
      server; // we only store the currently used server because that's what we're interested in
  bool subscriptionNotifications = false;
  String? locale;
  /// Копия настроек основной базы (название → значение) для фоновой проверки.
  Map<String, String> settings = {};

  FileDbGenericSettings();

  factory FileDbGenericSettings.fromJson(Map<String, dynamic> json) =>
      _$FileDbGenericSettingsFromJson(json);

  Map<String, dynamic> toJson() => _$FileDbGenericSettingsToJson(this);
}
