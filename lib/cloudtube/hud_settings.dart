import 'package:flutter/material.dart';

import '../settings/views/tv/screens/settings.dart' as tvs;
import 'prefs.dart';
import 'settings_ui.dart';
import 'weather.dart';
import 'weather_city_page.dart';

/// Настройки плашки в плеере (часы, остаток ролика, погода): телефон и планшет.
/// [changed] — перерисовать экран настроек (значения хранятся в [CtPrefs]).
SettingsSection ctHudSettingsSection(VoidCallback changed) {
  final on = CtPrefs.hud.value;
  final city = CtWeather.city;
  Future<void> put(CtPref<bool> p, bool v) async {
    await p.set(v);
    changed();
  }

  return SettingsSection(title: const Text('Плашка в плеере'), tiles: [
    SettingsTile.switchTile(
      leading: const Icon(Icons.schedule),
      initialValue: on,
      onToggle: (v) => put(CtPrefs.hud, v),
      title: const Text('Часы в углу видео'),
      description: const Text('Справа вверху, пока кнопки плеера скрыты'),
    ),
    SettingsTile.switchTile(
      leading: const Icon(Icons.hourglass_bottom),
      enabled: on,
      initialValue: CtPrefs.hudRemaining.value,
      onToggle: (v) => put(CtPrefs.hudRemaining, v),
      title: const Text('Сколько осталось'),
      description: const Text('Время до конца ролика с учётом скорости'),
    ),
    SettingsTile.switchTile(
      leading: const Icon(Icons.wb_sunny_outlined),
      enabled: on,
      initialValue: CtPrefs.hudWeather.value,
      onToggle: (v) => put(CtPrefs.hudWeather, v),
      title: const Text('Погода'),
      description: Text(city == null ? 'Сначала выберите город' : 'Температура и небо: ${city.name}'),
    ),
    SettingsTile.navigation(
      leading: const Icon(Icons.location_city),
      enabled: on && CtPrefs.hudWeather.value,
      title: const Text('Город для погоды'),
      description: Text(city?.label ?? 'Не выбран'),
      onPressed: (context) async {
        await CtWeatherCityPage.open(context);
        changed();
      },
    ),
  ]);
}

/// То же для ТВ: плитки экрана настроек (ОК — переключить).
List<Widget> ctHudTvTiles(VoidCallback changed) {
  final on = CtPrefs.hud.value;
  final city = CtWeather.city;
  Future<void> flip(CtPref<bool> p) async {
    await p.set(!p.value);
    changed();
  }

  return [
    tvs.SettingsTile(
      title: 'Часы в углу видео',
      leading: const Icon(Icons.schedule),
      description: 'Справа вверху, пока панель плеера скрыта',
      onSelected: (_) => flip(CtPrefs.hud),
      trailing: Switch(onChanged: (_) {}, value: on),
    ),
    if (on) ...[
      tvs.SettingsTile(
        title: 'Сколько осталось',
        leading: const Icon(Icons.hourglass_bottom),
        description: 'Время до конца ролика с учётом скорости',
        onSelected: (_) => flip(CtPrefs.hudRemaining),
        trailing: Switch(onChanged: (_) {}, value: CtPrefs.hudRemaining.value),
      ),
      tvs.SettingsTile(
        title: 'Погода',
        leading: const Icon(Icons.wb_sunny_outlined),
        description: city == null ? 'Сначала выберите город' : 'Температура и небо: ${city.name}',
        onSelected: (_) => flip(CtPrefs.hudWeather),
        trailing: Switch(onChanged: (_) {}, value: CtPrefs.hudWeather.value),
      ),
      if (CtPrefs.hudWeather.value)
        tvs.SettingsTile(
          title: 'Город для погоды',
          leading: const Icon(Icons.location_city),
          description: city?.label ?? 'Не выбран — ОК, чтобы выбрать',
          onSelected: (context) async {
            await CtWeatherCityPage.open(context, tv: true);
            changed();
          },
        ),
    ],
  ];
}
