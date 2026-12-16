import 'package:flutter/material.dart';

import 'nodpi.dart';
import 'prefs.dart';

/// Варианты обхода в порядке показа (номера — как в CtPrefs.noDpi / NoDpiTube).
const _options = <(int, String, String)>[
  (0, 'Выключен', 'Если YouTube и так работает: VPN, обход на роутере, свой сервер'),
  (3, 'Вариант 1 — по одному байту', 'Начало соединения режется на кусочки по байту. Обычно хватает'),
  (2, 'Вариант 2 — имя сайта по 2 байта', 'Если с первым видео не грузится'),
  (1, 'Вариант 3 — по 2 байта, первый кусок «теряется»',
      'Для упорных провайдеров; соединение открывается чуть дольше'),
];

String ctNoDpiLabel() {
  final m = CtPrefs.noDpi.value;
  return _options.firstWhere((o) => o.$1 == m, orElse: () => _options.first).$2;
}

/// Выбор варианта обхода замедления YouTube (телефон и ТВ — пульт ходит по пунктам).
Future<void> ctNoDpiDialog(BuildContext context) async {
  final cur = CtPrefs.noDpi.value;
  final picked = await showDialog<int>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Обход замедления YouTube'),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
              'Без VPN: приложение само прячет от провайдера, что соединение идёт к YouTube. '
              'Не поможет, если YouTube заблокирован по адресу. Если видео не грузится — попробуйте другой вариант '
              'и запустите ролик заново.'),
        ),
        for (final o in _options)
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(o.$1),
            child: Row(children: [
              Icon(o.$1 == cur ? Icons.radio_button_checked : Icons.radio_button_unchecked),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(o.$2, style: Theme.of(ctx).textTheme.titleSmall),
                  Text(o.$3, style: Theme.of(ctx).textTheme.bodySmall),
                ]),
              ),
            ]),
          ),
      ],
    ),
  );
  if (picked == null || picked == cur) return;
  await CtPrefs.noDpi.set(picked);
  await CtNoDpi.apply();
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(picked == 0
            ? 'Обход выключен'
            : 'Обход включён. Уже открытый ролик запустите заново')));
  }
}
