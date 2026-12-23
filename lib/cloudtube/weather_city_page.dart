import 'package:flutter/material.dart';

import '../settings/views/tv/screens/settings.dart' as tvs;
import '../utils/views/tv/components/tv_overscan.dart';
import '../utils/views/tv/components/tv_text_field.dart';
import 'weather.dart';

/// Выбор города для погоды на плашке плеера: поиск по названию и список совпадений.
/// [tv] — управление с пульта (поле ввода открывает системную клавиатуру, ОК — выбрать).
class CtWeatherCityPage extends StatefulWidget {
  final bool tv;

  const CtWeatherCityPage({super.key, this.tv = false});

  static Future<void> open(BuildContext context, {bool tv = false}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CtWeatherCityPage(tv: tv)));

  @override
  State<CtWeatherCityPage> createState() => _CtWeatherCityPageState();
}

class _CtWeatherCityPageState extends State<CtWeatherCityPage> {
  final _text = TextEditingController();
  List<CtCity> _found = const [];
  bool _busy = false;
  String? _message;
  int _seq = 0;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    final query = q.trim();
    if (query.length < 2) {
      setState(() => _message = 'Введите хотя бы две буквы названия');
      return;
    }
    final my = ++_seq;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final r = await CtWeather.search(query);
      if (!mounted || my != _seq) return;
      setState(() {
        _found = r;
        _message = r.isEmpty ? 'Ничего не найдено. Попробуйте написать иначе' : null;
      });
    } catch (_) {
      if (!mounted || my != _seq) return;
      setState(() {
        _found = const [];
        _message = 'Не удалось связаться с сервисом погоды. Проверьте интернет и попробуйте ещё раз';
      });
    } finally {
      if (mounted && my == _seq) setState(() => _busy = false);
    }
  }

  Future<void> _pick(CtCity? c) async {
    await CtWeather.setCity(c);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final current = CtWeather.city;
    final status = _busy
        ? const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
        : (_message != null ? Padding(padding: const EdgeInsets.all(16), child: Text(_message!)) : null);
    return widget.tv ? _tvBody(context, current, status) : _phoneBody(context, current, status);
  }

  Widget _phoneBody(BuildContext context, CtCity? current, Widget? status) {
    return Scaffold(
      appBar: AppBar(title: const Text('Город для погоды')),
      body: SafeArea(
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                controller: _text,
                autofocus: current == null,
                textInputAction: TextInputAction.search,
                onSubmitted: _search,
                decoration: InputDecoration(
                  hintText: 'Название города',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: () => _search(_text.text)),
                ),
              ),
            ),
            if (current != null)
              ListTile(
                leading: const Icon(Icons.location_on),
                title: Text('Сейчас: ${current.name}'),
                subtitle: Text(current.label),
                trailing: TextButton(onPressed: () => _pick(null), child: const Text('Убрать')),
              ),
            if (status != null) status,
            for (final c in _found)
              ListTile(
                leading: const Icon(Icons.place_outlined),
                title: Text(c.name),
                subtitle: Text(c.label),
                onTap: () => _pick(c),
              ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Погода — Open-Meteo, обновляется раз в 20 минут', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tvBody(BuildContext context, CtCity? current, Widget? status) {
    return Scaffold(
      body: TvOverscan(
        child: ListView(
          children: [
            const tvs.SettingsTitle(title: 'Город для погоды'),
            TvTextField(
              controller: _text,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onSubmitted: _search,
              leading: const Padding(padding: EdgeInsets.only(right: 8), child: Icon(Icons.search)),
              decoration: const InputDecoration(label: Text('Название города — ОК, чтобы ввести')),
            ),
            if (current != null)
              tvs.SettingsTile(
                title: 'Убрать город (${current.name})',
                description: 'Погода на плашке не будет показываться',
                leading: const Icon(Icons.location_off_outlined),
                onSelected: (_) => _pick(null),
              ),
            if (status != null) status,
            for (final c in _found)
              tvs.SettingsTile(
                title: c.name,
                description: c.label,
                leading: const Icon(Icons.place_outlined),
                onSelected: (_) => _pick(c),
              ),
          ],
        ),
      ),
    );
  }
}
