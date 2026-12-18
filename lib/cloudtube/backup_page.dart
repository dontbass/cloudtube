import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'backup.dart';
import 'prefs.dart';

/// Страница «Резервная копия»: сохранить, поделиться, восстановить, автокопия. Телефон, ТВ, ПК.
class CtBackupPage extends StatefulWidget {
  const CtBackupPage({super.key});

  @override
  State<CtBackupPage> createState() => _CtBackupPageState();
}

class _CtBackupPageState extends State<CtBackupPage> {
  bool _busy = false;
  List<File> _files = const [];
  String? _folder;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final f = await CtBackup.list();
      final d = await CtBackup.folder();
      if (mounted) {
        setState(() {
          _files = f;
          _folder = d.path;
        });
      }
    } catch (_) {}
  }

  void _say(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _run(Future<void> Function() job) async {
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      _say('Не получилось: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _reload();
    }
  }

  Future<void> _restore(List<int> bytes) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Восстановить из копии?'),
        content: const Text('Подписки, история, плейлисты и настройки из копии добавятся к текущим '
            '(совпадающие заменятся). После этого приложение нужно перезапустить.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, true), child: const Text('Восстановить')),
        ],
      ),
    );
    if (ok != true) return;
    final n = await CtBackup.restore(bytes);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Готово'),
        content: Text('Восстановлено записей: $n. Закройте приложение и откройте снова, чтобы всё применилось.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Позже')),
          FilledButton(autofocus: true, onPressed: () => exit(0), child: const Text('Закрыть приложение')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final every = CtPrefs.backupEvery.value;
    final last = CtPrefs.backupLast.value;
    return Scaffold(
      appBar: AppBar(title: const Text('Резервная копия')),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(
                  'В копию входят подписки, история и места остановки, плейлисты, все настройки, серверы '
                  '(вместе с входом на них — храните файл как пароль), фильтры и история поиска. '
                  'Скачанные видео не входят. Так же удобно перенести всё с телефона на ТВ или ПК.',
                  style: t.bodyMedium),
            ),
            ListTile(
              autofocus: true,
              leading: const Icon(Icons.save_alt),
              title: const Text('Сохранить копию'),
              subtitle: Text(CtBackup.canPick ? 'Выбрать, куда сохранить файл' : 'В папку копий'),
              onTap: () => _run(() async {
                final r = await CtBackup.saveAs();
                _say(r == true
                    ? 'Копия сохранена'
                    : r == false
                        ? 'Отменено'
                        : 'Копия сохранена в папку копий: ${_folder ?? ''}');
              }),
            ),
            if (Platform.isAndroid)
              ListTile(
                leading: const Icon(Icons.share),
                title: const Text('Поделиться копией'),
                subtitle: const Text('Отправить файл себе в мессенджер или на другое устройство'),
                onTap: () => _run(() async {
                  final f = await CtBackup.saveToFolder(keep: 1000);
                  await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], subject: 'Копия CloudTube'));
                }),
              ),
            if (CtBackup.canPick)
              ListTile(
                leading: const Icon(Icons.restore),
                title: const Text('Восстановить из файла'),
                subtitle: const Text('Выбрать файл копии на устройстве'),
                onTap: () => _run(() async {
                  final b = await CtBackup.pickFile();
                  if (b == null) {
                    _say('Файл не выбран. Копии из папки копий — ниже');
                    return;
                  }
                  await _restore(b);
                }),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.schedule),
              title: const Text('Автоматическая копия'),
              subtitle: Text('${switch (every) {
                0 => 'Выключена',
                1 => 'Каждый день',
                _ => 'Раз в $every дн.',
              }}${last > 0 ? ' · последняя ${_date(DateTime.fromMillisecondsSinceEpoch(last))}' : ''}. Хранятся 5 последних'),
              onTap: () async {
                final v = await showDialog<int>(
                  context: context,
                  builder: (ctx) => SimpleDialog(title: const Text('Автоматическая копия'), children: [
                    for (final (d, l) in const [(0, 'Выключена'), (1, 'Каждый день'), (7, 'Раз в неделю')])
                      SimpleDialogOption(
                        onPressed: () => Navigator.pop(ctx, d),
                        child: Row(children: [
                          Icon(d == every ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                          const SizedBox(width: 16),
                          Text(l),
                        ]),
                      ),
                  ]),
                );
                if (v == null) return;
                await CtPrefs.backupEvery.set(v);
                if (v > 0) await CtBackup.autoIfDue();
                await _reload();
                if (mounted) setState(() {});
              },
            ),
            if (_folder != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('Папка копий: $_folder', style: t.bodySmall),
              ),
            for (final f in _files)
              ListTile(
                leading: const Icon(Icons.history),
                title: Text(f.uri.pathSegments.last),
                subtitle: Text('${_date(f.statSync().modified)} · ${(f.lengthSync() / 1024).ceil()} КБ · нажмите, чтобы восстановить'),
                onTap: () => _run(() async => _restore(await f.readAsBytes())),
              ),
          ],
        ),
      ),
    );
  }

  static String _date(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
  }
}
