import 'package:cloudtube/cloudtube/player_hud.dart';
import 'package:cloudtube/cloudtube/weather.dart';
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
      }
    }
    await tester.pumpWidget(const SizedBox.shrink()); // таймер анимации останавливается
  });
}
