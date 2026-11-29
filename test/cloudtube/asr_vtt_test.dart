import 'package:cloudtube/cloudtube/asr_vtt.dart';
import 'package:cloudtube/cloudtube/updater.dart';
import 'package:flutter_test/flutter_test.dart';

const asr = '''WEBVTT
Kind: captions
Language: en

00:00:00.160 --> 00:00:02.270 align:start position:0%
 
hello<00:00:00.480><c> world</c>

00:00:02.270 --> 00:00:02.280 align:start position:0%
hello world
 

00:00:02.280 --> 00:00:04.990 align:start position:0%
hello world
this<00:00:02.600><c> is</c><00:00:02.900><c> a</c><00:00:03.100><c> test</c>
''';

void main() {
  test('автоматические субтитры: без повторов и служебных реплик', () {
    final out = ctCleanAsrVtt(asr);
    expect(out, '''WEBVTT

00:00:00.160 --> 00:00:02.270
hello world

00:00:02.280 --> 00:00:04.990
this is a test

''');
  });

  test('обычные субтитры не трогаем (и с цветовыми тегами)', () {
    const manual = 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nПривет\nмир\n';
    expect(ctCleanAsrVtt(manual), manual);
    const colored = 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n<c.colorE5E5E5>Привет</c>\nмир\n';
    expect(ctCleanAsrVtt(colored), colored);
  });

  test('Windows: постоянное имя без хвостов старых обновлений', () {
    expect(ctWinCanonicalName('CloudTube.exe'), 'CloudTube.exe');
    expect(ctWinCanonicalName('CloudTube.old.exe'), 'CloudTube.exe');
    expect(ctWinCanonicalName('CloudTube.old.old.new.exe'), 'CloudTube.exe');
    expect(ctWinCanonicalName('Мой CloudTube.OLD.exe'), 'Мой CloudTube.exe');
  });
}
