/// Номер ролика из ссылки на YouTube (или из текста, где есть такая ссылка), иначе null.
///
/// Понимает: youtube.com/watch?v=…, youtu.be/…, /shorts/…, /live/…, /embed/…, /v/…,
/// m.youtube.com, music.youtube.com, youtube-nocookie.com, а также vnd.youtube:… —
/// так ролики открывают некоторые приложения и лаунчеры ТВ (vnd.youtube:ID, vnd.youtube://ID,
/// vnd.youtube://www.youtube.com/watch?v=ID).
String? ctVideoIdFromLink(String text) {
  final id = RegExp(r'^[A-Za-z0-9_-]{11}$');
  String? ok(String? s) => s != null && id.hasMatch(s) ? s : null;

  var t = text.trim();
  // в тексте («Посмотри: https://youtu.be/… ») — первая ссылка
  final m = RegExp(r'(vnd\.youtube:[^\s]+|https?://[^\s]+)', caseSensitive: false).firstMatch(t);
  if (m != null) t = m.group(1)!;

  if (t.toLowerCase().startsWith('vnd.youtube:')) {
    var rest = t.substring('vnd.youtube:'.length);
    while (rest.startsWith('/')) {
      rest = rest.substring(1);
    }
    // vnd.youtube://www.youtube.com/watch?v=ID — внутри обычная ссылка
    if (rest.contains('youtube.com') || rest.contains('youtu.be')) return ctVideoIdFromLink('https://$rest');
    return ok(rest.split(RegExp(r'[?&#/]')).first);
  }

  final Uri u;
  try {
    u = Uri.parse(t);
  } catch (_) {
    return null;
  }
  if (u.scheme != 'https' && u.scheme != 'http') return null;
  final host = u.host.toLowerCase().replaceFirst(RegExp(r'^(www|m|music)\.'), '');
  final seg = u.pathSegments.where((s) => s.isNotEmpty).toList();
  if (host == 'youtu.be') return ok(seg.firstOrNull);
  if (host != 'youtube.com' && host != 'youtube-nocookie.com') return null;
  if (seg.isEmpty) return null;
  if (seg.first == 'watch') return ok(u.queryParameters['v']);
  if (seg.length >= 2 && const {'shorts', 'live', 'embed', 'v', 'e'}.contains(seg.first)) return ok(seg[1]);
  return null;
}
