import 'package:cloudtube/cloudtube/theme.dart';
import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cloudtube/l10n/generated/app_localizations.dart';
import 'package:cloudtube/settings/models/db/settings.dart';
import 'package:cloudtube/settings/states/settings.dart';
import 'package:cloudtube/videos/models/sponsor_segment_types.dart';
import 'package:cloudtube/cloudtube/settings_ui.dart';
import 'package:cloudtube/cloudtube/prefs.dart';
import 'package:cloudtube/service.dart' show kCtSponsorDefaultServer;

import 'settings.dart';

@RoutePage()
class SponsorBlockSettingsScreen extends StatelessWidget {
  const SponsorBlockSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    SettingsThemeData theme = settingsTheme(colorScheme);

    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, state) {
        var cubit = context.read<SettingsCubit>();
        return Scaffold(
            appBar: AppBar(
              title: const Text('SponsorBlock'),
            ),
            backgroundColor: ctBg(colorScheme),
            body: SafeArea(
              bottom: false,
              child:
                  SettingsList(lightTheme: theme, darkTheme: theme, sections: [
                SettingsSection(
                    title: Text(locals.sponsorBlockSettingsQuickDescription),
                    tiles: SponsorSegmentType.values
                        .map((t) => SettingsTile.switchTile(
                              initialValue:
                                  state.settings[t.settingsName()]?.value ==
                                      'true',
                              onToggle: (bool value) => cubit.saveSetting(
                                  SettingsValue(
                                      t.settingsName(), value.toString())),
                              title:
                                  Text(SponsorSegmentType.getLabel(t, locals)),
                              description: Text(
                                  SponsorSegmentType.getDescription(t, locals)),
                            ))
                        .toList()),
                // свой сервер SponsorBlock: если sponsor.ajay.app недоступен — прокси на своём сервере
                SettingsSection(title: const Text('Сервер'), tiles: [
                  SettingsTile(
                    title: const Text('Адрес сервера SponsorBlock'),
                    description: ValueListenableBuilder<int>(
                        valueListenable: _serverRev,
                        builder: (_, __, ___) => Text(CtPrefs.sponsorServer.value.isEmpty
                            ? '$kCtSponsorDefaultServer (по умолчанию)'
                            : CtPrefs.sponsorServer.value)),
                    onPressed: (ctx) => _editServer(ctx),
                  ),
                ]),
              ]),
            ));
      },
    );
  }
}

Future<void> _editServer(BuildContext context) async {
  final c = TextEditingController(text: CtPrefs.sponsorServer.value);
  final v = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Сервер SponsorBlock'),
      content: TextField(
        controller: c,
        autofocus: true,
        keyboardType: TextInputType.url,
        decoration: const InputDecoration(hintText: kCtSponsorDefaultServer, helperText: 'Пусто — сервер по умолчанию'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
        TextButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Сохранить')),
      ],
    ),
  );
  c.dispose();
  if (v == null) return;
  if (v.isNotEmpty && !(Uri.tryParse(v)?.hasScheme ?? false)) return;
  await CtPrefs.sponsorServer.set(v);
  _serverRev.value++;
}

final _serverRev = ValueNotifier<int>(0);
