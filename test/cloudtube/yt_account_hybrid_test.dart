import 'dart:convert';

import 'package:cloudtube/cloudtube/direct.dart';
import 'package:cloudtube/cloudtube/yt_account.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Плитка ролика, как её присылает YouTube для ТВ.
Map<String, dynamic> videoTile(String id) => {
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
      }
    };

/// Плитка плейлиста из библиотеки аккаунта.
Map<String, dynamic> playlistTile(String id, String title, String count) => {
      'tileRenderer': {
        'contentType': 'TILE_CONTENT_TYPE_PLAYLIST',
        'onSelectCommand': {
          'browseEndpoint': {'browseId': 'VL$id'}
        },
        'metadata': {
          'tileMetadataRenderer': {
            'title': {'simpleText': title},
            'lines': [
              {
                'lineRenderer': {
                  'items': [
                    {
                      'lineItemRenderer': {
                        'text': {'simpleText': count}
                      }
                    }
                  ]
                }
              }
            ],
          }
        },
        'header': {
          'tileHeaderRenderer': {
            'thumbnail': {
              'thumbnails': [
                {'url': 'https://i.ytimg.com/pl/$id.jpg', 'width': 320, 'height': 180}
              ]
            }
          }
        },
      }
    };

/// Ответ JSON в UTF-8 (в нём кириллица).
http.Response js(Object o) =>
    http.Response.bytes(utf8.encode(jsonEncode(o)), 200, headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  final calls = <(String, Map<String, dynamic>)>[];
  var innerCalls = 0;

  setUp(() {
    calls.clear();
    innerCalls = 0;
    CtYtAccount.client = MockClient((r) async {
      final u = r.url.toString();
      if (u == 'https://www.youtube.com/tv') {
        return http.Response('<script id="base-js" src="/s/tv/base.js"></script>', 200);
      }
      if (u.endsWith('/s/tv/base.js')) {
        return http.Response('a={clientId:"123-abc.apps.googleusercontent.com",\nb:"secret42"}', 200);
      }
      if (u.contains('/o/oauth2/token')) {
        return js({'access_token': 'acc', 'expires_in': 3600});
      }
      final ep = r.url.path.replaceFirst('/youtubei/v1/', '');
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      calls.add((ep, body));
      if (ep == 'browse') {
        final id = body['browseId'];
        if (id == 'FEplaylist_aggregation') {
          return js({
                'contents': [
                  playlistTile('PLabc', 'Музыка', '12 видео'),
                  playlistTile('LL', 'Понравившиеся', '3 видео'),
                ]
              });
        }
        if (id == 'VLLL') {
          return js({'contents': [videoTile('vid00000001'), videoTile('vid00000002')]});
        }
        if (id == 'VLPLabc') {
          return js({'contents': [videoTile('vid00000003')]});
        }
        return js({'contents': []});
      }
      if (ep == 'playlist/create') return js({'playlistId': 'PLnew'});
      return http.Response('{}', 200);
    });
  });

  CtHttpClient app() => CtHttpClient(MockClient((r) async {
        innerCalls++;
        return http.Response('[]', 200);
      }));

  test('плитка плейлиста: id, название, число роликов, обложка', () {
    final p = CtTvPage.parse({
      'contents': [playlistTile('PLabc', 'Музыка', '1 234 видео'), videoTile('vid00000001')]
    });
    expect(p.playlists, hasLength(1));
    expect(p.playlists.first['playlistId'], 'PLabc');
    expect(p.playlists.first['title'], 'Музыка');
    expect(p.playlists.first['videoCount'], 1234);
    expect(p.playlists.first['playlistThumbnail'], 'https://i.ytimg.com/pl/PLabc.jpg');
    expect(p.videos, hasLength(1));
  });

  test('плейлисты аккаунта: библиотека ТВ', () async {
    final pls = await CtYtAccount.playlists('refresh1');
    expect(pls.map((e) => e['playlistId']), ['PLabc', 'LL']);
  });

  group('свой сервер + вход в YouTube', () {
    setUp(() {
      ctDirectActive = false;
      ctYtRefreshToken = 'refresh1';
      ctYtAccountReset();
    });
    tearDown(() => ctYtRefreshToken = null);

    test('плейлисты — из аккаунта: «сердечко» = «Понравившиеся», затем «Смотреть позже» и свои', () async {
      final r = await app().get(Uri.parse('https://srv.example/api/v1/auth/playlists'));
      expect(r.statusCode, 200);
      expect(innerCalls, 0, reason: 'на сервер запрос не уходит');
      final list = (jsonDecode(utf8.decode(r.bodyBytes)) as List).cast<Map<String, dynamic>>();
      expect(list.map((e) => e['playlistId']), ['LL', 'WL', 'PLabc']);
      expect(list.first['title'], '❤️');
      expect((list.first['videos'] as List).map((v) => (v as Map)['videoId']), ['vid00000001', 'vid00000002']);
      expect(((list.first['videos'] as List).first as Map)['indexId'], 'vid00000001');
      expect(list.first['type'], 'invidiousPlaylist');
      expect(list[2]['videoCount'], 12);
    });

    test('один плейлист: ролики и точное число (без догрузки с сервера)', () async {
      final r = await app().get(Uri.parse('https://srv.example/api/v1/auth/playlists/PLabc'));
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      expect(j['title'], 'Музыка');
      expect((j['videos'] as List).single['videoId'], 'vid00000003');
      expect(j['videoCount'], 1);
    });

    test('«сердечко» ставит и снимает «Нравится» в аккаунте', () async {
      await app().post(Uri.parse('https://srv.example/api/v1/auth/playlists/LL/videos'),
          body: jsonEncode({'videoId': 'vid00000009'}));
      expect(calls.last.$1, 'like/like');
      expect((calls.last.$2['target'] as Map)['videoId'], 'vid00000009');
      await app().delete(Uri.parse('https://srv.example/api/v1/auth/playlists/LL/videos/vid00000009'));
      expect(calls.last.$1, 'like/removelike');
    });

    test('добавить и убрать ролик в своём плейлисте, создать плейлист', () async {
      await app().post(Uri.parse('https://srv.example/api/v1/auth/playlists/PLabc/videos'),
          body: jsonEncode({'videoId': 'vid00000005'}));
      expect(calls.last.$1, 'browse/edit_playlist');
      expect(((calls.last.$2['actions'] as List).first as Map)['addedVideoId'], 'vid00000005');
      await app().delete(Uri.parse('https://srv.example/api/v1/auth/playlists/PLabc/videos/vid00000005'));
      expect(((calls.last.$2['actions'] as List).first as Map)['removedVideoId'], 'vid00000005');
      final r = await app().post(Uri.parse('https://srv.example/api/v1/auth/playlists'),
          body: jsonEncode({'title': 'Новый', 'privacy': 'private'}));
      expect(calls.last.$1, 'playlist/create');
      expect((jsonDecode(r.body) as Map)['playlistId'], 'PLnew');
    });

    test('запрос с заголовком charset=utf-16 (так ходят каналы и видео) не падает', () async {
      final r = await app().get(Uri.parse('https://srv.example/api/v1/auth/playlists'),
          headers: {'Content-Type': 'application/json; charset=utf-16'});
      expect(r.statusCode, 200);
    });

    test('видео и остальное — по-прежнему через сервер', () async {
      await app().get(Uri.parse('https://srv.example/api/v1/videos/vid00000001'));
      expect(innerCalls, 1);
    });
  });

  test('без входа в YouTube личное — с сервера, как раньше', () async {
    ctDirectActive = false;
    ctYtRefreshToken = null;
    await app().get(Uri.parse('https://srv.example/api/v1/auth/playlists'));
    expect(innerCalls, 1);
    expect(calls, isEmpty);
  });
}
