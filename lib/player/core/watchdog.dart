import 'dart:async';

/// Состояние плеера, которое смотрит сторож.
class PlaybackSnapshot {
  final bool initialized;
  final bool playing;
  final bool buffering;
  final Duration position;

  /// До куда загружено (null — неизвестно). Растёт — данные идут, это не зависание.
  final Duration? buffered;

  /// Плеер ждёт сеть (её нет, или данные для него ещё идут) — не сбой: перезапуск не поможет.
  final bool netWait;

  const PlaybackSnapshot(
      {required this.initialized,
      required this.playing,
      required this.buffering,
      required this.position,
      this.buffered,
      this.netWait = false});
}

/// Один сторож воспроизведения вместо трёх таймеров (запуск, автозапуск, зависание).
///
/// - **Не стартовало**: поток не открылся за [startTimeout] → [onFail].
/// - **Автозапуск**: первые [autoplayWindow] после открытия, если плеер готов, но стоит,
///   а паузу пользователь не нажимал → [nudgePlay] (ТВ-приставки, пауза «по видимости»).
/// - **Зависание**: картинка не двигается дольше [stallTimeout], хотя должна играть → [onFail].
///   Раньше это проверялось только на ТВ без сервера, теперь — везде. Пока загруженная часть
///   растёт (медленная сеть, данные идут), это не зависание — поток не перезапускаем: перезапуск
///   выбросил бы буфер и начал загрузку заново.
/// - [patient] (планшет в машине, мобильный интернет): ждём дольше — [patientTimeout].
///
/// Логика не зависит от плеера и таймеров: в тестах время подаётся через [tick].
class CtPlaybackWatchdog {
  final PlaybackSnapshot? Function() read;
  final void Function() nudgePlay;
  final void Function(String reason) onFail;
  final Duration startTimeout;
  final Duration autoplayWindow;
  final Duration stallTimeout;
  final Duration interval;
  final Duration patientTimeout;

  /// Терпеливый режим: и запуск, и зависание ждут [patientTimeout].
  bool patient = false;

  CtPlaybackWatchdog({
    required this.read,
    required this.nudgePlay,
    required this.onFail,
    this.startTimeout = const Duration(seconds: 25),
    this.autoplayWindow = const Duration(seconds: 20),
    this.stallTimeout = const Duration(seconds: 12),
    this.interval = const Duration(milliseconds: 500),
    this.patientTimeout = const Duration(seconds: 45),
  });

  Duration get _start => patient && patientTimeout > startTimeout ? patientTimeout : startTimeout;
  Duration get _stall => patient && patientTimeout > stallTimeout ? patientTimeout : stallTimeout;

  Timer? _timer;
  Duration _elapsed = Duration.zero;
  Duration _still = Duration.zero;
  Duration _playedFor = Duration.zero;
  Duration? _lastPos;
  Duration? _lastBuf;
  bool _stable = false;
  bool _failed = false;

  /// Пользователь сам поставил паузу — автозапуск не вмешивается.
  bool userPaused = false;

  bool get running => _timer != null;

  /// Новое видео (или перезапуск после сбоя): всё сначала.
  void start() {
    stop();
    _elapsed = _still = _playedFor = Duration.zero;
    _lastPos = null;
    _lastBuf = null;
    _stable = false;
    _failed = false;
    userPaused = false;
    _timer = Timer.periodic(interval, (_) => tick(interval));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Один шаг проверки ([dt] — сколько прошло с прошлого шага).
  void tick(Duration dt) {
    if (_failed) return; // о сбое сообщаем один раз, до следующего start()
    _elapsed += dt;
    final s = read();
    if (s != null && s.netWait) {
      // ждём сеть: ни «не открылось», ни «зависло» — отсчёт с нуля, когда сеть появится
      _elapsed = Duration.zero;
      _still = Duration.zero;
      _lastPos = s.position;
      return;
    }
    if (s == null || !s.initialized) {
      if (_elapsed >= _start) {
        stop();
        _failed = true;
        onFail('поток не открылся за ${_start.inSeconds} с');
      }
      return;
    }

    // автозапуск: пока видео ни разу устойчиво не заиграло
    if (s.playing) {
      _playedFor += dt;
      if (_playedFor >= const Duration(seconds: 3)) _stable = true;
    } else if (!_stable && !userPaused && !s.buffering && _elapsed <= autoplayWindow) {
      nudgePlay();
    }

    // зависание: должно играть, а позиция не меняется
    final wants = s.playing || s.buffering;
    final growing = s.buffered != null && _lastBuf != null && s.buffered! > _lastBuf!;
    if (s.buffered != null) _lastBuf = s.buffered;
    if (!wants || s.position != _lastPos || growing) {
      _still = Duration.zero;
      _lastPos = s.position;
      return;
    }
    _still += dt;
    if (_still >= _stall) {
      stop();
      _failed = true;
      onFail('зависание на ${s.position.inSeconds} с');
    }
  }
}
