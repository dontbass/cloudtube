import 'package:cloudtube/cloudtube/player_hud.dart';
import 'dart:convert';

import 'package:cloudtube/cloudtube/pause_saver.dart';
import 'package:cloudtube/cloudtube/prefs.dart';
import 'package:cloudtube/cloudtube/weather.dart';
import 'package:cloudtube/cloudtube/weather_icon.dart';
import 'package:cloudtube/globals.dart';
import 'package:cloudtube/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('коды погоды WMO → значок', () {
    expect(ctSkyFromWmo(0), CtSky.clear);
    expect(ctSkyFromWmo(1), CtSky.clear);
    expect(ctSkyFromWmo(2), CtSky.partly);
    expect(ctSkyFromWmo(3), CtSky.cloudy);
    expect(ctSkyFromWmo(45), CtSky.fog);
    expect(ctSkyFromWmo(53), CtSky.drizzle);
    expect(ctSkyFromWmo(56), CtSky.sleet);
    expect(ctSkyFromWmo(63), CtSky.rain);
    expect(ctSkyFromWmo(67), CtSky.sleet);
    expect(ctSkyFromWmo(75), CtSky.snow);
    expect(ctSkyFromWmo(81), CtSky.rain);
    expect(ctSkyFromWmo(86), CtSky.snow);
    expect(ctSkyFromWmo(95), CtSky.thunder);
    expect(ctSkyFromWmo(99), CtSky.thunder);
  });

  test('температура: минус — типографский, без плюса', () {
    expect(CtWeatherNow(-3.4, 0, true, DateTime.now()).tempText, '\u22123°');
    expect(CtWeatherNow(-0.4, 0, true, DateTime.now()).tempText, '0°');
    expect(CtWeatherNow(12.6, 0, true, DateTime.now()).tempText, '13°');
  });

  test('город: сохранение и разбор, испорченное значение — null', () {
    const c = CtCity('Воронеж', 'Воронеж, Воронежская область, Россия', 51.672, 39.1843);
    final back = CtCity.tryParse('{"name":"Воронеж","label":"Воронеж, Россия","lat":51.672,"lon":39.1843}');
    expect(back?.name, 'Воронеж');
    expect(back?.key, c.key);
    expect(CtCity.tryParse(''), isNull);
    expect(CtCity.tryParse('мусор'), isNull);
    expect(CtCity.tryParse('{"name":"x","lat":200,"lon":0}'), isNull);
  });

  test('сколько осталось', () {
    expect(ctHudLeft(754), '\u221212:34');
    expect(ctHudLeft(59), '\u22120:59');
    expect(ctHudLeft(3735), '\u22121:02:15');
  });

  testWidgets('значки погоды рисуются без ошибок (день и ночь, с анимацией)', (tester) async {
    for (final sky in CtSky.values) {
      for (final day in [true, false]) {
        await tester.pumpWidget(Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: CtWeatherIcon(sky: sky, day: day, size: 32)),
        ));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
        // всплеск при смене погоды
        await tester.pumpWidget(Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: CtWeatherIcon(sky: sky, day: day, size: 32, pulse: 0.5)),
        ));
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink()); // таймер анимации останавливается
  });

  test('прогноз из ответа Open-Meteo, дни с пропусками отбрасываются', () {
    final days = CtWeather.parseDaily({
      'time': ['2026-12-23', '2026-12-24', '2026-12-25', '2026-12-26'],
      'weather_code': [3, 71, null, 0],
      'temperature_2m_max': [-1.2, -3.0, 0.0, 2.5],
      'temperature_2m_min': [-6.0, -9.4, -4.0, -1.0],
    });
    expect(days.length, 3);
    expect(days[1].date, DateTime(2026, 12, 24));
    expect(days[1].sky, CtSky.snow);
    expect(days[2].max, 2.5);
    expect(CtWeather.parseDaily(null), isEmpty);
    expect(CtWeather.parseDaily({'time': 'x'}), isEmpty);
    final back = CtDay.tryParse(jsonDecode(jsonEncode(days[1].toJson())));
    expect(back?.date, DateTime(2026, 12, 24));
    expect(back?.min, -9.4);
  });

  test('описание погоды и подписи дат', () {
    expect(ctSkyText(0), 'Ясно');
    expect(ctSkyText(73), 'Снег');
    expect(ctSkyText(1234), 'Облачно');
    expect(ctDateText(DateTime(2026, 12, 23)), 'среда, 23 декабря');
    final now = DateTime(2026, 12, 23, 22, 10);
    expect(ctForecastTitle(DateTime(2026, 12, 24), now), 'Завтра, четверг 24 декабря');
    expect(ctForecastTitle(DateTime(2026, 12, 26), now), 'Суббота, 26 декабря');
    expect(ctForecastTitle(DateTime(2027, 1, 1), now), 'Пятница, 1 января');
  });

  group('заставка на паузе', () {
    setUp(() async {
      db = await SembastSqfDb.createInMemory();
    });
    tearDown(() async => db.close());

    testWidgets('часы, погода сейчас и перелистывание прогноза', (tester) async {
      await tester.binding.setSurfaceSize(const Size(960, 540));
      final n = DateTime.now();
      final d0 = DateTime(n.year, n.month, n.day);
      const city = CtCity('Воронеж', 'Воронеж, Россия', 51.672, 39.184);
      await tester.runAsync(() async {
        await CtPrefs.hudWeather.set(true);
        await CtPrefs.weatherCity.set(jsonEncode(city.toJson()));
        // свежий ответ в запасе — сеть в тесте не нужна
        await CtPrefs.weatherCache.set(jsonEncode({
          'k': city.key,
          't': -3.4,
          'c': 3,
          'd': true,
          'at': n.millisecondsSinceEpoch,
          'days': [
            for (var i = 0; i < 4; i++) CtDay(d0.add(Duration(days: i)), i == 1 ? 71 : 3, -1.0 - i, -6.0 - i).toJson()
          ],
        }));
      });
      await tester.pumpWidget(const MaterialApp(home: Scaffold(backgroundColor: Colors.black, body: CtPauseSaver())));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Сейчас · Воронеж'), findsOneWidget);
      expect(find.text('\u22123°'), findsOneWidget);
      expect(find.text('Пасмурно'), findsOneWidget);
      expect(find.textContaining('днём'), findsOneWidget);

      await tester.pump(const Duration(seconds: 8));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('Завтра,'), findsOneWidget);
      expect(find.text('Небольшой снег'), findsOneWidget);

      // после всех дней прогноза — снова погода сейчас
      await tester.pump(const Duration(seconds: 24));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Сейчас · Воронеж'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.binding.setSurfaceSize(null);
    });
  });
}
