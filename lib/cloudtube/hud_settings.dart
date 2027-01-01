import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';

import '../router.dart';
import '../settings/views/tv/screens/settings.dart' as tvs;
import '../utils/views/components/select_list_dialog.dart';
import 'player_hud.dart';
import 'direct.dart' show ctDirectActive;
import 'prefetch.dart';
import 'prefs.dart';
import 'settings_ui.dart';
import 'weather.dart';
import 'weather_city_page.dart';

const _weatherHint = 'На плашке и на заставке во время паузы';
const _onlyWeatherHint = 'Выключите часы и «Сколько осталось» — на плашке останется только погода';

/// Настройки плашки в плеере (часы, остаток ролика, погода) и заставки на паузе:
/// телефон и планшет. [changed] — перерисовать экран (значения хранятся в [CtPrefs]).
SettingsSection ctHudSettingsSection(VoidCallback changed) {
  final on = CtPrefs.hud.value;
  final weather = CtPrefs.hudWeather.value;
  final city = CtWeather.city;
  Future<void> put<T>(CtPref<T> p, T v) async {
    await p.set(v);
    changed();
  }

  void choose(BuildContext context, String title, List<String> names, CtPref<int> pref) =>
      SelectList.show<int>(context,
          values: [for (var i = 0; i < names.length; i++) i],
          value: pref.value,
          itemBuilder: (i, selected) => Text(names[i],
              style: Theme.of(context)
                  .textTheme
                  .bodyLarge
                  ?.copyWith(color: selected ? Theme.of(context).colorScheme.primary : null)),
          onSelect: (i) => put(pref, i),
          title: title);

  return SettingsSection(title: const Text('Плашка в плеере: часы, погода, буфер'), tiles: [
    SettingsTile.switchTile(
      leading: const Icon(Icons.picture_in_picture_alt),
      initialValue: on,
      onToggle: (v) => put(CtPrefs.hud, v),
      title: const Text('Плашка в углу видео'),
      description: const Text('Справа вверху, пока кнопки плеера скрыты'),
    ),
    SettingsTile.switchTile(
      leading: const Icon(Icons.schedule),
      enabled: on,
      initialValue: CtPrefs.hudClock.value,
      onToggle: (v) => put(CtPrefs.hudClock, v),
      title: const Text('Часы'),
      description: const Text(_onlyWeatherHint),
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
      leading: const Icon(Icons.downloading_rounded),
      enabled: on,
      initialValue: CtPrefs.hudBuffer.value,
      onToggle: (v) => put(CtPrefs.hudBuffer, v),
      title: const Text('Буфер'),
      description: const Text(_bufferHint),
    ),
    SettingsTile.navigation(
      leading: const Icon(Icons.format_size),
      enabled: on,
      title: const Text('Размер плашки'),
      value: Text(ctHudSizeNames[CtPrefs.hudSize.value]),
      onPressed: (context) => choose(context, 'Размер плашки', ctHudSizeNames, CtPrefs.hudSize),
    ),
    SettingsTile.navigation(
      leading: const Icon(Icons.contrast),
      enabled: on,
      title: const Text('Фон плашки'),
      description: const Text('Темнее — лучше видно на светлом видео'),
      value: Text(ctHudBgNames[CtPrefs.hudBg.value]),
      onPressed: (context) => choose(context, 'Фон плашки', ctHudBgNames, CtPrefs.hudBg),
    ),
    SettingsTile.switchTile(
      leading: const Icon(Icons.wb_sunny_outlined),
      initialValue: weather,
      onToggle: (v) => put(CtPrefs.hudWeather, v),
      title: const Text('Погода'),
      description: Text(city == null ? 'Сначала выберите город' : '$_weatherHint: ${city.name}'),
    ),
    SettingsTile.navigation(
      leading: const Icon(Icons.location_city),
      enabled: weather,
      title: const Text('Город для погоды'),
      description: Text(city?.label ?? 'Не выбран'),
      onPressed: (context) async {
        await CtWeatherCityPage.open(context);
        changed();
      },
    ),
  ]);
}

/// То же для ТВ: плитки экрана настроек (ОК — переключить или выбрать).
List<Widget> ctHudTvTiles(VoidCallback changed) {
  final on = CtPrefs.hud.value;
  final weather = CtPrefs.hudWeather.value;
  final city = CtWeather.city;
  Future<void> flip(CtPref<bool> p) async {
    await p.set(!p.value);
    changed();
  }

  void choose(BuildContext context, String title, List<String> names, CtPref<int> pref) =>
      AutoRouter.of(context).push(TvSelectFromListRoute(
        title: title,
        options: names,
        selected: names[pref.value],
        onSelect: (s) async {
          final i = names.indexOf(s);
          if (i >= 0) await pref.set(i);
          changed();
        },
      ));

  return [
    tvs.SettingsTile(
      title: 'Плашка в углу видео',
      leading: const Icon(Icons.picture_in_picture_alt),
      description: 'Справа вверху, пока панель плеера скрыта',
      onSelected: (_) => flip(CtPrefs.hud),
      trailing: Switch(onChanged: (_) {}, value: on),
    ),
    if (on) ...[
      tvs.SettingsTile(
        title: 'Часы',
        leading: const Icon(Icons.schedule),
        description: _onlyWeatherHint,
        onSelected: (_) => flip(CtPrefs.hudClock),
        trailing: Switch(onChanged: (_) {}, value: CtPrefs.hudClock.value),
      ),
      tvs.SettingsTile(
        title: 'Сколько осталось',
        leading: const Icon(Icons.hourglass_bottom),
        description: 'Время до конца ролика с учётом скорости',
        onSelected: (_) => flip(CtPrefs.hudRemaining),
        trailing: Switch(onChanged: (_) {}, value: CtPrefs.hudRemaining.value),
      ),
      tvs.SettingsTile(
        title: 'Буфер',
        leading: const Icon(Icons.downloading_rounded),
        description: _bufferHint,
        onSelected: (_) => flip(CtPrefs.hudBuffer),
        trailing: Switch(onChanged: (_) {}, value: CtPrefs.hudBuffer.value),
      ),
      tvs.SettingsTile(
        title: 'Размер плашки',
        leading: const Icon(Icons.format_size),
        description: ctHudSizeNames[CtPrefs.hudSize.value],
        onSelected: (context) => choose(context, 'Размер плашки', ctHudSizeNames, CtPrefs.hudSize),
      ),
      tvs.SettingsTile(
        title: 'Фон плашки',
        leading: const Icon(Icons.contrast),
        description: '${ctHudBgNames[CtPrefs.hudBg.value]} — темнее лучше видно на светлом видео',
        onSelected: (context) => choose(context, 'Фон плашки', ctHudBgNames, CtPrefs.hudBg),
      ),
    ],
    tvs.SettingsTile(
      title: 'Погода',
      leading: const Icon(Icons.wb_sunny_outlined),
      description: city == null ? 'Сначала выберите город' : '$_weatherHint: ${city.name}',
      onSelected: (_) => flip(CtPrefs.hudWeather),
      trailing: Switch(onChanged: (_) {}, value: weather),
    ),
    if (weather)
      tvs.SettingsTile(
        title: 'Город для погоды',
        leading: const Icon(Icons.location_city),
        description: city?.label ?? 'Не выбран — ОК, чтобы выбрать',
        onSelected: (context) async {
          await CtWeatherCityPage.open(context, tv: true);
          changed();
        },
      ),
  ];
}

const _bufferHint = 'Сколько видео загружено вперёд (полоска и время), качество; нет сети — красный значок';

const _prefetchHint = 'Ролик готовится заранее и запускается почти сразу: на ТВ — плитка в фокусе, '
    'во время просмотра — следующее видео';

/// Предзагрузка видео: телефон и планшет.
SettingsSection ctPrefetchSettingsSection(VoidCallback changed) {
  return SettingsSection(title: const Text('Быстрый запуск'), tiles: [
    SettingsTile.navigation(
      leading: const Icon(Icons.bolt),
      title: const Text('Предзагрузка видео'),
      description: const Text(_prefetchHint),
      value: Text(CtPrefetch.modeNames[CtPrefs.prefetch.value]),
      onPressed: (context) => SelectList.show<int>(context,
          values: [for (var i = 0; i < CtPrefetch.modeNames.length; i++) i],
          value: CtPrefs.prefetch.value,
          itemBuilder: (i, selected) => Text(CtPrefetch.modeNames[i],
              style: Theme.of(context)
                  .textTheme
                  .bodyLarge
                  ?.copyWith(color: selected ? Theme.of(context).colorScheme.primary : null)),
          onSelect: (i) async {
            await CtPrefs.prefetch.set(i);
            changed();
          },
          title: 'Предзагрузка видео'),
    ),
    // только режим «YouTube напрямую» (со своим сервером качество выбирает сервер)
    if (ctDirectActive)
      SettingsTile.switchTile(
        leading: const Icon(Icons.auto_awesome_motion_outlined),
        initialValue: CtPrefs.phoneAuto.value,
        onToggle: (v) async {
          await CtPrefs.phoneAuto.set(v);
          changed();
        },
        title: const Text('Качество «Авто»'),
        description: const Text('Плеер сам понижает и повышает качество по скорости сети, без остановки. '
            'Выключено — выбранное качество; при медленной сети оно снижается, а когда скорость '
            'вернётся, появится кнопка «Вернуть»'),
      ),
    if (ctDirectActive)
      SettingsTile.switchTile(
        leading: const Icon(Icons.save_alt_rounded),
        initialValue: CtPrefs.ahead.value,
        onToggle: (v) async {
          await CtPrefs.ahead.set(v);
          changed();
        },
        title: const Text('Запас видео на диске'),
        description: const Text('Видео скачивается до 10 минут вперёд — пропадания связи в дороге незаметны. '
            'Качество подбирается по средней скорости с учётом пропаданий. Трафик тот же, запас '
            'удаляется после просмотра'),
      ),
    if (ctDirectActive)
      SettingsTile.switchTile(
        leading: const Icon(Icons.speed_rounded),
        initialValue: CtPrefs.quic.value,
        onToggle: (v) async {
          await CtPrefs.quic.set(v);
          changed();
        },
        title: const Text('Видео по HTTP/3 (QUIC)'),
        description: const Text('Устойчивее на мобильном интернете и при переходе между Wi-Fi и сотовой сетью. '
            'Работает, когда запас на диске выключен. Нужны сервисы Google; без них и при обходе '
            'блокировок — обычное соединение'),
      ),
  ]);
}

/// То же для ТВ: ОК переключает режим по кругу.
Widget ctPrefetchTvTile(VoidCallback changed) => tvs.SettingsTile(
      title: 'Предзагрузка видео',
      leading: const Icon(Icons.bolt),
      description: '${CtPrefetch.modeNames[CtPrefs.prefetch.value]}. $_prefetchHint',
      onSelected: (_) async {
        await CtPrefs.prefetch.set((CtPrefs.prefetch.value + 1) % CtPrefetch.modeNames.length);
        changed();
      },
    );
