import 'package:cloudtube/cloudtube/audio_tracks.dart';
import 'package:flutter_test/flutter_test.dart';

const master = '''#EXTM3U
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MEDIA:URI="https://m/a/en-dub.m3u8",TYPE=AUDIO,GROUP-ID="234",LANGUAGE="en",NAME="English (auto-dubbed)",DEFAULT=YES,AUTOSELECT=YES,YT-EXT-AUDIO-CONTENT-ID="en.3",YT-EXT-XTAGS="acont=dubbed-auto:lang=en"
#EXT-X-MEDIA:URI="https://m/a/es-orig.m3u8",TYPE=AUDIO,GROUP-ID="234",LANGUAGE="es",NAME="Spanish original",DEFAULT=NO,AUTOSELECT=NO,YT-EXT-AUDIO-CONTENT-ID="es.4",YT-EXT-XTAGS="acont=original:lang=es"
#EXT-X-STREAM-INF:BANDWIDTH=1000000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=1280x720,AUDIO="234"
https://m/v/720.m3u8
''';

void main() {
  test('HLS: по умолчанию оригинал, не автодубляж', () {
    final t = CtAudio.fromHls('vid1', master);
    expect(t.length, 2);
    expect(CtAudio.pick('vid1', t)!.id, 'es.4');
    final f = CtAudio.filterHls('vid1', master);
    expect(f.contains('es-orig.m3u8'), isTrue);
    expect(f.contains('en-dub.m3u8'), isFalse);
    expect(f.contains('https://m/v/720.m3u8'), isTrue);
    expect(RegExp('es-orig.*DEFAULT=YES').hasMatch(f), isTrue);
  });

  test('DASH: только звук оригинальной дорожки', () {
    final formats = [
      {'itag': 140, 'mimeType': 'audio/mp4; codecs="mp4a.40.2"', 'audioTrack': {'id': 'en.3', 'displayName': 'English (dubbed-auto)', 'audioIsDefault': true}},
      {'itag': 140, 'mimeType': 'audio/mp4; codecs="mp4a.40.2"', 'audioTrack': {'id': 'es.4', 'displayName': 'Spanish original', 'audioIsDefault': false}},
    ];
    final kept = CtAudio.filterFormats('vid2', formats);
    expect(kept.length, 1);
    expect((kept.first['audioTrack'] as Map)['id'], 'es.4');
  });

  test('одна дорожка — без изменений', () {
    const one = '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=640x360\nhttps://m/v/360.m3u8\n';
    expect(CtAudio.filterHls('vid3', one), one);
    expect(CtAudio.tracks('vid3'), isEmpty);
  });

  test('DASH с одной дорожкой не затирает дорожки из HLS (автодубляж)', () async {
    final t = CtAudio.fromHls('vid4', master);
    expect(t.length, 2);
    final dashOne = [
      {'itag': 140, 'mimeType': 'audio/mp4; codecs="mp4a.40.2"'},
    ];
    expect(CtAudio.formatTrackCount(dashOne), 1);
    CtAudio.filterFormats('vid4', dashOne);
    expect(CtAudio.tracks('vid4').length, 2);
    // по умолчанию оригинал — DASH годится
    expect(CtAudio.needsHls('vid4'), isFalse);
  });

  test('подписи дорожек по-русски', () {
    expect(const CtAudioTrack('ru.0', 'Русский - dubbed', 'ru').label, 'Русский (дубляж)');
    expect(const CtAudioTrack('en.4', 'English - original', 'en', original: true).label, 'English — оригинал');
    expect(const CtAudioTrack('es.3', 'Español (dubbed-auto)', 'es', autoDub: true).label, 'Español (автодубляж)');
  });

  test('стабильная громкость: DRC-звук по настройке, иначе обычный', () {
    final plain = {'mimeType': 'audio/mp4', 'itag': '140', 'url': 'https://g/?xtags=lang%3Den'};
    final drc = {'mimeType': 'audio/mp4', 'itag': '140', 'isDrc': true, 'url': 'https://g/?xtags=drc%3D1'};
    final drcByUrl = {'mimeType': 'audio/webm', 'itag': '251', 'url': 'https://g/?xtags=drc%3D1%3Alang%3Den'};
    expect(CtAudio.isDrc(drc), isTrue);
    expect(CtAudio.isDrc(drcByUrl), isTrue);
    expect(CtAudio.isDrc(plain), isFalse);
    CtAudio.testStableVolume = false;
    expect(CtAudio.preferDrc([plain, drc]), [plain]);
    CtAudio.testStableVolume = true;
    expect(CtAudio.preferDrc([plain, drc]), [drc]);
    expect(CtAudio.preferDrc([plain]), [plain]); // у ролика нет DRC — обычный звук
    CtAudio.testStableVolume = null;
  });
}
