import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'direct.dart' show ctDirectActive;
import 'nodpi.dart';
import 'prefs.dart';

/// Сеть плеера на телефоне и планшете в режиме «YouTube напрямую» (планшет в машине,
/// мобильный интернет). Здесь — решения, которые не зависят от плеера (их проверяют тесты),
/// и связь с нативной частью (river_player: CtNet.kt).
///
/// - Терпеливый режим: больше повторов при обрывах, буфер до 2 минут вперёд и 30 с назад,
///   сторож не перезапускает поток, пока данные идут.
/// - «Авто»: в манифесте несколько качеств, плеер сам понижает и повышает их по скорости.
/// - Ручной режим: выбранное качество; при долгой подгрузке — ступенью ниже, а когда скорость
///   снова позволяет — кнопка «Вернуть …p».
abstract final class CtNetPlayer {
  static const _ch = MethodChannel('better_player_channel');

  /// Терпеливый режим: телефон или планшет (не ТВ), YouTube напрямую.
  static bool tuned({required bool tv}) => !tv && ctDirectActive;

  /// Качество «Авто» включено.
  static bool get auto => CtPrefs.phoneAuto.value;

  /// HTTP/3 через Cronet: включено в настройках и нет обхода DPI (он идёт через системный
  /// прокси, который Cronet не видит).
  static bool get quic => CtPrefs.quic.value && !CtNoDpi.active;

  static bool? _lastTuned, _lastQuic;

  /// Передать настройки нативной части (до создания плеера и перед каждым потоком).
  static Future<void> configure({required bool tuned}) async {
    final q = tuned && quic;
    if (_lastTuned == tuned && _lastQuic == q) return;
    try {
      await _ch.invokeMethod('ctNet', {'tuned': tuned, 'cronet': q});
      _lastTuned = tuned;
      _lastQuic = q;
    } catch (_) {
      // старая нативная часть или тесты — работаем по-прежнему
    }
  }

  /// Сводка из плеера: оценка скорости, текущее качество, запас буфера.
  static Future<CtNetStats?> stats() async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('ctStats');
      return m == null ? null : CtNetStats.fromMap(m);
    } catch (_) {
      return null;
    }
  }

  /// Буфер плеера в терпеливом режиме (мс): min, max, для старта, после подгрузки.
  static const buffer = (30000, 120000, 1000, 4000);
}

/// Сводка из плеера.
class CtNetStats {
  /// Оценка скорости сети, бит/с (0 — ещё не измерена).
  final int estimate;
  final int? height;
  final int? bitrate;
  final Duration ahead;
  final String transport;
  final String? cronet;

  const CtNetStats(
      {this.estimate = 0, this.height, this.bitrate, this.ahead = Duration.zero, this.transport = 'http', this.cronet});

  factory CtNetStats.fromMap(Map<String, Object?> m) => CtNetStats(
        estimate: (m['estimate'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt(),
        bitrate: (m['bitrate'] as num?)?.toInt(),
        ahead: Duration(milliseconds: (m['ahead'] as num?)?.toInt() ?? 0),
        transport: m['transport'] as String? ?? 'http',
        cronet: m['cronet'] as String?,
      );

  /// «2,4 Мбит/с»
  static String mbps(int bps) => '${(bps / 1e6).toStringAsFixed(1).replaceAll('.', ',')} Мбит/с';

  String get transportLabel => transport == 'cronet' ? 'HTTP/3' : 'HTTP';
}

/// Решения о качестве в ручном режиме. Без таймеров: время подаётся через [sample].
class CtQualityAdvisor {
  /// Во сколько раз скорость должна превышать битрейт качества, чтобы предложить его.
  static const headroom = 1.4;

  /// Сколько подряд замеров скорость должна держаться (замер раз в 2 с → 20 с).
  final int sustain;

  /// Подгрузка дольше этого при скорости ниже битрейта — понизить качество.
  final Duration lowerAfter;

  CtQualityAdvisor({this.sustain = 10, this.lowerAfter = const Duration(seconds: 8)});

  int? _candidate;
  int _count = 0;

  /// Лучшее качество выше [current] и не выше [preferred], на которое хватает [estimate]
  /// ([bitrates]: высота → битрейт, бит/с). null — повышать некуда или скорости мало.
  static int? target({
    required int current,
    required int preferred,
    required Map<int, int> bitrates,
    required int estimate,
  }) {
    if (estimate <= 0 || current >= preferred) return null;
    int? best;
    for (final e in bitrates.entries) {
      final h = e.key;
      if (h <= current || h > preferred || e.value <= 0) continue;
      if (e.value * headroom > estimate) continue;
      if (best == null || h > best) best = h;
    }
    return best;
  }

  /// Новый замер. Возвращает высоту, которую пора предложить (после [sustain] замеров подряд
  /// с тем же или лучшим кандидатом), иначе null.
  int? sample({required int current, required int preferred, required Map<int, int> bitrates, required int estimate}) {
    final t = target(current: current, preferred: preferred, bitrates: bitrates, estimate: estimate);
    if (t == null) {
      _candidate = null;
      _count = 0;
      return null;
    }
    // кандидат может колебаться — предлагаем наименьший из устойчивых
    _candidate = _candidate == null ? t : (t < _candidate! ? t : _candidate);
    _count++;
    return _count >= sustain ? _candidate : null;
  }

  void reset() {
    _candidate = null;
    _count = 0;
  }

  /// Понизить ли качество: подгрузка идёт [bufferingFor], а скорость ниже битрейта текущего
  /// качества (или ещё не измерена, но подгрузка очень долгая).
  bool shouldLower({required Duration bufferingFor, required int estimate, required int? currentBitrate}) {
    if (bufferingFor < lowerAfter) return false;
    if (estimate <= 0 || currentBitrate == null || currentBitrate <= 0) return bufferingFor >= lowerAfter * 2;
    return estimate < currentBitrate * 1.1;
  }
}

/// Плашка поверх видео: «Медленная сеть — 480p» или кнопка «Вернуть 1080p».
class CtQualityNote {
  final String text;

  /// Высота, которую предлагается вернуть (null — просто сообщение).
  final int? raiseTo;

  const CtQualityNote(this.text, {this.raiseTo});
}

final ctQualityNote = ValueNotifier<CtQualityNote?>(null);
Timer? _noteHide;

void ctShowQualityNote(CtQualityNote note, {Duration? hideAfter}) {
  ctQualityNote.value = note;
  _noteHide?.cancel();
  final d = hideAfter ?? (note.raiseTo == null ? const Duration(seconds: 4) : const Duration(seconds: 25));
  _noteHide = Timer(d, () {
    if (identical(ctQualityNote.value, note)) ctQualityNote.value = null;
  });
}

void ctHideQualityNote() {
  _noteHide?.cancel();
  ctQualityNote.value = null;
}

/// Плашка внизу справа поверх видео (телефон и планшет). Кнопку удобно нажать и в машине.
class CtQualityBanner extends StatelessWidget {
  final void Function(int height) onRaise;

  const CtQualityBanner({super.key, required this.onRaise});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CtQualityNote?>(
      valueListenable: ctQualityNote,
      builder: (context, note, _) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        child: note == null
            ? const SizedBox.shrink()
            : Material(
                key: ValueKey(note.text),
                color: Colors.black.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(28),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(18, 6, note.raiseTo == null ? 18 : 6, 6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(note.raiseTo == null ? Icons.network_check_rounded : Icons.high_quality_rounded,
                        color: Colors.white, size: 22),
                    const SizedBox(width: 10),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(note.text, style: const TextStyle(color: Colors.white, fontSize: 16)),
                    ),
                    if (note.raiseTo != null) ...[
                      const SizedBox(width: 10),
                      FilledButton(
                        style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                        onPressed: () {
                          ctHideQualityNote();
                          onRaise(note.raiseTo!);
                        },
                        child: Text('Вернуть ${note.raiseTo}p'),
                      ),
                      IconButton(
                        tooltip: 'Закрыть',
                        onPressed: ctHideQualityNote,
                        icon: const Icon(Icons.close_rounded, color: Colors.white70),
                      ),
                    ],
                  ]),
                ),
              ),
      ),
    );
  }
}
