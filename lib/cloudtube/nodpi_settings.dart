import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'nodpi.dart';
import 'nodpi_check.dart';
import 'prefs.dart';

/// Название стратегии для текущей сети — подпись пункта в настройках.
String ctNoDpiLabel() => ctDpiStrategy(CtNoDpi.mode).title;

/// Открыть страницу обхода (телефон и ТВ — пульт ходит по пунктам).
Future<void> ctNoDpiDialog(BuildContext context) async {
  await CtNoDpi.refreshNet(force: true);
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CtNoDpiPage()));
}

class CtNoDpiPage extends StatefulWidget {
  const CtNoDpiPage({super.key});

  @override
  State<CtNoDpiPage> createState() => _CtNoDpiPageState();
}

class _CtNoDpiPageState extends State<CtNoDpiPage> {
  CtDpiCheck? _check;
  bool _running = false;
  String _status = '';
  final _lines = <String>[];

  Future<void> _runCheck() async {
    setState(() {
      _running = true;
      _lines.clear();
    });
    final c = CtDpiCheck((l) {
      if (mounted) setState(() => _lines.add(l));
    }, onStatus: (st) {
      if (mounted) setState(() => _status = st);
    });
    _check = c;
    try {
      await c.run();
    } catch (e) {
      _lines.add('Проверка прервалась: $e');
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _status = '';
        });
      }
    }
  }

  Future<void> _pick(int id) async {
    await CtNoDpi.setMode(id);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(id == 0 ? 'Обход выключен' : 'Включено. Уже открытый ролик запустите заново')));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cur = CtNoDpi.mode;
    final net = CtNoDpi.cellular ? 'мобильной сети' : 'Wi-Fi и проводной сети';
    return Scaffold(
      appBar: AppBar(title: const Text('Обход замедления YouTube (эксперимент)')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Text(
                'Экспериментально. Без VPN: приложение прячет от провайдера, что соединение идёт к YouTube. '
                'Помогает не во всех сетях: если YouTube заблокирован по адресам или у мобильного оператора '
                'белые списки, никакая стратегия не сработает. Стратегия запоминается отдельно для Wi-Fi/провода '
                'и для мобильной сети. Сейчас — для $net.',
                style: t.bodyMedium),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FilledButton.icon(
              autofocus: true,
              onPressed: _running ? null : _runCheck,
              icon: _running
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.network_check),
              label: Text(_running ? 'Проверяю…' : 'Проверить и подобрать автоматически'),
            ),
          ),
          if (_running && _status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(_status, style: t.bodySmall),
            ),
          if (_lines.isNotEmpty)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainer, borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final l in _lines)
                  Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(l, style: t.bodySmall)),
                if (!_running && _check != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: 'CloudTube: проверка обхода\n${_check!.report}'));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context)
                              .showSnackBar(const SnackBar(content: Text('Отчёт скопирован')));
                        }
                      },
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('Скопировать отчёт'),
                    ),
                  ),
              ]),
            ),
          Container(
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainer, borderRadius: BorderRadius.circular(12)),
            child: Text(
                'Проверка не нашла стратегию? Нужен VPN. Чтобы не гнать через него весь трафик, включите в приложении '
                'VPN (Hiddify, v2rayNG, AmneziaVPN и др.) раздельное туннелирование — «только выбранные приложения» — '
                'и отметьте CloudTube. Обход здесь тогда выключите.',
                style: t.bodySmall),
          ),
          SwitchListTile(
            value: CtPrefs.noDpiDoh.value,
            onChanged: (v) async {
              await CtPrefs.noDpiDoh.set(v);
              setState(() {});
            },
            title: const Text('Запасной DNS для YouTube'),
            subtitle: const Text(
                'Если провайдер не отдаёт адреса YouTube или подменяет их, взять адреса через зашифрованный DNS '
                '(Cloudflare, Google, Quad9)'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('Выбрать вручную', style: t.titleSmall),
          ),
          for (final s in ctDpiStrategies.where((s) => s.available))
            ListTile(
              leading: Icon(s.id == cur ? Icons.radio_button_checked : Icons.radio_button_unchecked),
              title: Text(s.title),
              subtitle: Text(s.hint),
              onTap: _running ? null : () => _pick(s.id),
            ),
        ],
      ),
    );
  }
}
