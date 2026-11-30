import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:device_info_plus/device_info_plus.dart';
import 'download.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'prefs.dart';

final _log = Logger('CtUpdater');
const _channel = MethodChannel('cloudtube/update');

/// Откуда брать обновления: релизы GitHub публичного репозитория.
/// В своём форке поменяйте на свой owner/repo.
const kCtUpdateRepo = 'dontbass/cloudtube';

/// Сведения о свежей сборке из GitHub Releases.
class CtRelease {
  final String version;
  final String notes;
  final Map<String, String> files; // abi -> url
  final Map<String, int> sizes;

  /// sha256 файлов (abi -> hex), если GitHub его отдал (поле digest у файла релиза).
  final Map<String, String> sha256;

  CtRelease(this.version, this.notes, this.files, this.sizes, {this.sha256 = const {}});

  factory CtRelease.fromGitHub(Map<String, dynamic> j) {
    final files = <String, String>{};
    final sizes = <String, int>{};
    for (final a in (j['assets'] as List? ?? [])) {
      final m = RegExp(r'-(arm64-v8a|armeabi-v7a|x86_64)\.apk$').firstMatch('${a['name']}');
      if (m != null) {
        files[m.group(1)!] = '${a['browser_download_url']}';
        sizes[m.group(1)!] = (a['size'] as num?)?.toInt() ?? 0;
      }
    }
    final notes = '${j['body'] ?? ''}'.replaceAll(RegExp(r'\n*Для большинства телефонов.*$', dotAll: true), '');
    return CtRelease('${j['tag_name']}'.replaceFirst('v', ''), notes, files, sizes);
  }
}

/// 1.1.3 > 1.0.19: сравнение по частям версии
int ctCompareVersions(String a, String b) {
  final pa = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
  final pb = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
  for (var i = 0; i < 3; i++) {
    final x = i < pa.length ? pa[i] : 0, y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

class CtUpdater {
  static bool _busy = false;

  static Future<String> installedVersion() async => (await PackageInfo.fromPlatform()).version;

  static Future<CtRelease?> fetch() async {
    if (Platform.isWindows) return _fetchWindows();
    final r = await http.get(Uri.parse('https://api.github.com/repos/$kCtUpdateRepo/releases/latest'),
        headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw 'GitHub ответил ${r.statusCode}';
    return CtRelease.fromGitHub(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
  }

  /// Проверка обновлений. [manual] — пользователь нажал сам: сообщаем и «обновлений нет».
  /// Автопроверка при сбое сети повторяется через 30 с и через 2 мин (в машине и на ТВ сеть
  /// часто поднимается позже запуска приложения).
  static Future<void> check(BuildContext context, {bool manual = false, int attempt = 0}) async {
    if (!(Platform.isAndroid || Platform.isWindows) || _busy) return;
    _busy = true;
    if (Platform.isWindows) unawaited(_cleanupWindows());
    try {
      final rel = await fetch();
      final cur = await installedVersion();
      if (!context.mounted || rel == null) return;
      if (ctCompareVersions(rel.version, cur) <= 0 || rel.files.isEmpty) {
        if (manual) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('У вас последняя версия')));
        }
        return;
      }
      // «Позже» откладывает напоминание об этой версии на сутки (раньше — навсегда)
      if (!manual) {
        final skip = CtPrefs.updateSkip.value.split('|');
        final at = skip.length > 1 ? int.tryParse(skip[1]) ?? 0 : 0;
        if (skip.first == rel.version &&
            DateTime.now().millisecondsSinceEpoch - at < const Duration(hours: 24).inMilliseconds) {
          return;
        }
      }
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Доступно обновление ${rel.version}'),
          content: SingleChildScrollView(
            child: Text(rel.notes.trim().isEmpty ? 'Новая версия CloudTube.' : rel.notes.trim()),
          ),
          actions: [
            TextButton(
                onPressed: () {
                  CtPrefs.updateSkip.set('${rel.version}|${DateTime.now().millisecondsSinceEpoch}');
                  Navigator.pop(ctx, false);
                },
                child: const Text('Позже')),
            FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, true), child: const Text('Обновить')),
          ],
        ),
      );
      if (go == true && context.mounted) {
        // ошибка загрузки — сообщаем всегда (раньше при автопроверке она терялась,
        // а окно «Доступно обновление» появлялось снова через 30 с)
        final messenger = ScaffoldMessenger.of(context);
        try {
          await _downloadAndInstall(context, rel);
        } catch (e) {
          _log.warning('update download: $e');
          messenger.showSnackBar(SnackBar(content: Text('Не удалось обновить: ${_why(e)}')));
        }
      }
    } catch (e) {
      _log.warning('update check: $e');
      if (manual && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Не удалось проверить обновления: ${_why(e)}')));
      } else if (!manual && attempt < 2) {
        Future.delayed(Duration(seconds: attempt == 0 ? 30 : 120), () {
          if (context.mounted) check(context, attempt: attempt + 1);
        });
      }
    } finally {
      _busy = false;
    }
  }

  static String _why(Object e) {
    final t = '$e';
    if (e is TlsException || t.contains('HandshakeException') || t.contains('CERTIFICATE')) {
      return 'проверьте дату и время на устройстве';
    }
    if (e is SocketException || t.contains('SocketException') || t.contains('Failed host lookup')) {
      return 'нет подключения к интернету';
    }
    if (e is TimeoutException) return 'GitHub не отвечает, попробуйте позже';
    return t;
  }

  static Future<String?> _pickAbi(CtRelease rel) async {
    final abis = (await DeviceInfoPlugin().androidInfo).supportedAbis;
    for (final a in abis) {
      if (rel.files.containsKey(a)) return a;
    }
    return rel.files.keys.isEmpty ? null : rel.files.keys.first;
  }

  static Future<void> _downloadAndInstall(BuildContext context, CtRelease rel) async {
    if (Platform.isWindows) return _windowsUpdate(context, rel);
    final abi = await _pickAbi(rel);
    if (abi == null) throw 'нет сборки для этого устройства';
    final url = rel.files[abi]!;

    final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final path = '${dir.path}/CloudTube-${rel.version}-$abi.apk';

    final progress = ValueNotifier<double?>(null);
    final cancel = CtCancel();
    if (!context.mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    showDialog(
      context: context,
      barrierDismissible: false,
      // «Назад» не закрывает окно: иначе по окончании загрузки закрылся бы экран под ним
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
        title: Text('Загрузка ${rel.version}'),
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, p, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: p),
            const SizedBox(height: 12),
            Text(p == null ? 'Подключение…' : '${(p * 100).round()} %'),
          ]),
        ),
        actions: [TextButton(onPressed: () => cancel.cancel(), child: const Text('Отмена'))],
      ),
      ),
    );
    try {
      await ctDownloadFile(url, path, cancel: cancel, onProgress: (got, total) {
        final t = total > 0 ? total : (rel.sizes[abi] ?? 0);
        if (t > 0) progress.value = got / t;
      });
    } on CtCancelled {
      nav.pop();
      return;
    } catch (e) {
      nav.pop();
      rethrow;
    }
    nav.pop();
    if (!context.mounted) return;
    await install(context, path);
  }

  /// Разрешение «Установка из неизвестных источников» — один раз; потом системное окно установки.
  static Future<void> install(BuildContext context, String path) async {
    final can = await _channel.invokeMethod<bool>('canInstall') ?? false;
    if (!can) {
      if (!context.mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Нужно разрешение'),
          content: const Text(
              'Разрешите CloudTube устанавливать приложения: включите переключатель на следующем экране '
              'и вернитесь назад — установка продолжится.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Открыть настройки')),
          ],
        ),
      );
      if (ok != true) return;
      await _channel.invokeMethod('openInstallSettings');
      // ждём, пока пользователь вернётся из настроек с включённым разрешением (до 2 минут)
      for (var i = 0; i < 240; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
        if (await _channel.invokeMethod<bool>('canInstall') == true) break;
      }
      if (await _channel.invokeMethod<bool>('canInstall') != true) return;
    }
    await _channel.invokeMethod('install', {'path': path});
  }

  // ---------------- Windows: один файл CloudTube.exe, обновляет сам себя ----------------

  /// Сборка для Windows лежит в пре-релизе windows-preview: CloudTube.exe и версия в CloudTube-windows.json.
  static Future<CtRelease?> _fetchWindows() async {
    final r = await http.get(Uri.parse('https://api.github.com/repos/$kCtUpdateRepo/releases/tags/windows-preview'),
        headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw 'GitHub ответил ${r.statusCode}';
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    String? exe, json, sha;
    var size = 0;
    for (final a in (j['assets'] as List? ?? [])) {
      final name = '${(a as Map)['name']}';
      if (name == 'CloudTube.exe') {
        exe = '${a['browser_download_url']}';
        size = (a['size'] as num?)?.toInt() ?? 0;
        final d = '${a['digest'] ?? ''}';
        if (d.startsWith('sha256:')) sha = d.substring(7).toLowerCase();
      }
      if (name == 'CloudTube-windows.json') json = '${a['browser_download_url']}';
    }
    if (exe == null || json == null) return null;
    final v = await http.get(Uri.parse(json)).timeout(const Duration(seconds: 15));
    if (v.statusCode != 200) throw 'GitHub ответил ${v.statusCode}';
    final raw = utf8.decode(v.bodyBytes).replaceFirst('\uFEFF', '');
    final version = '${(jsonDecode(raw) as Map)['version'] ?? ''}';
    if (version.isEmpty) return null;
    return CtRelease(version, 'Новая версия CloudTube для Windows.', {'win': exe}, {'win': size},
        sha256: {if (sha != null) 'win': sha});
  }

  /// Остатки прошлых обновлений: CloudTube.old.exe, CloudTube.new.exe и «цепочки»
  /// CloudTube.old.old.exe… (старый способ переименовывал запущенный exe, Windows переводила
  /// на него ярлыки — и имена росли с каждым обновлением). Запущенный файл не трогаем.
  static Future<void> _cleanupWindows() async {
    final exe = File(Platform.resolvedExecutable);
    final canon = ctWinCanonicalName(exe.uri.pathSegments.last);
    final base = canon.substring(0, canon.length - 4).toLowerCase();
    final junk = RegExp('^${RegExp.escape(base)}(\\.(old|new|\\d{10,}))+\\.exe\$', caseSensitive: false);
    try {
      await for (final f in exe.parent.list()) {
        final n = f.uri.pathSegments.isEmpty ? '' : f.uri.pathSegments.last;
        if (f is! File || !junk.hasMatch(n) || f.path.toLowerCase() == exe.path.toLowerCase()) continue;
        try {
          await f.delete();
        } catch (_) {} // ещё запущен — уберём в следующий раз
      }
    } catch (_) {}
    try {
      final d = Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}update');
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }

  /// Обновление Windows: новый exe скачивается в папку данных программы и проверяется
  /// (размер и sha256 с GitHub), затем запускается с --ct-replace и после выхода этой версии
  /// сам встаёт на постоянное имя CloudTube.exe (см. [ctWinFinishUpdate]).
  static Future<void> _windowsUpdate(BuildContext context, CtRelease rel) async {
    final exe = File(Platform.resolvedExecutable);
    final dir = exe.parent.path;
    final target = File('$dir${Platform.pathSeparator}${ctWinCanonicalName(exe.uri.pathSegments.last)}');
    final messenger = ScaffoldMessenger.of(context);

    // писать в папку программы можно? (Program Files — нет, без прав администратора)
    try {
      final t = File('$dir${Platform.pathSeparator}.ct-write-test');
      await t.writeAsString('1');
      await t.delete();
    } catch (e) {
      _log.warning('windows update: папка недоступна для записи: $e');
      messenger.showSnackBar(const SnackBar(
          content: Text('Не удалось заменить файл программы. Переместите CloudTube.exe в обычную папку '
              '(например, «Документы») и повторите обновление.')));
      return;
    }

    final work = Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}update');
    try {
      if (await work.exists()) await work.delete(recursive: true);
    } catch (_) {}
    await work.create(recursive: true);
    final fresh = File('${work.path}${Platform.pathSeparator}CloudTube.exe');

    final progress = ValueNotifier<double?>(null);
    var cancelled = false;
    if (!context.mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    final client = http.Client();
    showDialog(
      context: context,
      barrierDismissible: false,
      // «Назад» не закрывает окно: иначе по окончании загрузки закрылся бы экран под ним
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
        title: Text('Загрузка ${rel.version}'),
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, p, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: p),
            const SizedBox(height: 12),
            Text(p == null ? 'Подключение…' : (p >= 1 ? 'Проверка файла…' : '${(p * 100).round()} %')),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () {
                cancelled = true;
                client.close(); // обрывает и «зависшую» загрузку
              },
              child: const Text('Отмена'))
        ],
      ),
      ),
    );
    try {
      final res = await client
          .send(http.Request('GET', Uri.parse(rel.files['win']!)))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw 'GitHub ответил ${res.statusCode}';
      final total = res.contentLength ?? rel.sizes['win'] ?? 0;
      final sink = fresh.openWrite();
      var got = 0;
      try {
        // 30 с без данных — загрузка зависла
        await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
          if (cancelled) throw const _Cancelled();
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) progress.value = got / total;
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && got != total) throw 'файл скачался не полностью';
      final want = rel.sha256['win'];
      if (want != null) {
        final have = (await crypto.sha256.bind(fresh.openRead()).first).toString();
        if (have != want) throw 'скачанный файл повреждён (контрольная сумма не совпала)';
      }
      // Подменяет новая версия сама: запускается из папки загрузки с --ct-replace, ждёт выхода
      // этой (упакованный Enigma Virtual Box exe держит свой файл открытым — ни заменить, ни
      // переименовать его, пока программа запущена, нельзя), копирует себя на постоянное имя
      // и перезапускается. Без скриптов: скрытый PowerShell блокировала защита Windows.
      await Process.start(fresh.path, ['--ct-replace', target.path], mode: ProcessStartMode.detached);
      exit(0);
    } catch (e) {
      nav.pop();
      try {
        await fresh.delete();
      } catch (_) {}
      if (!cancelled) {
        _log.warning('windows update: $e');
        rethrow;
      }
    } finally {
      client.close();
    }
  }
}

/// Постоянное имя программы: без хвостов «.old» / «.new», которые оставлял прежний способ
/// обновления («CloudTube.old.old.exe» → «CloudTube.exe»). Своё имя пользователя сохраняется.
String ctWinCanonicalName(String name) {
  var base = name.toLowerCase().endsWith('.exe') ? name.substring(0, name.length - 4) : name;
  base = base.replaceFirst(RegExp(r'((\.\d{10,})?\.(old|new))+$', caseSensitive: false), '');
  return '${base.isEmpty ? 'CloudTube' : base}.exe';
}

/// Вторая половина обновления Windows: это новая версия, запущенная из папки загрузки с
/// `--ct-replace <путь>`. Ждёт, пока старая закроется (до 60 с), копирует себя на её место,
/// запускает и выходит; окно не показывается (оно появляется только после первого кадра).
/// Итог — в update.log рядом. false — это обычный запуск.
Future<bool> ctWinFinishUpdate(List<String> args) async {
  final i = args.indexOf('--ct-replace');
  if (!Platform.isWindows || i < 0 || i + 1 >= args.length) return false;
  final target = File(args[i + 1]);
  final self = File(Platform.resolvedExecutable);
  final ok = await ctCopyWithRetry(self, target, tries: 120, delay: const Duration(milliseconds: 500));
  try {
    File('${self.parent.path}${Platform.pathSeparator}update.log').writeAsStringSync(
        '${DateTime.now().toIso8601String()} ok=$ok ${self.path} -> ${target.path}\n',
        mode: FileMode.append);
  } catch (_) {}
  // не вышло — запускаем прежнюю версию: она предложит обновиться снова
  await Process.start(target.path, const [], mode: ProcessStartMode.detached);
  exit(0);
}

/// Копировать [src] поверх [dst], пока не получится: файл старой версии занят, пока она
/// не закрылась (а сразу после — бывает, ещё держит антивирус).
Future<bool> ctCopyWithRetry(File src, File dst, {int tries = 120, Duration delay = const Duration(milliseconds: 500)}) async {
  for (var n = 0; n < tries; n++) {
    try {
      await src.copy(dst.path);
      return true;
    } catch (_) {
      await Future.delayed(delay);
    }
  }
  return false;
}

class _Cancelled implements Exception {
  const _Cancelled();
}
