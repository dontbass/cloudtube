import 'package:cloudtube/cloudtube/direct.dart' show ctDirectActive;
import 'package:cloudtube/cloudtube/nodpi.dart';
import 'package:cloudtube/cloudtube/trace.dart';
import 'package:cloudtube/cloudtube/theme.dart';
import 'package:auto_route/auto_route.dart';
import 'package:cloudtube/router.dart';
import 'package:cloudtube/utils.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:cloudtube/videos/states/video_in_list.dart';
import 'package:duration/duration.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cloudtube/l10n/generated/app_localizations.dart';

import '../../../../globals.dart';
import '../../components/video_thumbnail.dart';
import '../../../../cloudtube/tv_channels.dart';
import '../../../../cloudtube/prefetch.dart';
import '../../../../cloudtube/avatars.dart';

/// Удерживается ли ОК (пришли повторы клавиши) — тогда на отпускании открываем меню.
bool _ctOkHeld = false;

class TvVideoItem extends StatelessWidget {
  final Video video;
  final bool autoFocus;
  final void Function(bool focus)? onFocusChange;
  final Function(BuildContext context, Video video)? onSelect;

  /// Плотная сетка (5 в ряд): без фиксированных пропорций карточки, мельче текст.
  final bool compact;

  const TvVideoItem(
      {super.key,
      required this.video,
      required this.autoFocus,
      this.onSelect,
      this.onFocusChange,
      this.compact = false});

  void _play(BuildContext context, Video e) {
    if (onSelect != null) {
      onSelect!(context, e);
    } else if (!(video.isUpcoming ?? false)) {
      // как в YouTube на ТВ: выбор ролика сразу запускает просмотр
      CtTrace.start('ТВ: открываю ${e.videoId} · источник: ${ctDirectActive ? 'YouTube напрямую' : 'свой сервер'}'
          ' · обход: ${CtNoDpi.mode == 0 ? 'выкл' : ctDpiStrategy(CtNoDpi.mode).title}');
      AutoRouter.of(context).push(TvPlayerRoute(videos: [e]));
    }
  }

  Future<void> _menu(BuildContext context, Video e) async {
    var ch = e.authorId ?? '';
    // в ленте аккаунта YouTube у плиток нет id канала — узнаём по ролику
    if (ch.isEmpty) ch = await CtVideoChannel.of(e.videoId) ?? '';
    if (!context.mounted) return;
    await ctShowTvVideoMenu(context,
        title: e.title ?? '',
        author: e.author ?? '',
        channelId: ch,
        videoId: e.videoId,
        onPlay: () => _play(context, e));
  }

  /// ОК — смотреть; долгое нажатие ОК или кнопка «Меню» — меню (канал, подписка).
  /// Меню открываем на отпускании, чтобы это же нажатие не сработало в меню.
  KeyEventResult openVideo(BuildContext context, Video e, FocusNode node, KeyEvent event) {
    final ok = isOk(event.logicalKey, physicalKeyboardKey: event.physicalKey);
    if (ok && event is KeyDownEvent) {
      _ctOkHeld = false;
      return KeyEventResult.handled;
    }
    if (ok && event is KeyRepeatEvent) {
      _ctOkHeld = true;
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent && (event.logicalKey == LogicalKeyboardKey.contextMenu || ok && _ctOkHeld)) {
      _ctOkHeld = false;
      if (!e.filtered) _menu(context, e);
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent && ok) {
      if (e.filtered) {
        context.read<VideoInListCubit>().showVideoDetails();
        return KeyEventResult.handled;
      }
      _play(context, e);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    TextTheme textTheme = Theme.of(context).textTheme;
    var locals = AppLocalizations.of(context)!;
    TextStyle filterStyle = (textTheme.bodySmall ?? const TextStyle())
        .copyWith(color: colors.secondary.withValues(alpha: 0.7));

    return BlocProvider(
      create: (context) =>
          VideoInListCubit(VideoInListState(video: video, offlineVideo: null)),
      child: BlocBuilder<VideoInListCubit, VideoInListState>(
        builder: (context, state) => DefaultTextStyle(
          style: compact
              ? textTheme.bodySmall!.copyWith(fontSize: 14, height: 1.25)
              : textTheme.bodyLarge!,
          child: Padding(
            padding: EdgeInsets.only(right: compact ? 0 : 8.0),
            child: Focus(
                onFocusChange: (f) {
                  onFocusChange?.call(f);
                  // задержались на плитке — заранее готовим запуск ролика
                  if (f) {
                    CtPrefetch.focus(video.videoId);
                  } else {
                    CtPrefetch.unfocus(video.videoId);
                  }
                },
                onKeyEvent: (node, event) =>
                    openVideo(context, state.video!, node, event),
                autofocus: autoFocus,
                child: Builder(builder: (ctx) {
                  final FocusNode focusNode = Focus.of(ctx);
                  final bool hasFocus = focusNode.hasFocus;
                  return GestureDetector(
                    child: AnimatedScale(
                      curve: Curves.easeInOutQuad,
                      duration: animationDuration ~/ 2,
                      scale: compact ? 1 : (hasFocus ? 1 : 0.9),
                      child: AnimatedContainer(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(15),
                            border: ctFocusBorder(colors, hasFocus),
                            // как в SmartTube: карточка на тёмной подложке, в фокусе — подсвечена
                            color: hasFocus
                                ? colors.primaryContainer
                                : (compact ? colors.surfaceContainerHigh : colors.primaryContainer.withValues(alpha: 0)),
                          ),
                          // быстрая подсветка — не отстаёт от быстрого перемещения по плиткам
                          duration: compact ? const Duration(milliseconds: 90) : animationDuration,
                          child: _CtAspect(
                            compact: compact,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.start,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                (state.video?.filtered ?? false)
                                    ? AspectRatio(
                                        aspectRatio: 16 / 9,
                                        child: Container(
                                          decoration: BoxDecoration(
                                            color: colors.secondaryContainer,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          padding: const EdgeInsets.all(5),
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceAround,
                                            children: [
                                              Text(
                                                locals.videoFiltered,
                                                style: filterStyle,
                                              ),
                                              ...video.matchedFilters
                                                  .map((e) => Text(
                                                        e.localizedLabel(
                                                            locals, context),
                                                        style: filterStyle,
                                                      )),
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 16.0),
                                                child: Text(
                                                  locals.videoFilterTapToReveal,
                                                  style: filterStyle,
                                                ),
                                              )
                                            ],
                                          ),
                                        ),
                                      )
                                    : VideoThumbnailView(
                                        videoId: video.videoId,
                                        thumbnails: video.thumbnails,
                                        child: Padding(
                                          padding: const EdgeInsets.all(8.0),
                                          child: Container(
                                            alignment: Alignment.bottomRight,
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: ((video.isUpcoming ??
                                                          false) &&
                                                      (video.premiereTimestamp !=
                                                          null))
                                                  ? [
                                                      Text(locals.premieresIn(prettyDuration(
                                                          DateTimeRange(
                                                                  end: DateTime
                                                                      .fromMillisecondsSinceEpoch(
                                                                          video.premiereTimestamp! *
                                                                              1000),
                                                                  start: DateTime
                                                                      .now())
                                                              .duration,
                                                          maxUnits: 1))),
                                                    ]
                                                  : [
                                                      if (state.progress >
                                                              0.05 &&
                                                          state.progress < 1)
                                                        Expanded(
                                                          child: Container(
                                                            margin:
                                                                const EdgeInsets
                                                                    .only(
                                                                    right: 8),
                                                            alignment: Alignment
                                                                .centerLeft,
                                                            height: 5,
                                                            width:
                                                                double.infinity,
                                                            decoration:
                                                                BoxDecoration(
                                                              color: colors
                                                                  .secondaryContainer,
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          20),
                                                            ),
                                                            child:
                                                                FractionallySizedBox(
                                                              widthFactor: state
                                                                  .progress,
                                                              heightFactor: 1,
                                                              child: Container(
                                                                decoration:
                                                                    BoxDecoration(
                                                                  color: state.progress ==
                                                                          1
                                                                      ? colors
                                                                          .primaryContainer
                                                                      : colors
                                                                          .primary,
                                                                  borderRadius:
                                                                      BorderRadius
                                                                          .circular(
                                                                              20),
                                                                ),
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      if (state.progress == 1)
                                                        Container(
                                                          margin:
                                                              const EdgeInsets
                                                                  .only(
                                                                  right: 8),
                                                          padding:
                                                              const EdgeInsets
                                                                  .all(5),
                                                          decoration: BoxDecoration(
                                                              color: colors
                                                                  .primaryContainer,
                                                              shape: BoxShape
                                                                  .circle),
                                                          child: Icon(
                                                            Icons.check,
                                                            size: 15,
                                                            color:
                                                                colors.primary,
                                                          ),
                                                        ),
                                                      if (video.lengthSeconds !=
                                                          null)
                                                        Container(
                                                          decoration: BoxDecoration(
                                                              color: Colors
                                                                  .black
                                                                  .withValues(
                                                                      alpha:
                                                                          0.5),
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          5)),
                                                          child: Padding(
                                                            padding:
                                                                const EdgeInsets
                                                                    .all(3.0),
                                                            child: Text(
                                                              prettyDurationCustom(
                                                                  Duration(
                                                                      seconds:
                                                                          video.lengthSeconds ??
                                                                              0)),
                                                              style: textTheme
                                                                  .bodySmall
                                                                  ?.copyWith(
                                                                      color: Colors
                                                                          .white),
                                                            ),
                                                          ),
                                                        ),
                                                    ],
                                            ),
                                          ),
                                        )),
                                Padding(
                                  padding: EdgeInsets.only(left: compact ? 4 : 8.0, top: compact ? 4 : 0),
                                  child: Text(
                                    (state.video?.filtered ?? false)
                                        ? '**********'
                                        : video.title ?? '',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: colors.primary),
                                  ),
                                ),
                                Padding(
                                  padding: EdgeInsets.only(left: compact ? 4 : 8.0),
                                  child: Text(
                                    video.author ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: colors.secondary, fontSize: compact ? 12.5 : null),
                                  ),
                                ),
                              ],
                            ),
                          )),
                    ),
                  );
                })),
          ),
        ),
      ),
    );
  }
}


/// Обычная карточка — пропорции 16:13; в плотной сетке высоту задаёт сама сетка.
class _CtAspect extends StatelessWidget {
  final bool compact;
  final Widget child;

  const _CtAspect({required this.compact, required this.child});

  @override
  Widget build(BuildContext context) =>
      compact ? child : AspectRatio(aspectRatio: 16 / 13, child: child);
}

/// Высота подписи компактной карточки ТВ (2 строки названия + автор + отступы).
const double ctTvCardTextH = 14 * 1.25 * 2 + 12.5 * 1.4 + 16;
