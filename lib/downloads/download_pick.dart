import 'package:cloudtube/videos/models/adaptive_format.dart';

/// Выбор потоков для загрузки на Android (видео + звук склеиваются MediaMuxer без перекодирования).
///
/// Видео — VP9 в WebM (к нему звук Opus/WebM) или H.264 в MP4 (к нему звук AAC/MP4). У многих
/// роликов VP9 у YouTube есть лишь до 360p или нет вовсе — высокие качества только в H.264;
/// раньше брали один VP9, и загрузка молча выходила в 360p (или предлагался «только звук»).
/// AV1 не берём: его склейку поддерживают не все версии Android.

int ctFmtHeight(AdaptiveFormat f) =>
    int.tryParse(RegExp(r'(\d+)p').firstMatch(f.qualityLabel ?? f.resolution ?? '')?.group(1) ?? '') ?? 0;

bool _vp9(AdaptiveFormat f) => f.type.contains('video/webm');
bool _avc(AdaptiveFormat f) => f.type.contains('video/mp4') && f.type.contains('avc1');
bool _hdr(AdaptiveFormat f) => (f.qualityLabel ?? '').contains('HDR');
int _num(String? s) => int.tryParse(s ?? '') ?? 0;

/// Дорожка оригинала (у роликов с дубляжом их несколько с одним itag) — иначе любая.
bool _originalTrack(AdaptiveFormat f) {
  final t = f.audioTrack;
  if (t == null) return true;
  if (t['audioIsDefault'] == true || t['isDefault'] == true) return true;
  return RegExp(r'original|оригинал', caseSensitive: false).hasMatch('${t['displayName'] ?? ''}');
}

/// Звук со сжатым диапазоном (DRC, «стабильная громкость»): признак в адресе (xtags=…drc=1…).
bool _drc(AdaptiveFormat f) {
  try {
    return Uri.decodeComponent(Uri.parse(f.url).queryParameters['xtags'] ?? '').contains('drc=1');
  } catch (_) {
    return false;
  }
}

/// Лучший звук для контейнера: оригинальная дорожка, обычный звук (не DRC — в файл кладём как
/// у автора), затем наибольший битрейт.
AdaptiveFormat? ctBestAudio(List<AdaptiveFormat> formats, {required bool mp4}) {
  final l = formats.where((f) => f.url.isNotEmpty && f.type.contains(mp4 ? 'audio/mp4' : 'audio/webm')).toList()
    ..sort((a, b) {
      final o = (_originalTrack(b) ? 1 : 0) - (_originalTrack(a) ? 1 : 0);
      if (o != 0) return o;
      final d = (_drc(a) ? 1 : 0) - (_drc(b) ? 1 : 0);
      return d != 0 ? d : _num(b.bitrate).compareTo(_num(a.bitrate));
    });
  return l.firstOrNull;
}

typedef CtDlPick = ({AdaptiveFormat video, AdaptiveFormat audio, bool mp4});

/// Видео не выше [want] (наибольшее из подходящих; если ниже нет ничего — наименьшее).
/// На одной высоте: VP9 раньше H.264, без HDR раньше HDR, затем больший битрейт.
CtDlPick? ctPickDownload(List<AdaptiveFormat> formats, int want) {
  final opus = ctBestAudio(formats, mp4: false);
  final aac = ctBestAudio(formats, mp4: true);
  final c = formats
      .where((f) => f.url.isNotEmpty && ctFmtHeight(f) > 0 && ((_vp9(f) && opus != null) || (_avc(f) && aac != null)))
      .toList();
  if (c.isEmpty) return null;
  int rank(AdaptiveFormat a, AdaptiveFormat b) {
    if (ctFmtHeight(a) != ctFmtHeight(b)) return ctFmtHeight(b).compareTo(ctFmtHeight(a));
    if (_vp9(a) != _vp9(b)) return _vp9(a) ? -1 : 1;
    if (_hdr(a) != _hdr(b)) return _hdr(a) ? 1 : -1;
    return _num(b.bitrate).compareTo(_num(a.bitrate));
  }

  c.sort(rank);
  final v = c.where((f) => ctFmtHeight(f) <= want).firstOrNull ??
      (c.where((f) => ctFmtHeight(f) == ctFmtHeight(c.last)).toList()..sort(rank)).first;
  final mp4 = !_vp9(v);
  return (video: v, audio: mp4 ? aac! : opus!, mp4: mp4);
}

/// Высоты, которые можно скачать, — от большей к меньшей.
List<int> ctDownloadHeights(List<AdaptiveFormat> formats) {
  final opus = ctBestAudio(formats, mp4: false);
  final aac = ctBestAudio(formats, mp4: true);
  return {
    for (final f in formats)
      if (f.url.isNotEmpty && ctFmtHeight(f) > 0 && ((_vp9(f) && opus != null) || (_avc(f) && aac != null)))
        ctFmtHeight(f)
  }.toList()
    ..sort((a, b) => b.compareTo(a));
}
