// ignore_for_file: implementation_imports
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:youtube_explode_dart/src/reverse_engineering/pages/channel_upload_page.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

Map<String, dynamic> lockup(String id, String title) => {
      'richItemRenderer': {
        'content': {
          'lockupViewModel': {
            'contentId': id,
            'contentType': 'LOCKUP_CONTENT_TYPE_VIDEO',
            'contentImage': {
              'thumbnailViewModel': {
                'image': {
                  'sources': [
                    {'url': 'https://i.ytimg.com/vi/$id/hqdefault.jpg'}
                  ]
                },
                'overlays': [
                  {
                    'thumbnailOverlayBadgeViewModel': {
                      'thumbnailBadges': [
                        {
                          'thumbnailBadgeViewModel': {'text': '12:34'}
                        }
                      ]
                    }
                  }
                ]
              }
            },
            'metadata': {
              'lockupMetadataViewModel': {
                'title': {'content': title},
                'metadata': {
                  'contentMetadataViewModel': {
                    'metadataRows': [
                      {
                        'metadataParts': [
                          {
                            'text': {'content': '1.2K views'}
                          },
                          {
                            'text': {'content': '2 days ago'}
                          }
                        ]
                      }
                    ]
                  }
                }
              }
            },
            'rendererContext': {
              'commandContext': {
                'onTap': {
                  'innertubeCommand': {
                    'watchEndpoint': {'videoId': id}
                  }
                }
              }
            }
          }
        }
      }
    };

void main() {
  test('загрузки канала в новом формате lockupViewModel: название, длительность, дата', () {
    final data = {
      'contents': {
        'twoColumnBrowseResultsRenderer': {
          'tabs': [
            {
              'tabRenderer': {
                'selected': true,
                'content': {
                  'richGridRenderer': {
                    'contents': [lockup('dQw4w9WgXcQ', 'Название ролика')]
                  }
                }
              }
            }
          ]
        }
      }
    };
    final html = '<html><body><script>var ytInitialData = ${jsonEncode(data)};</script></body></html>';
    final page = ChannelUploadPage.parse(html, 'UC1', VideoType.normal);
    expect(page.uploads, hasLength(1));
    final v = page.uploads.first;
    expect(v.videoId.value, 'dQw4w9WgXcQ');
    expect(v.videoTitle, 'Название ролика');
    expect(v.videoDuration, const Duration(minutes: 12, seconds: 34));
    expect(v.videoUploadDate, '2 days ago');
  });
}
