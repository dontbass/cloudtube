import 'package:cloudtube/cloudtube/history_days.dart';
import 'package:cloudtube/cloudtube/chapters.dart';
import '../../cloudtube/sponsor_toast.dart';
import '../../cloudtube/up_next.dart';
import '../../cloudtube/prefetch.dart';
import '../../cloudtube/yt_sync.dart';
import 'package:cloudtube/cloudtube/platform.dart';
import 'package:cloudtube/cloudtube/desktop_player.dart';
import 'dart:async';
import 'dart:collection';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:bloc/bloc.dart';
import 'package:cloudtube/player/models/sleep_timer.dart';
import 'package:cloudtube/videos/models/ided_video.dart';
import 'package:easy_debounce/easy_debounce.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:cloudtube/globals.dart';
import 'package:cloudtube/player/models/media_command.dart';
import 'package:cloudtube/player/models/media_event.dart';
import 'package:cloudtube/player/states/interfaces/media_player.dart';
import 'package:cloudtube/utils.dart';
import 'package:cloudtube/utils/models/image_object.dart';
import 'package:logging/logging.dart';
import 'package:simple_pip_mode/simple_pip.dart';

import '../../downloads/models/downloaded_video.dart';
import '../../main.dart';
import '../../media_handler.dart';
import '../../settings/states/settings.dart';
import '../../utils/models/pair.dart';
import '../../videos/models/db/progress.dart' as db_progress;
import '../core/sponsor.dart';
import '../../cloudtube/trace.dart';
import '../../videos/models/video.dart';

part 'player.freezed.dart';

const double targetHeight = 66;
const skipToVideoThrottleName = 'skip-to-video';
const stepMultiplier = 1.15;

var log = Logger('MiniPlayerController');

enum PlayerRepeat { noRepeat, repeatAll, repeatOne }

class PlayerCubit extends Cubit<PlayerState> with WidgetsBindingObserver {
  final SettingsCubit settings;
  late final AudioSession audioSession;

  PlayerCubit(super.initialState, this.settings) {
    onReady();
  }

  void setEvent(MediaEvent event) {
    handleMediaEvent(event);
    mapMediaEventToMediaHandler(event);

    emit(state.copyWith(mediaEvent: event));
  }

  @override
  void didChangeMetrics() {
    var newOrientation = getOrientation();
    if (newOrientation != state.orientation) {
      emit(state.copyWith(orientation: newOrientation));

      onOrientationChange();
    }
  }

  void mapMediaEventToMediaHandler(MediaEvent event) {
    if (!isTv && event.type != MediaEventType.progress) {
      log.fine("Event state: ${event.state}, ${event.type}");
      var playbackState = PlaybackState(
        controls: [
          state.hasQueue ? MediaControl.skipToPrevious : MediaControl.rewind,
          if (state.isPlaying) MediaControl.pause else MediaControl.play,
          MediaControl.stop,
          state.hasQueue ? MediaControl.skipToNext : MediaControl.fastForward,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.setShuffleMode,
          MediaAction.setRepeatMode
        },
        androidCompactActionIndices: const [0, 1, 3],
        processingState: const {
              MediaState.idle: AudioProcessingState.idle,
              MediaState.loading: AudioProcessingState.loading,
              MediaState.buffering: AudioProcessingState.buffering,
              MediaState.ready: AudioProcessingState.ready,
              MediaState.completed: AudioProcessingState.completed,
              MediaState.playing: AudioProcessingState.ready,
            }[event.state] ??
            AudioProcessingState.ready,
        playing: event.state == MediaState.idle ||
                event.state == MediaState.completed
            ? false
            : state.isPlaying,
        updatePosition: state.position,
        bufferedPosition: state.bufferedPosition,
        speed: state.speed,
        queueIndex: currentIndex,
      );

      mediaHandler.playbackState.add(playbackState);
    }
  }

  int get currentIndex {
    String? currentVideoId = state.currentlyPlaying?.videoId ??
        state.offlineCurrentlyPlaying?.videoId;
    return (state.videos.isNotEmpty ? state.videos : state.offlineVideos)
        .indexWhere((element) => element.videoId == currentVideoId);
  }

  Future<void> onReady() async {
    if (ctDesktop) return; // на ПК свой плеер (CtDesktopPlayer), аудиосессия и уведомления не нужны
    emit(state.copyWith(
        orientation: getOrientation(),
        forwardStep: settings.state.skipStep,
        rewindStep: settings.state.skipStep));
    // setting up audio session
    audioSession = await AudioSession.instance;
    audioSession.configure(const AudioSessionConfiguration(
      avAudioSessionCategory: AVAudioSessionCategory.playback,
      avAudioSessionCategoryOptions:
          AVAudioSessionCategoryOptions.allowBluetooth,
    ));
    if (!isTv) {
      WidgetsBinding.instance.addObserver(this);

      audioSession.becomingNoisyEventStream.listen((event) {
        pause();
      });

      mediaHandler = await AudioService.init(
        builder: () => MediaHandler(this),
        config: const AudioServiceConfig(
          androidNotificationChannelId:
              'com.github.lamarios.clipious.channel.audio',
          androidNotificationChannelName: 'CloudTube',
          androidNotificationOngoing: true,
        ),
      );
      BackButtonInterceptor.add(handleBackButton,
          name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
    } else if (isTv && state.videos.isNotEmpty) {
      await switchToVideo(state.videos[0]);
      generatePlayQueue();
    }
  }

  void handleMediaEvent(MediaEvent event) {
    switch (event.state) {
      case MediaState.completed:
        if (state.currentlyPlaying != null) {
          saveProgress(state.currentlyPlaying!.lengthSeconds ?? 0);
        }
        ctUpNext.value = null;
        // автопереход отменили «Назад» на плашке «Далее» — остаёмся на этом ролике
        final cur = state.currentlyPlaying?.videoId;
        if (cur == null || ctUpNextCancelledFor != cur) playNext();
        _setPlaying(false);
        break;
      default:
        break;
    }

    switch (event.type) {
      case MediaEventType.enteredPip:
        _setPip(true);
        break;
      case MediaEventType.exitedPip:
        _setPip(false);
        break;
      case MediaEventType.progress:
        onProgress(event.value as Duration?);
        break;
      case MediaEventType.play:
        _setPlaying(true);
        break;
      case MediaEventType.pause:
        _setPlaying(false);
        break;
      case MediaEventType.volumeChanged:
        _setMuted(!(event.value as bool));
        break;
      case MediaEventType.aspectRatioChanged:
        emit(state.copyWith(aspectRatio: event.value as double));
        break;
      default:
        break;
    }
  }

  void _setPip(bool pip) {
    emit(state.copyWith(isPip: pip));
  }

  void _setMuted(bool muted) {
    emit(state.copyWith(muted: muted));
  }

  @override
  close() async {
    BackButtonInterceptor.removeByName('miniPlayer');
    WidgetsBinding.instance.removeObserver(this);
    super.close();
  }

  bool handleBackButton(bool stopDefaultButtonEvent, RouteInfo info) {
    if (state.fullScreenState == FullScreenState.fullScreen) {
      setFullScreen(FullScreenState.notFullScreen);
      return true;
    } else if (!state.isMini) {
      // we block the backbutton behavior and we make the player small
      showMiniPlayer();
      return true;
    } else {
      return false;
    }
  }

  void setVideos(List<Video> videos) {
    var newVideos = videos.where((element) => !element.filtered).toList();
    emit(state.copyWith(videos: newVideos, offlineVideos: []));
  }

  void setAudio(bool? newValue) {
    emit(state.copyWith(isAudio: newValue ?? false));
  }

  void hide() {
    CtYtSync.onStop();
    var mediaEvent = MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.miniDisplayChanged,
        value: state.isMini);
    emit(state.copyWith(isClosing: true));
    cancelSleep();
    Future.delayed(
      animationDuration * 1.5,
      () {
        emit(state.copyWith(
            isMini: true,
            mediaEvent: mediaEvent,
            top: null,
            height: targetHeight,
            isHidden: true,
            videos: [],
            playedVideos: [],
            currentlyPlaying: null,
            offlineCurrentlyPlaying: null,
            offlineVideos: [],
            isClosing: false));
        setEvent(const MediaEvent(state: MediaState.idle));
      },
    );

    audioSession.setActive(false);
  }

  double get getBottom => state.isHidden ? -targetHeight : 0;

  Future<void> saveProgress(int timeInSeconds) async {
    final length = state.currentlyPlaying?.lengthSeconds ?? 0;
    // трансляции и ролики без длительности: раньше деление на 0/1 сразу помечало их «просмотренными»
    if (state.currentlyPlaying != null && length > 0 && state.currentlyPlaying!.liveNow != true) {
      int currentPosition = timeInSeconds;
      // saving progress
      var currentProgress = currentPosition / length;
      if (currentProgress >= 0.9) {
        currentProgress =
            1; // we consider a video with 90%+ progress as watched
      }
      var progress = db_progress.Progress.named(
          progress: currentProgress, videoId: state.currentlyPlaying!.videoId);

      await db.saveProgress(progress);

      if (progress.progress > 0.1) {
        // дата просмотра — для разбивки истории по дням
        final cur = state.currentlyPlaying;
        if (cur != null) {
          EasyThrottle.throttle('ct-history-day-${progress.videoId}', const Duration(minutes: 30),
              () => ctTouchHistory(cur));
        }
        EasyThrottle.throttle('invidious-progress-sync-${progress.videoId}',
            const Duration(minutes: 10), () async {
          if (await service.isLoggedIn()) {
            service.addToUserHistory(progress.videoId);
          }
        });
      }
    }
  }

  void queueVideos(List<Video> videos) {
    var stateVideos = List<Video>.from(state.videos);
    if (videos.isNotEmpty) {
      //removing videos that are already in the queue
      stateVideos.addAll(videos
          .where((v) =>
              state.videos.indexWhere((v2) => v2.videoId == v.videoId) == -1)
          .where((element) => !element.filtered));
    } else {
      playVideo(videos);
    }
    log.fine('Videos in queue ${videos.length}');
    emit(state.copyWith(offlineVideos: [], videos: stateVideos));
    generatePlayQueue();
  }

  void showBigPlayer() {
    var mediaEvent = MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.miniDisplayChanged,
        value: state.isMini);

    emit(state.copyWith(
        isMini: false, mediaEvent: mediaEvent, top: 0, isHidden: false));
    onOrientationChange();
  }

  void showMiniPlayer() {
    if (state.currentlyPlaying != null ||
        state.offlineCurrentlyPlaying != null) {
      var mediaEvent = MediaEvent(
          state: MediaState.playing,
          type: MediaEventType.miniDisplayChanged,
          value: state.isMini);
      emit(state.copyWith(
        isMini: true,
        mediaEvent: mediaEvent,
        top: null,
        isHidden: false,
      ));
    }
  }

  Future<void> onProgress(Duration? position) async {
    var newPosition = position ?? Duration.zero;
    int currentPosition = newPosition.inSeconds;
    await saveProgress(currentPosition);
    // позиция — и в историю аккаунта YouTube (продолжение на других устройствах)
    final playing = state.currentlyPlaying;
    if (playing != null && playing.liveNow != true) {
      CtYtSync.onPosition(playing.videoId, currentPosition, playing.lengthSeconds ?? 0);
    }
    log.fine("video progress event");

    emit(state.copyWith(position: newPosition));
    if (isTv) _ctUpdateUpNext();
    _ctWarmNext();

    // SponsorBlock: правила — в общем модуле (тот же, что у Windows-плеера)
    final skip = _ctSponsor.check(newPosition, duration);
    if (skip != null) {
      if (skip.announce) ctShowSponsorToast(ctSponsorSkipText(skip.seg));
      emit(state.copyWith(
          mediaEvent: const MediaEvent(state: MediaState.playing, type: MediaEventType.sponsorSkipped)));
      // раньше перематывало на 2 с дальше конца фрагмента — съедало начало следующей фразы
      seek(skip.to);
    }
    // фрагмент «заглушить»: звук выключается на время фрагмента и возвращается после
    final mute = _ctSponsor.shouldMute(newPosition);
    if (mute != _ctSbMuted) {
      _ctSbMuted = mute;
      if (mute) {
        _ctSbWasMuted = state.muted;
        if (!state.muted) setMuted(true);
        ctShowSponsorToast('Звук выключен на время фрагмента');
      } else if (!_ctSbWasMuted) {
        setMuted(false);
      }
    }
  }

  /// Следующий ролик, который уже начали готовить заранее (чтобы не просить повторно каждую секунду).
  String? _ctWarmedNext;

  bool _ctSbMuted = false;
  bool _ctSbWasMuted = false;

  Future<void> _playNextNow() async {
    if (settings.state.playerRepeatMode == PlayerRepeat.repeatOne) {
      seek(Duration.zero);
      play();
    } else if (state.videos.isNotEmpty || state.offlineVideos.isNotEmpty) {
      //moving current video to played list
      String? currentVideoId = state.currentlyPlaying?.videoId ??
          state.offlineCurrentlyPlaying?.videoId;
      if (currentVideoId != null) {
        var newPlayedVideos = List<String>.from(state.playedVideos)
          ..add(currentVideoId);
        emit(state.copyWith(playedVideos: newPlayedVideos));
      }

      if (state.playQueue.isNotEmpty) {
        String toPlay = state.playQueue.removeFirst();
        if (state.videos.isNotEmpty) {
          await switchToVideo(
              state.videos.firstWhere((element) => element.videoId == toPlay));
        } else {
          await switchToOfflineVideo(state.offlineVideos
              .firstWhere((element) => element.videoId == toPlay));
        }
      } else if (settings.state.playerRepeatMode == PlayerRepeat.repeatAll) {
        emit(state.copyWith(playedVideos: [], playQueue: ListQueue.from([])));
        if (state.videos.isNotEmpty) {
          await switchToVideo(state.videos[0]);
        } else {
          await switchToOfflineVideo(state.offlineVideos[0]);
        }
        generatePlayQueue();
      } else if (state.videos.isNotEmpty && settings.state.playRecommendedNext) {
        // очередь кончилась — как в YouTube: следующий из рекомендаций к текущему ролику
        await _ctLoadRecs(currentVideoId);
        final next = _ctNextCandidate();
        if (next != null) {
          emit(state.copyWith(videos: [...state.videos, next]));
          await switchToVideo(next);
        }
      }
    }
  }

  void playNext() {
    EasyThrottle.throttle(
        skipToVideoThrottleName, const Duration(seconds: 1), _playNextNow);
  }

  void playPrevious() {
    EasyThrottle.throttle(skipToVideoThrottleName, const Duration(seconds: 1),
        () async {
      if (state.playedVideos.isNotEmpty) {
        // putting back current video in play queue
        String? currentVideoId = state.currentlyPlaying?.videoId ??
            state.offlineCurrentlyPlaying?.videoId;
        var playQueue = ListQueue<String>.from(state.playQueue);
        if (currentVideoId != null) {
          playQueue.addFirst(currentVideoId);
        }

        var playedVideos = List<String>.from(state.playedVideos);
        String toPlay = playedVideos.removeLast();
        if (state.videos.isNotEmpty) {
          await switchToVideo(
              state.videos.firstWhere((element) => element.videoId == toPlay));
        } else {
          await switchToOfflineVideo(state.offlineVideos
              .firstWhere((element) => element.videoId == toPlay));
        }
        emit(state.copyWith(playQueue: playQueue, playedVideos: playedVideos));
      } else {
        // if there's nothing to go back to, we just repeat the last video
        seek(Duration.zero);
        play();
      }
    });
  }

  void _setPlaying(bool playing) {
    emit(state.copyWith(isPlaying: playing));
  }

  Future<void> _playVideos(List<IdedVideo> vids, {Duration? startAt}) async {
    if (vids.isNotEmpty) {
      bool isOffline = vids[0] is DownloadedVideo;

      const mediaEvent = MediaEvent(state: MediaState.loading);

      late List<Video> videos;
      late List<DownloadedVideo> offlineVideos;
      if (isOffline) {
        videos = [];
        offlineVideos = List<DownloadedVideo>.from(vids, growable: true).cast();
      } else {
        offlineVideos = [];
        videos = List<Video>.from(vids, growable: true).cast();
      }

      var selectedFullScreenIndex = 0;
      if (vids.length > 1) {
        selectedFullScreenIndex = 3;
      }
      emit(state.copyWith(
          offlineVideos: offlineVideos,
          videos: videos,
          startAt: startAt,
          mediaEvent: mediaEvent,
          playedVideos: [],
          selectedFullScreenIndex: selectedFullScreenIndex,
          top: 500));

      showBigPlayer();
      CtTrace.mark('плеер: открыт');
      if (isOffline) {
        await switchToOfflineVideo(state.offlineVideos[0]);
      } else {
        await switchToVideo(state.videos[0], startAt: startAt);
      }
      generatePlayQueue();
    }
  }

  /// skip to queue video of index
  /// if we're not shuffling, we also rebuild the playnext and played previously queue
  void skipToVideo(int index) {
    var listToCheckAgainst =
        state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    if (index < 0 || index >= listToCheckAgainst.length) {
      return;
    }

    if (settings.state.playerShuffleMode) {
    } else {
      List<String> played = [];
      List<String> playNext = [];
      for (int i = 0; i < listToCheckAgainst.length; i++) {
        var v = listToCheckAgainst[i];
        if (i < index) {
          played.add(v.videoId);
        } else if (i > index) {
          playNext.add(v.videoId);
        }
      }
      emit(state.copyWith(
          playedVideos: played, playQueue: ListQueue.from(playNext)));
    }
    _switchToVideo(listToCheckAgainst[index]);
  }

  /// Switches to a video without changing the queue
  Future<void> _switchToVideo(IdedVideo video, {Duration? startAt}) async {
    // последнее переключение побеждает: пока грузились данные одного ролика, могли выбрать другой
    final gen = ++_ctSwitchGen;
    try {
      // we move the existing video to the stack of played video
      await audioSession.setActive(true);
      CtTrace.mark('аудиосессия активна');
      bool isOffline = video is DownloadedVideo;
      // we want to switch to audio mode as soon as we can to prevent problems when switching from audio to video or the other way
      if (isOffline) {
        setAudio(video.audioOnly);
      }

      const mediaEvent = MediaEvent(state: MediaState.loading);

      List<Video> videos = List.from(state.videos);
      List<DownloadedVideo> offlineVideos = List.from(state.offlineVideos);
      var currentlyPlaying = state.currentlyPlaying;
      var offlineCurrentlyPlaying = state.offlineCurrentlyPlaying;
      if (isOffline) {
        videos = [];
        currentlyPlaying = null;
      } else {
        offlineVideos = [];
        offlineCurrentlyPlaying = null;
      }

      // List<IdedVideo> toCheck = isOffline ? state.offlineVideos : state.videos;

      emit(state.copyWith(
          mediaEvent: mediaEvent,
          videos: videos,
          currentlyPlaying: currentlyPlaying,
          offlineVideos: offlineVideos,
          offlineCurrentlyPlaying: offlineCurrentlyPlaying));

      late MediaCommand mediaCommand;
      currentlyPlaying = state.currentlyPlaying;
      offlineCurrentlyPlaying = state.offlineCurrentlyPlaying;
      if (!isOffline) {
        late Video v;
        if (video is Video &&
            video.formatStreams != null &&
            video.adaptiveFormats != null) {
          v = video;
        } else {
          CtTrace.mark('запрос данных видео');
          v = await service.getVideo(video.videoId);
          CtTrace.mark('данные видео получены');
          if (gen != _ctSwitchGen || isClosed) return;
          // чего нет в ответе YouTube (клиент ТВ), берём из карточки, с которой открыли ролик
          if (video is Video) {
            if ((v.title ?? '').isEmpty && (video.title ?? '').isNotEmpty) v = v.copyWith(title: video.title);
            if ((v.author ?? '').isEmpty && (video.author ?? '').isNotEmpty) v = v.copyWith(author: video.author);
            if ((v.authorId ?? '').isEmpty && (video.authorId ?? '').isNotEmpty) v = v.copyWith(authorId: video.authorId);
            if (v.authorThumbnails.isEmpty && video.authorThumbnails.isNotEmpty) {
              v = v.copyWith(authorThumbnails: video.authorThumbnails);
            }
          }
        }
        currentlyPlaying = v;
        mediaCommand = MediaCommand(MediaCommandType.switchVideo,
            value: SwitchVideoValue(video: v, startAt: startAt));
      } else {
        offlineCurrentlyPlaying = video;
        mediaCommand =
            MediaCommand(MediaCommandType.switchToOfflineVideo, value: video);
      }

      emit(state.copyWith(
          position: Duration.zero,
          forwardStep: settings.state.skipStep,
          rewindStep: settings.state.skipStep,
          mediaCommand: mediaCommand,
          currentlyPlaying: currentlyPlaying,
          offlineCurrentlyPlaying: offlineCurrentlyPlaying));

      await setSponsorBlock();

      if (!isTv) {
        mediaHandler.skipToQueueItem(currentIndex);
      }
    } catch (err) {
      if (gen != _ctSwitchGen) return; // ошибка уже неактуального ролика
      if (state.videos.length == 1) {
        // if we can't get video details, we need to stop everything
        log.severe(
            "Couldn't play video  '${video.videoId}', stopping player to avoid app crash");
        hide();
      } else {
        // if we have more than 1 video
        log.severe(
            "Couldn't play video  '${video.videoId}', removing it from the queue");

        removeVideoFromQueue(video.videoId);
        _playNextNow();
      }
    }
  }

  Future<void> playOfflineVideos(List<DownloadedVideo> offlineVids) async {
    log.fine('Playing ${offlineVids.length} offline videos');
    await _playVideos(offlineVids);
  }

  Future<void> playVideo(List<Video> v,
      {bool? audio, Duration? startAt}) async {
    List<Video> videos = v.where((element) => !element.filtered).toList();
    if (ctDesktop) {
      if (videos.isNotEmpty) CtDesktopPlayer.open(videos.first);
      return;
    }
    // TODO: find how to do this with auto router
    log.fine('Playing ${videos.length} videos');
    CtTrace.mark('плеер: playVideo');

    setAudio(audio);

    await _playVideos(videos, startAt: startAt);
  }

  Future<void> switchToOfflineVideo(DownloadedVideo video) async {
    await _switchToVideo(video);
  }

  Future<void> switchToVideo(Video video, {Duration? startAt}) async {
    await _switchToVideo(video, startAt: startAt);
  }

  void togglePlaying() {
    state.isPlaying ? pause() : play();
  }

  void play() {
    emit(state.copyWith(
        mediaCommand: const MediaCommand(MediaCommandType.play)));
  }

  void pause() {
    emit(state.copyWith(
        mediaCommand: const MediaCommand(MediaCommandType.pause)));
  }

  void removeVideoFromQueue(String videoId) {
    var videos = List<Video>.from(state.videos);
    var offlineVideos = List<DownloadedVideo>.from(state.offlineVideos);
    var listToUpdate = videos.isNotEmpty ? videos : offlineVideos;
    if (listToUpdate.length == 1) {
      hide();
    } else {
      var playQueue = ListQueue<String>.from(state.playQueue)
        ..removeWhere((element) => element == videoId);
      var playedVideos = List<String>.from(state.playedVideos)
        ..removeWhere((element) => element == videoId);
      listToUpdate.removeWhere((element) => element.videoId == videoId);
      emit(state.copyWith(
          videos: videos,
          offlineVideos: offlineVideos,
          playQueue: playQueue,
          playedVideos: playedVideos));
    }
  }

  void videoDragged(DragUpdateDetails details) {
    // we  change the display mode if there's a big enough drag movement to avoid jittery behavior when dragging slow
    var isMini = state.isMini;
    var mediaEvent = state.mediaEvent;
    if (details.delta.dy.abs() > 3) {
      isMini = details.delta.dy > 0;
      mediaEvent = MediaEvent(
          state: MediaState.playing,
          type: MediaEventType.miniDisplayChanged,
          value: state.isMini);
    }
    var dragDistance = state.dragDistance + details.delta.dy;
    // we're going down, putting threshold high easier to switch to mini player
    emit(state.copyWith(
        isDragging: true,
        showMiniPlaceholder: true,
        top: details.globalPosition.dy - targetHeight / 2,
        dragDistance: dragDistance,
        isMini: isMini,
        mediaEvent: mediaEvent));
  }

  void videoDraggedEnd(DragEndDetails details) {
    bool showMini =
        state.dragDistance.abs() > 200 ? state.isMini : state.dragStartMini;
    emit(state.copyWith(isDragging: false));
    Future.delayed(
      animationDuration,
      () => emit(state.copyWith(showMiniPlaceholder: false)),
    );
    if (showMini) {
      showMiniPlayer();
    } else {
      showBigPlayer();
    }
  }

  void videoDragStarted(DragStartDetails details) {
    emit(state.copyWith(dragDistance: 0, dragStartMini: state.isMini));
  }

  void onQueueReorder(int oldItemIndex, int newItemIndex) {
    log.fine('Dragged video');
    var videos = List<Video>.from(state.videos);
    var offlineVideos = List<DownloadedVideo>.from(state.offlineVideos);
    var listToUpdate = videos.isNotEmpty ? videos : offlineVideos;
    // ReorderableListView даёт индекс «до удаления»: при перетаскивании вниз он на 1 больше
    // (раньше перенос в самый конец падал с RangeError, остальные — вставали на место ниже)
    if (newItemIndex > oldItemIndex) newItemIndex--;
    var movedItem = listToUpdate.removeAt(oldItemIndex);

    listToUpdate.insert(newItemIndex, movedItem);
    log.fine(
        'Reordered list: $oldItemIndex new index: ${listToUpdate.indexOf(movedItem)}');
    var playedVideos = List<String>.from(state.playedVideos);
    if (newItemIndex <= currentIndex) {
      playedVideos.add(listToUpdate[newItemIndex].videoId);
    }
/*
    if (oldItemIndex == state.currentIndex) {
      state.currentIndex = newItemIndex;
    } else if (oldItemIndex > state.currentIndex && newItemIndex <= state.currentIndex) {
      state.currentIndex++;
    } else if (oldItemIndex < state.currentIndex && newItemIndex >= state.currentIndex) {
      state.currentIndex--;
    }
*/

    emit(state.copyWith(
        playedVideos: playedVideos,
        videos: videos,
        offlineVideos: offlineVideos));
    generatePlayQueue();
  }

  void playVideoNext(Video video) {
    if (state.videos.isEmpty) {
      playVideo([video]);
    } else {
      var videos = List<Video>.from(state.videos)..add(video);
      var playQueue = ListQueue<String>.from(state.playQueue)
        ..addFirst(video.videoId);
      emit(state.copyWith(videos: videos, playQueue: playQueue));
    }
  }

  final _ctSponsor = CtSponsorSkipper();
  int _ctSwitchGen = 0;

  // рекомендации текущего ролика для автоперехода (без сервера они иногда догружаются позже)
  String? _ctRecsFor;
  List<Video> _ctRecs = const [];

  Future<void> _ctLoadRecs(String? id) async {
    if (id == null) return;
    final cur = state.currentlyPlaying;
    if (cur != null && cur.videoId == id && cur.recommendedVideos.isNotEmpty) {
      _ctRecsFor = id;
      _ctRecs = cur.recommendedVideos;
      return;
    }
    if (_ctRecsFor == id && _ctRecs.isNotEmpty) return;
    _ctRecsFor = id;
    try {
      final fresh = await service.getVideo(id);
      if (_ctRecsFor == id) _ctRecs = fresh.recommendedVideos;
    } catch (_) {}
  }

  /// Что пойдёт следующим: очередь, иначе первый непросмотренный из рекомендаций.
  Video? _ctNextCandidate() {
    if (state.playQueue.isNotEmpty) {
      final id = state.playQueue.first;
      return state.videos.where((v) => v.videoId == id).firstOrNull;
    }
    if (!settings.state.playRecommendedNext ||
        settings.state.playerRepeatMode != PlayerRepeat.noRepeat) {
      return null;
    }
    final cur = state.currentlyPlaying;
    if (cur == null) return null;
    final recs = cur.recommendedVideos.isNotEmpty ? cur.recommendedVideos : (_ctRecsFor == cur.videoId ? _ctRecs : const <Video>[]);
    final seen = {...state.playedVideos, ...state.videos.map((v) => v.videoId), cur.videoId};
    for (final r in recs) {
      if (seen.contains(r.videoId) || r.liveNow == true) continue;
      if (db.getVideoProgress(r.videoId) >= 0.9) continue;
      return r;
    }
    return null;
  }

  /// Есть ли что запускать кнопкой «Следующее».
  bool get ctHasNext => _ctNextCandidate() != null;

  /// Следующий ролик (очередь или «Далее») готовим заранее, за 40 с до конца текущего —
  /// после него он запустится без ожидания. Телефон, планшет и ТВ.
  void _ctWarmNext() {
    final cur = state.currentlyPlaying;
    final len = cur?.lengthSeconds ?? 0;
    if (cur == null || len <= 0 || cur.liveNow == true) return;
    final left = len - state.position.inSeconds;
    if (left > 40 || left <= 0) return;
    final next = _ctNextCandidate();
    if (next != null && _ctWarmedNext != next.videoId) {
      _ctWarmedNext = next.videoId;
      unawaited(CtPrefetch.warm(next.videoId));
    }
  }

  void _ctUpdateUpNext() {
    final cur = state.currentlyPlaying;
    final len = cur?.lengthSeconds ?? 0;
    if (cur == null || len < 30 || cur.liveNow == true || ctUpNextCancelledFor == cur.videoId) {
      if (ctUpNext.value != null) ctUpNext.value = null;
      return;
    }
    final left = len - state.position.inSeconds;
    if (left <= 40 && _ctRecsFor != cur.videoId) unawaited(_ctLoadRecs(cur.videoId));
    if (left > 10 || left < 0) {
      if (ctUpNext.value != null) ctUpNext.value = null;
      return;
    }
    final next = _ctNextCandidate();
    ctUpNext.value = next == null ? null : (next.title ?? '', left);
  }

  /// OK на плашке «Далее» — сразу к следующему; «Назад» — отменить автопереход.
  void ctUpNextNow() {
    ctUpNext.value = null;
    playNext();
  }

  void ctUpNextCancel() {
    ctUpNextCancelledFor = state.currentlyPlaying?.videoId;
    ctUpNext.value = null;
  }

  Future<void> setSponsorBlock() async {
    final id = state.currentlyPlaying?.videoId;
    // главы из описания ролика — для полосы перемотки и кнопки «вверх» на ТВ
    final v = state.currentlyPlaying;
    ctChapters.value = v == null
        ? const []
        : ctParseChapters(
            (v.description ?? '').isNotEmpty ? v.description : v.descriptionHtml,
            length: Duration(seconds: v.lengthSeconds ?? 0));
    _ctSponsor.clear();
    if (_ctSbMuted) {
      _ctSbMuted = false;
      if (!_ctSbWasMuted) setMuted(false);
    }
    if (id == null) {
      emit(state.copyWith(sponsorSegments: const []));
      return;
    }
    final segs = await ctLoadSponsorSegments(id);
    // ролик уже сменился, пока ждали ответ
    if (isClosed || state.currentlyPlaying?.videoId != id) return;
    _ctSponsor.setSegments(segs);
    final full = _ctSponsor.fullVideo;
    if (full != null) ctShowSponsorToast(ctSponsorFullText(full));
    emit(state.copyWith(sponsorSegments: [
      for (final s in segs)
        if (s.action != 'full') Pair(s.startMs, s.endMs)
    ]));
  }

  void seek(Duration duration) {
    if (duration.inSeconds < 0) {
      duration = Duration.zero;
    }

    var videoLength = state.currentlyPlaying?.lengthSeconds ??
        state.offlineCurrentlyPlaying?.lengthSeconds ??
        1;
    // у трансляции длительность 0 — не прижимаем (раньше перемотка уводила в начало)
    if (videoLength > 0 && state.currentlyPlaying?.liveNow != true && duration.inSeconds > (videoLength)) {
      duration = Duration(seconds: videoLength);
    }

    emit(state.copyWith(
        position: duration,
        mediaCommand: MediaCommand(MediaCommandType.seek, value: duration)));
  }

  void fastForward() {
    var newPosition = state.position + Duration(seconds: state.forwardStep);
    seek(newPosition);
    log.info('fast forward $newPosition - step: ${state.forwardStep}');
    emit(state.copyWith(
      totalFastForward: state.totalFastForward + state.forwardStep,
      forwardStep: (state.forwardStep *
              ((settings.state.skipExponentially || isTv) ? stepMultiplier : 1))
          .floor(),
    ));
    EasyDebounce.debounce('fast-forward-step', const Duration(seconds: 1), () {
      emit(state.copyWith(
        forwardStep: settings.state.skipStep,
        totalFastForward: 0,
      ));
    });
  }

  void rewind() {
    seek(state.position - Duration(seconds: state.rewindStep));
    emit(state.copyWith(
      totalRewind: state.totalRewind + state.rewindStep,
      rewindStep: (state.rewindStep *
              ((settings.state.skipExponentially || isTv) ? stepMultiplier : 1))
          .floor(),
    ));
    EasyDebounce.debounce('fast-rewind-step', const Duration(seconds: 1), () {
      emit(state.copyWith(
        rewindStep: settings.state.skipStep,
        totalRewind: 0,
      ));
    });
  }

  Future<MediaItem?> getMediaItem(int index) async {
    if (state.videos.isNotEmpty) {
      var e = state.videos[index];
      return MediaItem(
          id: e.videoId,
          title: e.title ?? '',
          artist: e.author,
          duration: Duration(seconds: e.lengthSeconds ?? 1),
          album: '',
          artUri: Uri.parse(
              ImageObject.getBestThumbnail(e.videoThumbnails)?.url ?? ''));
    } else if (state.offlineVideos.isNotEmpty) {
      var e = state.offlineVideos[index];
      var path = await e.thumbnailPath;
      return MediaItem(
          id: e.videoId,
          title: e.title,
          artist: e.author,
          duration: Duration(seconds: e.lengthSeconds),
          album: '',
          artUri: Uri.file(path));
    }
    return null;
  }

  void setSpeed(double d) {
    emit(state.copyWith(
        mediaCommand: MediaCommand(MediaCommandType.speed, value: d)));
  }

  void setFullScreen(FullScreenState fsState) {
    emit(state.copyWith(
        fullScreenState: fsState,
        mediaCommand: MediaCommand(fsState == FullScreenState.notFullScreen
            ? MediaCommandType.exitFullScreen
            : MediaCommandType.enterFullScreen),
        mediaEvent: MediaEvent(
            state: state.mediaEvent.state,
            type: MediaEventType.fullScreenChanged,
            value: fsState)));

    switch (fsState) {
      case FullScreenState.fullScreen:
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
        if (settings.state.forceLandscapeFullScreen && state.aspectRatio > 1) {
          SystemChrome.setPreferredOrientations([
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
        }
        break;
      default:
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
            overlays: SystemUiOverlay.values);
        SystemChrome.setPreferredOrientations([]);
        SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle());
    }
  }

  void enterPip() {
    setFullScreen(FullScreenState.fullScreen);
    setEvent(const MediaEvent(
        state: MediaState.playing, type: MediaEventType.enteredPip));
    SimplePip(
      onPipExited: () {
        setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.exitedPip));
        setFullScreen(FullScreenState.notFullScreen);
      },
    ).enterPipMode();
  }

  void setMuted(bool muted) {
    emit(state.copyWith(
        mediaCommand: MediaCommand(
            muted ? MediaCommandType.mute : MediaCommandType.unmute)));
  }

  void togglePlay() {
    if (state.isPlaying) {
      pause();
    } else {
      play();
    }
  }

  Duration get duration => Duration(
      seconds: (state.currentlyPlaying?.lengthSeconds ??
          state.offlineCurrentlyPlaying?.lengthSeconds ??
          1));

  double get progress =>
      duration.inMilliseconds > 0 ? state.position.inMilliseconds / duration.inMilliseconds : 0;

  void switchAudio(bool value) {
    if (state.currentlyPlaying != null) {
      emit(state.copyWith(isAudio: value));
      switchToVideo(state.currentlyPlaying!, startAt: state.position);
    }
  }

  void generatePlayQueue() {
    // get videos minus the one we already played and the currently playing video
    List<String> videos =
        (state.videos.isNotEmpty ? state.videos : state.offlineVideos)
            .where((element) => !state.playedVideos.contains(element.videoId))
            .where((element) =>
                element.videoId !=
                (state.currentlyPlaying?.videoId ??
                    state.offlineCurrentlyPlaying?.videoId))
            .map((e) => e.videoId)
            .toList();

    // if we're in shuffle mode, we shuffle the collection
    if (settings.state.playerShuffleMode) {
      videos.shuffle();
    }

    ListQueue<String> playQueue = ListQueue.from(videos);
    emit(state.copyWith(playQueue: playQueue));
  }

  void onOrientationChange() {
    if (getDeviceType() == DeviceType.phone &&
        (state.orientation == Orientation.landscape) &&
        !state.isMini &&
        settings.state.fullscreenOnRotate) {
      setFullScreen(FullScreenState.fullScreen);
    }
  }

  void sleep(SleepTimer sleepTimer) {
    emit(state.copyWith(hasTimer: true));

    EasyDebounce.debounce(
      'video-sleep-timer',
      sleepTimer.duration,
      () {
        emit(state.copyWith(hasTimer: false));
        pause();
        if (sleepTimer.stopVideo && !isClosed) {
          hide();
        }
      },
    );
  }

  void cancelSleep() {
    emit(state.copyWith(hasTimer: false));
    EasyDebounce.cancel('video-sleep-timer');
  }
}

@freezed
sealed class PlayerState with _$PlayerState {
  const factory PlayerState(
      {
      // player display properties
      @Default(true) bool isMini,
      @Default(false) bool hasTimer,
      double? top,
      @Default(false) bool isDragging,
      @Default(0) int selectedFullScreenIndex,
      @Default(true) bool isHidden,
      @Default(false) bool isClosing,
      @Default(0) double dragDistance,
      @Default(false) bool showMiniPlaceholder,
      @Default(true) bool dragStartMini,
      @Default(targetHeight) double height,
      @Default(FullScreenState.notFullScreen) FullScreenState fullScreenState,
      @Default(false) bool muted,
      @Default(16 / 9) double aspectRatio,

      // videos to play
      Video? currentlyPlaying,
      DownloadedVideo? offlineCurrentlyPlaying,
      @Default([]) List<Video> videos,
      @Default([]) List<DownloadedVideo> offlineVideos,

      // playlist controls
      @Default([]) List<String> playedVideos,
      required ListQueue<String> playQueue,
      @Default(false) bool isAudio,

      // playing video data
      @Default(false) bool isPip,
      @Default(Offset.zero) Offset offset,
      Duration? startAt,
      @Default(Duration.zero) Duration position,
      @Default(Duration.zero) Duration bufferedPosition,
      @Default(false) bool isPlaying,
      @Default(1.0) double speed,

      // events
      // command we send down the stack, namely video / audio player
      MediaCommand? mediaCommand,

      // events we receive from bottom of stack
      @Default(MediaEvent(state: MediaState.idle)) MediaEvent mediaEvent,

      // sponsor block variables
      @Default([]) List<Pair<int>> sponsorSegments,
      @Default(Pair(0, 0)) Pair<int> nextSegment,

      // step in seconds when fast forawrd or fast rewind
      @Default(defaultStep) int forwardStep,
      @Default(defaultStep) int rewindStep,
      @Default(0) int totalFastForward,
      @Default(0) int totalRewind,
      @Default(Orientation.portrait) Orientation orientation}) = _PlayerState;

  bool get hasVideo =>
      currentlyPlaying != null || offlineCurrentlyPlaying != null;

  bool get hasQueue => offlineVideos.length > 1 || videos.length > 1;

  const PlayerState._();

//
  static PlayerState init(List<Video>? videos) {
    return PlayerState(videos: videos ?? [], playQueue: ListQueue.from([]));
  }
}
