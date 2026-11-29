import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'direct.dart' show ctDirectStreamHeaders, kCtIosUserAgent;
import 'download.dart' show CtCancel, CtCancelled;

/// Скачивание ролика из HLS одним файлом .ts — без внешних программ (Windows).
///
/// У клиента iOS варианты HLS до 1080p идут с видео и звуком в одном потоке (H.264 + AAC,
/// MPEG-TS): куски такого варианта, записанные подряд, — обычный файл .ts, его играет любой
/// плеер. Склейка отдельных видео и звука, как на Android (MediaMuxer), на Windows не нужна.
/// [audioOnly] — звуковая дорожка из того же плейлиста.
Future<void> ctDownloadHls(
  String masterUrl,
  String outPath, {
  int maxHeight = 1080,
  bool audioOnly = false,
  void Function(int got, int total)? onProgress,
  CtCancel? cancel,
}) async {
  final ua = ctDirectStreamHeaders(masterUrl)['User-Agent'] ?? kCtIosUserAgent;
  final headers = {'User-Agent': ua};
  Future<String> getText(String url) async {
    final r = await http.get(Uri.parse(url), headers: headers).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw 'YouTube ответил ${r.statusCode} на плейлист';
    return _utf8(r);
  }

  final master = await getText(masterUrl);
  final base = Uri.parse(masterUrl);
  final playlistUrl = audioOnly ? ctHlsAudioPlaylist(master, base) : ctHlsMuxedVariant(master, base, maxHeight);
  if (playlistUrl == null) {
    throw audioOnly ? 'В плейлисте нет звуковой дорожки' : 'Нет варианта со звуком и видео вместе';
  }
  final media = await getText(playlistUrl);
  final segs = ctHlsSegments(media, Uri.parse(playlistUrl));
  if (segs.isEmpty) throw 'В плейлисте нет кусков видео';

  final file = File(outPath);
  await file.parent.create(recursive: true);
  final out = file.openWrite();
  final client = http.Client();
  try {
    for (var i = 0; i < segs.length; i++) {
      if (cancel?.isCancelled ?? false) throw CtCancelled();
      List<int>? bytes;
      for (var attempt = 0; attempt < 4 && bytes == null; attempt++) {
        try {
          final r = await client.get(Uri.parse(segs[i]), headers: headers).timeout(const Duration(seconds: 30));
          if (r.statusCode == 200) {
            bytes = _utf8(r)Bytes;
          } else if (attempt == 3) {
            throw 'YouTube ответил ${r.statusCode} на кусок ${i + 1} из ${segs.length}';
          }
        } on CtCancelled {
          rethrow;
        } catch (e) {
          if (attempt == 3) rethrow;
          await Future.delayed(Duration(seconds: 1 + attempt));
        }
      }
      out.add(bytes!);
      onProgress?.call(i + 1, segs.length);
    }
  } catch (_) {
    await out.close();
    try {
      await file.delete();
    } catch (_) {}
    rethrow;
  } finally {
    client.close();
  }
  await out.close();
}

int _h(String l) => int.tryParse(RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(l)?.group(1) ?? '') ?? 0;
int _bw(String l) => int.tryParse(RegExp(r'[^-]BANDWIDTH=(\d+)').firstMatch(l)?.group(1) ?? '') ?? 0;

/// Лучший вариант, где видео и звук вместе (в CODECS есть mp4a), не выше [maxHeight];
/// если все выше — самый низкий из таких. null — совмещённых вариантов нет.
String? ctHlsMuxedVariant(String master, Uri base, int maxHeight) {
  final lines = master.split('\n').map((l) => l.trim()).toList();
  final muxed = <(int h, int bw, String url)>[];
  for (var i = 0; i < lines.length - 1; i++) {
    final l = lines[i];
    if (!l.startsWith('#EXT-X-STREAM-INF') || !l.contains('mp4a') || l.contains('AUDIO="')) continue;
    final u = lines[i + 1];
    if (u.isEmpty || u.startsWith('#')) continue;
    muxed.add((_h(l), _bw(l), base.resolve(u).toString()));
  }
  if (muxed.isEmpty) return null;
  muxed.sort((a, b) => a.$1 != b.$1 ? b.$1.compareTo(a.$1) : b.$2.compareTo(a.$2));
  return (muxed.where((v) => v.$1 <= maxHeight).firstOrNull ?? muxed.last).$3;
}

/// Плейлист звуковой дорожки: основная (DEFAULT=YES), иначе первая.
String? ctHlsAudioPlaylist(String master, Uri base) {
  final audio = master
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.startsWith('#EXT-X-MEDIA') && l.contains('TYPE=AUDIO') && l.contains('URI="'))
      .toList();
  if (audio.isEmpty) return null;
  final l = audio.firstWhere((l) => l.contains('DEFAULT=YES'), orElse: () => audio.first);
  return base.resolve(RegExp(r'URI="([^"]+)"').firstMatch(l)!.group(1)!).toString();
}

/// Адреса кусков плейлиста по порядку; инициализирующий кусок (#EXT-X-MAP) — первым.
List<String> ctHlsSegments(String playlist, Uri base) {
  final out = <String>[];
  for (final raw in playlist.split('\n')) {
    final l = raw.trim();
    if (l.isEmpty) continue;
    if (l.startsWith('#EXT-X-MAP')) {
      final m = RegExp(r'URI="([^"]+)"').firstMatch(l);
      if (m != null) out.add(base.resolve(m.group(1)!).toString());
    } else if (!l.startsWith('#')) {
      out.add(base.resolve(l).toString());
    }
  }
  return out;
}

/// Текст ответа в UTF-8. Пакет http без кодировки в заголовке читает текст как Latin-1 —
/// названия звуковых дорожек в плейлистах превращались в «Ð ÑƒÑ…» вместо «Русский».
String _utf8(http.Response r) => utf8.decode(r.bodyBytes, allowMalformed: true);
