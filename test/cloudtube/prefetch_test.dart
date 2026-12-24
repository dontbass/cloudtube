import 'dart:async';

import 'package:cloudtube/cloudtube/prefetch.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final calls = <String>[];
  final pending = <String, Completer<Video>>{};

  setUp(() {
    CtPrefetch.reset();
    calls.clear();
    pending.clear();
    CtPrefetch.allowed = () async => true;
    CtPrefetch.fetch = (id) {
      calls.add(id);
      return (pending[id] = Completer<Video>()).future;
    };
  });

  test('подготовленный ролик отдаётся один раз', () async {
    unawaited(CtPrefetch.warm('a'));
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['a']);
    pending['a']!.complete(Video(videoId: 'a'));
    final f = CtPrefetch.take('a');
    expect(f, isNotNull);
    expect((await f!).videoId, 'a');
    expect(CtPrefetch.take('a'), isNull, reason: 'второй раз — уже из сети');
  });

  test('повторная подготовка того же ролика не делает новый запрос', () async {
    unawaited(CtPrefetch.warm('a'));
    unawaited(CtPrefetch.warm('a'));
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['a']);
    pending['a']!.complete(Video(videoId: 'a'));
  });

  test('не больше двух запросов одновременно', () async {
    unawaited(CtPrefetch.warm('a'));
    unawaited(CtPrefetch.warm('b'));
    unawaited(CtPrefetch.warm('c'));
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['a', 'b']);
    pending['a']!.complete(Video(videoId: 'a'));
    await Future<void>.delayed(Duration.zero);
    unawaited(CtPrefetch.warm('c'));
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['a', 'b', 'c']);
    pending['b']!.complete(Video(videoId: 'b'));
    pending['c']!.complete(Video(videoId: 'c'));
  });

  test('неудачная подготовка забывается', () async {
    final done = CtPrefetch.warm('a');
    await Future<void>.delayed(Duration.zero);
    pending['a']!.completeError(Exception('сеть'));
    await done;
    expect(CtPrefetch.take('a'), isNull);
  });

  test('выключено (или мобильный интернет) — ничего не запрашивается', () async {
    CtPrefetch.allowed = () async => false;
    await CtPrefetch.warm('a');
    expect(calls, isEmpty);
    expect(CtPrefetch.take('a'), isNull);
  });

  test('фокус на плитке: готовим только если задержался', () async {
    CtPrefetch.focus('a');
    CtPrefetch.focus('b'); // быстро ушли дальше
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(calls, ['b']);
    CtPrefetch.focus('c');
    CtPrefetch.unfocus('c');
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(calls, ['b'], reason: 'с плитки ушли раньше 0,7 с');
    pending['b']!.complete(Video(videoId: 'b'));
  });
}
