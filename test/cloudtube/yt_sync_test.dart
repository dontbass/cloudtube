import 'dart:async';

import 'package:cloudtube/cloudtube/yt_account.dart';
import 'package:cloudtube/cloudtube/yt_sync.dart';
import 'package:cloudtube/globals.dart';
import 'package:cloudtube/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

/// Плитка ролика, как её присылает YouTube для ТВ.
Map<String, dynamic> tile(String id, {int? watched, String duration = '10:00'}) => {
      'tileRenderer': {
        'contentType': 'TILE_CONTENT_TYPE_VIDEO',
        'contentId': id,
        'onSelectCommand': {
          'watchEndpoint': {'videoId': id}
        },
        'metadata': {
          'tileMetadataRenderer': {
            'title': {'simpleText': 'Ролик $id'},
            'lines': const [],
          }
        },
        'header': {
          'tileHeaderRenderer': {
            'thumbnailOverlays': [
              {
                'thumbnailOverlayTimeStatusRenderer': {
                  'text': {'simpleText': duration}
                }
              },
              if (watched != null)
                {
                  'thumbnailOverlayResumePlaybackRenderer': {'percentDurationWatched': watched}
                },
            ]
          }
        },
      }
    };

void main() {
  final requests = <(String, Map<String, dynamic>)>[];
  final pings = <Uri>[];
  late Map<String, dynamic> Function(String endpoint, Map<String, dynamic> body) answer;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    ctYtRefreshToken = 'refresh';
    CtYtSync.reset();
    requests.clear();
    pings.clear();
    answer = (e, b) => {};
    CtYtSync.innertube = (token, endpoint, body) async {
      requests.add((endpoint, body));
      return answer(endpoint, body);
    };
    CtYtSync.ping = (url, token) async => pings.add(url);
  });

  tearDown(() async {
    ctYtRefreshToken = null;
    await db.close();
  });

  test('процент досмотра из плитки YouTube', () {
    final p = CtTvPage.parse({
      'contents': [tile('aaaaaaaaaaa', watched: 37), tile('bbbbbbbbbbb')]
    });
    expect(p.videos[0]['ctWatched'], 37);
    expect(p.videos[1].containsKey('ctWatched'), isFalse);
  });

  test('«Продолжить просмотр»: только недосмотренное, позиции сохраняются в приложении', () async {
    answer = (e, b) => {
          'contents': [
            tile('half0000000', watched: 50),
            tile('done0000000', watched: 97),
            tile('start000000', watched: 1),
            tile('short000000', watched: 40, duration: '0:45'),
            tile('fresh000000'),
          ]
        };
    final list = await CtYtSync.continueWatching();
    expect(requests.single.$1, 'browse');
    expect(requests.single.$2['browseId'], 'FEhistory');
    expect(list.map((v) => v.videoId), ['half0000000']);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(db.getVideoProgress('half0000000'), closeTo(0.5, 0.001));
    expect(db.getVideoProgress('done0000000'), 1, reason: '90% и больше — просмотрено');
  });

  test('позиция из YouTube не затирает дальнюю позицию в приложении', () async {
    answer = (e, b) => {
          'contents': [tile('half0000000', watched: 20)]
        };
    await CtYtSync.continueWatching(force: true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(db.getVideoProgress('half0000000'), closeTo(0.2, 0.001));
    answer = (e, b) => {
          'contents': [tile('half0000000', watched: 10)]
        };
    await CtYtSync.continueWatching(force: true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(db.getVideoProgress('half0000000'), closeTo(0.2, 0.001));
  });

  test('«Смотреть позже»: список, добавить и убрать', () async {
    answer = (e, b) => {
          'contents': [tile('wl000000001'), tile('wl000000002')]
        };
    final page = await CtYtSync.watchLaterPage(1);
    expect(requests.last.$2['browseId'], 'VLWL');
    expect(page.map((v) => v.videoId), ['wl000000001', 'wl000000002']);
    expect(CtYtSync.inWatchLater('wl000000001'), isTrue);

    answer = (e, b) => {};
    expect(await CtYtSync.setWatchLater('new00000001', true), isTrue);
    expect(requests.last.$1, 'browse/edit_playlist');
    expect(requests.last.$2['playlistId'], 'WL');
    expect((requests.last.$2['actions'] as List).single, {'action': 'ACTION_ADD_VIDEO', 'addedVideoId': 'new00000001'});
    expect(CtYtSync.inWatchLater('new00000001'), isTrue);

    expect(await CtYtSync.setWatchLater('wl000000001', false), isTrue);
    expect((requests.last.$2['actions'] as List).single,
        {'action': 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID', 'removedVideoId': 'wl000000001'});
    expect(CtYtSync.inWatchLater('wl000000001'), isFalse);
  });

  test('«Смотреть позже»: ошибка YouTube — false, список не меняется', () async {
    CtYtSync.innertube = (t, e, b) async => throw 'YouTube browse/edit_playlist: 400';
    expect(await CtYtSync.setWatchLater('new00000001', true), isFalse);
    expect(CtYtSync.inWatchLater('new00000001'), isFalse);
  });

  test('без входа в YouTube ничего не запрашивается', () async {
    ctYtRefreshToken = null;
    expect(CtYtSync.enabled, isFalse);
    expect(await CtYtSync.continueWatching(), isEmpty);
    expect(await CtYtSync.setWatchLater('x0000000001', true), isFalse);
    CtYtSync.onPosition('x0000000001', 10, 600);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(requests, isEmpty);
    expect(pings, isEmpty);
  });

  test('позиция уходит в историю YouTube: начало просмотра и итог при смене ролика', () async {
    answer = (e, b) => {
          'playbackTracking': {
            'videostatsPlaybackUrl': {'baseUrl': 'https://s.youtube.com/api/stats/playback?docid=${b['videoId']}&el=leanback'},
            'videostatsWatchtimeUrl': {'baseUrl': 'https://s.youtube.com/api/stats/watchtime?docid=${b['videoId']}&el=leanback'},
          }
        };
    CtYtSync.onPosition('first000001', 0, 600);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(requests.single.$1, 'player');
    expect(pings.single.path, '/api/stats/playback');
    final cpn = pings.single.queryParameters['cpn']!;
    expect(cpn.length, 16);
    expect(pings.single.queryParameters['docid'], 'first000001', reason: 'параметры YouTube сохраняются');

    CtYtSync.onPosition('first000001', 120, 600);
    CtYtSync.onPosition('second00001', 0, 300); // перешли к другому ролику
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final w = pings.firstWhere((u) => u.path == '/api/stats/watchtime');
    expect(w.queryParameters['docid'], 'first000001');
    expect(w.queryParameters['cpn'], cpn);
    expect(w.queryParameters['cmt'], '120');
    expect(w.queryParameters['et'], '120');
    expect(w.queryParameters['st'], '0');
    expect(w.queryParameters['final'], '1');
    expect(pings.where((u) => u.path == '/api/stats/playback').length, 2, reason: 'второй ролик тоже отмечен');
  });
}
