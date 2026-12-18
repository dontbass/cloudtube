import '../globals.dart';
import '../utils/models/image_object.dart';
import '../videos/models/db/history_video_cache.dart';
import '../videos/models/video.dart';

const _months = [
  'января', 'февраля', 'марта', 'апреля', 'мая', 'июня',
  'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря'
];

/// «Сегодня», «Вчера», «3 декабря», «3 декабря 2025».
String ctDayLabel(DateTime d, DateTime now) {
  final day = DateTime(d.year, d.month, d.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return 'Сегодня';
  if (diff == 1) return 'Вчера';
  final s = '${d.day} ${_months[d.month - 1]}';
  return d.year == now.year ? s : '$s ${d.year}';
}

/// Заголовки дней для списка истории (новые сверху): для каждого ролика — подпись
/// дня, если с него начинается новый день, иначе null.
/// [dateOf] — когда смотрели (null — неизвестно: такой ролик идёт в текущий день списка).
/// Даты не растут вниз по списку: старые записи кэша (дата первого просмотра)
/// не дают «Сегодня» после «3 декабря».
List<String?> ctHistoryDayHeaders(List<String> ids, DateTime? Function(String id) dateOf, DateTime now) {
  final out = List<String?>.filled(ids.length, null);
  DateTime? cur;
  String? last;
  for (var i = 0; i < ids.length; i++) {
    final d = dateOf(ids[i]);
    if (d != null) cur = cur == null || d.isBefore(cur) ? d : cur;
    if (cur == null) continue;
    final l = ctDayLabel(cur, now);
    if (l != last) out[i] = l;
    last = l;
  }
  return out;
}

/// Отметить просмотр сейчас: дата для разбивки истории по дням.
Future<void> ctTouchHistory(Video v) async {
  try {
    final c = db.getHistoryVideoByVideoId(v.videoId) ??
        HistoryVideoCache(v.videoId, v.title ?? '', v.author,
            ImageObject.getBestThumbnail(v.videoThumbnails)?.url ?? '');
    c.watched = DateTime.now();
    await db.upsertHistoryVideo(c);
  } catch (_) {}
}
