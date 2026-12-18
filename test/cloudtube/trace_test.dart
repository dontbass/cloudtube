import 'dart:convert';

import 'package:cloudtube/cloudtube/trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('журнал в QR: страницы не больше предела, свежие события на первой, порядок внутри страниц сохранён', () {
    final lines = [for (var i = 0; i < 120; i++) '12:00:${i.toString().padLeft(2, '0')}.000 плеер: событие №$i']
      ..add('x' * 3000);
    final pages = ctTracePages(lines, 'CloudTube тест');
    expect(pages.length, greaterThan(1));
    for (final p in pages) {
      expect(utf8.encode(p).length, lessThanOrEqualTo(900));
    }
    expect(pages.first, startsWith('CloudTube тест · стр. 1/${pages.length}'));
    expect(pages.first, contains('xxx'));
    expect(pages.last, contains('событие №0\n'));
    final p1 = pages[1].split('\n').skip(1).toList();
    expect(p1.first.compareTo(p1.last) < 0, true);
  });
}
