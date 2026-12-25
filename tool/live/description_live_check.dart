import 'dart:convert';

import 'package:cloudtube/cloudtube/yt_account.dart';
import 'package:cloudtube/cloudtube/yt_fast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// Живая проверка описания: тот же код, что в приложении, на настоящем ролике.
/// Запуск: flutter test tool/live/description_live_check.dart
void main() {
  test('описание ролика: next ТВ (как SmartTube) и next WEB', () async {
    // ролик из жалобы: ищем по названию
    final r = await http.post(Uri.parse('https://www.youtube.com/youtubei/v1/search?prettyPrint=false'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'context': {
            'client': {'clientName': 'WEB', 'clientVersion': '2.20251110.01.00', 'hl': 'ru', 'gl': 'RU'}
          },
          'query': 'ILYA STREKAL Вложил в старый форд 700.000руб. Вот что получилось',
        }));
    final m = RegExp(r'"videoId":"([\w-]{11})"').firstMatch(r.body);
    expect(m, isNotNull, reason: 'поиск ${r.statusCode}');
    final id = m!.group(1)!;
    print('ролик: $id');

    final visitor = await CtYtFast.visitorData();
    print('visitorData: ${visitor != null}');

    final tv = await CtYtAccount.innertubeTv('next', {'videoId': id}, visitor: visitor);
    final dTv = ctDescriptionFromNext(tv);
    print('next ТВ: ключи ${tv.keys.toList()}');
    print('next ТВ: описание ${dTv.length} симв.\n---\n${dTv.length > 700 ? dTv.substring(0, 700) : dTv}\n---');

    final web = await CtYtFast.next(id);
    final dWeb = ctDescriptionFromNext(web);
    print('next WEB: описание ${dWeb.length} симв.\n---\n${dWeb.length > 700 ? dWeb.substring(0, 700) : dWeb}\n---');

    final urls = RegExp(r'https?://\S+').allMatches(dTv.isNotEmpty ? dTv : dWeb).map((e) => e.group(0)).toList();
    print('ссылки: $urls');
    expect(dTv.isNotEmpty || dWeb.isNotEmpty, isTrue);
    expect(urls.any((u) => u!.endsWith('...') || u.endsWith('…')), isFalse, reason: 'обрезанные ссылки');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
