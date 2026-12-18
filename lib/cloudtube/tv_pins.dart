import 'dart:convert';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';

import '../globals.dart';
import '../router.dart';
import 'prefs.dart';
import 'tv_channels.dart';

/// Канал или плейлист, закреплённый в боковом меню ТВ (как в SmartTube).
class CtTvPin {
  /// 'c' — канал, 'p' — плейлист.
  final String type;
  final String id;
  final String name;

  const CtTvPin(this.type, this.id, this.name);

  bool get isChannel => type == 'c';

  Map<String, String> toJson() => {'t': type, 'id': id, 'n': name};

  static CtTvPin? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = j['t'], id = j['id'], n = j['n'];
    if ((t != 'c' && t != 'p') || id is! String || id.isEmpty) return null;
    return CtTvPin(t as String, id, n is String && n.isNotEmpty ? n : id);
  }
}

/// Закреплённые в меню ТВ каналы и плейлисты. Хранятся в настройках —
/// значит, попадают в резервную копию.
abstract final class CtTvPins {
  /// Больше — меню перестанет помещаться на экран.
  static const max = 8;

  static final _pref = CtPrefs.tvPins;
  static final ValueNotifier<List<CtTvPin>> list = ValueNotifier(decode(_pref.value));

  static List<CtTvPin> decode(String raw) {
    if (raw.isEmpty) return const [];
    try {
      final seen = <String>{};
      return [
        for (final e in jsonDecode(raw) as List)
          if (CtTvPin.fromJson(e) case final p? when seen.add('${p.type}:${p.id}')) p
      ].take(max).toList();
    } catch (_) {
      return const [];
    }
  }

  static String encode(List<CtTvPin> pins) => jsonEncode([for (final p in pins) p.toJson()]);

  static bool isPinned(String type, String id) => list.value.any((p) => p.type == type && p.id == id);

  /// Закрепить или открепить. false — не закреплено, потому что места нет.
  static Future<bool> toggle(CtTvPin pin) async {
    final cur = list.value;
    final next = isPinned(pin.type, pin.id)
        ? cur.where((p) => !(p.type == pin.type && p.id == pin.id)).toList()
        : [...cur, pin];
    if (next.length > max) return false;
    list.value = next;
    await _pref.set(encode(next));
    return true;
  }

  static Future<void> open(BuildContext context, CtTvPin pin) async {
    final router = AutoRouter.of(context);
    if (pin.isChannel) {
      await router.push(TvChannelRoute(channelId: pin.id));
      return;
    }
    try {
      final pl = await service.getPublicPlaylists(pin.id);
      await router.push(TvPlaylistRoute(playlist: pl, canDeleteVideos: false));
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Не удалось открыть плейлист'), behavior: SnackBarBehavior.floating, width: 420));
    }
  }
}

/// Кнопка «В меню» на экране канала или плейлиста ТВ.
class CtTvPinChip extends StatelessWidget {
  final CtTvPin pin;

  const CtTvPinChip({super.key, required this.pin});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<CtTvPin>>(
      valueListenable: CtTvPins.list,
      builder: (context, _, __) {
        final on = CtTvPins.isPinned(pin.type, pin.id);
        return CtTvChip(
          icon: Icon(on ? Icons.push_pin : Icons.push_pin_outlined, size: 24),
          label: on ? 'Убрать из меню' : 'Закрепить в меню',
          onPressed: (ctx) async {
            final ok = await CtTvPins.toggle(pin);
            if (!ok && ctx.mounted) {
              ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(const SnackBar(
                  content: Text('В меню уже ${CtTvPins.max} закреплённых — уберите лишнее'),
                  behavior: SnackBarBehavior.floating,
                  width: 520));
            }
          },
        );
      },
    );
  }
}
