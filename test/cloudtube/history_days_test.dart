import 'package:cloudtube/cloudtube/history_days.dart';
import 'package:cloudtube/cloudtube/tv_pins.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 18, 14);

  test('подписи дней', () {
    expect(ctDayLabel(DateTime(2026, 12, 18, 1), now), 'Сегодня');
    expect(ctDayLabel(DateTime(2026, 12, 17, 23), now), 'Вчера');
    expect(ctDayLabel(DateTime(2026, 12, 3), now), '3 декабря');
    expect(ctDayLabel(DateTime(2025, 5, 9), now), '9 мая 2025');
  });

  test('заголовки истории: новый день — заголовок, неизвестные даты и «скачки вверх» не ломают порядок', () {
    final dates = {
      'a': DateTime(2026, 12, 18, 10),
      'b': null,
      'c': DateTime(2026, 12, 17, 9),
      'd': DateTime(2026, 12, 18, 12), // новее, чем выше — считаем тем же днём, что выше
      'e': DateTime(2026, 12, 3),
    };
    final h = ctHistoryDayHeaders(dates.keys.toList(), (id) => dates[id], now);
    expect(h, ['Сегодня', null, 'Вчера', null, '3 декабря']);
    // без дат вверху заголовок появляется с первой известной
    expect(ctHistoryDayHeaders(['x', 'a'], (id) => dates[id], now), [null, 'Сегодня']);
  });

  test('закреплённые: разбор, дубли и мусор отбрасываются, не больше max', () {
    final pins = CtTvPins.decode(
        '[{"t":"c","id":"UC1","n":"Канал"},{"t":"c","id":"UC1","n":"дубль"},{"t":"x","id":"1"},5,{"t":"p","id":"PL2"}]');
    expect(pins.map((p) => '${p.type}:${p.id}:${p.name}'), ['c:UC1:Канал', 'p:PL2:PL2']);
    expect(CtTvPins.decode('не json'), isEmpty);
    final many = CtTvPins.encode([for (var i = 0; i < 20; i++) CtTvPin('c', 'id$i', 'n$i')]);
    expect(CtTvPins.decode(many).length, CtTvPins.max);
  });
}
