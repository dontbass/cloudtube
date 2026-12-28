import '../globals.dart';
import '../settings/models/db/server.dart';
import 'direct.dart' show kCtDirectUrl, ctYtAccountReset;
import 'yt_account.dart';

/// Вход в аккаунт YouTube — общий для обоих режимов («YouTube напрямую» и «свой сервер»).
/// Refresh-токен хранится у записи youtube.direct (так было и раньше), поэтому вход,
/// сделанный в одном режиме, действует и в другом. Через свой сервер аккаунт даёт
/// подписки, рекомендации, историю, «Смотреть позже», плейлисты и «нравится»;
/// видео по-прежнему идёт через сервер.
abstract final class CtYtAuth {
  /// Сохранённый refresh-токен или null.
  static String? stored() {
    try {
      final a = db.getServer(kCtDirectUrl)?.authToken;
      return a != null && a.isNotEmpty ? a : null;
    } catch (_) {
      return null;
    }
  }

  static bool get signedIn => ctYtRefreshToken?.isNotEmpty ?? false;

  /// Применить сохранённый вход (запуск приложения, смена сервера).
  static void apply() => ctYtRefreshToken = stored();

  /// Сохранить вход ([refresh]) или выйти (null).
  static Future<void> save(String? refresh) async {
    final cur = db.getServer(kCtDirectUrl);
    final s = (cur ?? const Server(url: kCtDirectUrl)).copyWith(authToken: refresh, sidCookie: null);
    await db.upsertServer(s);
    ctYtRefreshToken = (refresh?.isNotEmpty ?? false) ? refresh : null;
    ctYtAccountReset();
  }
}
