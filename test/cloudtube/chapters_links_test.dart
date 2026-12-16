import 'package:cloudtube/cloudtube/chapters.dart';
import 'package:cloudtube/cloudtube/links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('главы из описания', () {
    test('обычный список: время в начале строки, разные разделители', () {
      final c = ctParseChapters('''Вебинар 1С:EDI.

0:00 Вступление
02:15 - Что такое EDI
10:30 — Подключение к сетям
1:02:05 Ответы на вопросы

Подписывайтесь!''', length: const Duration(hours: 1, minutes: 20));
      expect(c.map((e) => e.start.inSeconds), [0, 135, 630, 3725]);
      expect(c.map((e) => e.title), ['Вступление', 'Что такое EDI', 'Подключение к сетям', 'Ответы на вопросы']);
    });

    test('время в конце строки и в скобках', () {
      final c = ctParseChapters('Intro (0:00)\nPart one - 1:30\nPart two [5:00]\n');
      expect(c.map((e) => e.start.inSeconds), [0, 90, 300]);
      expect(c.map((e) => e.title), ['Intro', 'Part one', 'Part two']);
    });

    test('HTML-описание (Invidious descriptionHtml)', () {
      final c = ctParseChapters(
          '<a href="#" data-onclick="jump_to_time" data-jump-time="0">0:00</a> Старт<br><a>1:00</a> Середина<br><a>2:00</a> Финал &amp; итоги');
      expect(c.map((e) => e.title), ['Старт', 'Середина', 'Финал & итоги']);
    });

    test('не главы: нет 0:00, меньше трёх, слишком коротко, за пределами ролика', () {
      expect(ctParseChapters('1:00 a\n2:00 b\n3:00 c'), isEmpty);
      expect(ctParseChapters('0:00 a\n2:00 b'), isEmpty);
      expect(ctParseChapters('0:00 a\n0:05 b\n2:00 c'), isEmpty);
      expect(ctParseChapters('0:00 a\n1:00 b\n9:00 c', length: const Duration(minutes: 5)), isEmpty);
      expect(ctParseChapters('Просто текст без времени'), isEmpty);
      expect(ctParseChapters(null), isEmpty);
    });

    test('второй список ниже (время пошло назад) не ломает первый', () {
      final c = ctParseChapters('0:00 a\n1:00 b\n2:00 c\n\nТаймкоды комментариев:\n0:30 x\n');
      expect(c.map((e) => e.title), ['a', 'b', 'c']);
    });

    test('текущая и следующая глава', () {
      final c = ctParseChapters('0:00 a\n1:00 b\n2:00 c');
      expect(ctChapterAt(c, const Duration(seconds: 70))!.title, 'b');
      expect(ctNextChapter(c, const Duration(seconds: 70))!.title, 'c');
      expect(ctNextChapter(c, const Duration(seconds: 59, milliseconds: 500))!.title, 'c'); // почти на границе — не в «b»
      expect(ctNextChapter(c, const Duration(minutes: 3)), isNull);
      expect(ctChapterTime(const Duration(hours: 1, minutes: 2, seconds: 5)), '1:02:05');
    });
  });

  group('ссылки на ролики', () {
    const id = 'dQw4w9WgXcQ';
    for (final l in [
      'https://www.youtube.com/watch?v=$id',
      'https://m.youtube.com/watch?v=$id&t=42s',
      'https://music.youtube.com/watch?v=$id&list=RD',
      'https://youtu.be/$id?si=abc',
      'https://youtube.com/shorts/$id',
      'https://www.youtube.com/live/$id?feature=share',
      'https://www.youtube-nocookie.com/embed/$id',
      'vnd.youtube:$id',
      'vnd.youtube://$id',
      'vnd.youtube:$id?t=10',
      'vnd.youtube://www.youtube.com/watch?v=$id',
      'Посмотри это видео https://youtu.be/$id крутое',
    ]) {
      test(l, () => expect(ctVideoIdFromLink(l), id));
    }
    for (final l in [
      'https://www.youtube.com/@channel',
      'https://www.youtube.com/watch?v=short',
      'https://example.com/watch?v=$id',
      'просто текст',
    ]) {
      test('не ролик: $l', () => expect(ctVideoIdFromLink(l), isNull));
    }
  });
}
