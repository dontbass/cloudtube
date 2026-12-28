import 'dart:async';

import 'perf.dart';
import 'direct.dart';
import 'package:cloudtube/globals.dart';
import 'package:cloudtube/utils/models/paginated_list.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:cloudtube/videos/views/components/video_list.dart';
import 'package:flutter/material.dart';

import 'server_caps.dart';
import 'theme.dart';
import 'yt_account.dart' show ctYtRefreshToken;
import 'yt_sync.dart';
import '../main.dart' show isTv;
import 'package:auto_route/auto_route.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../player/states/player.dart';
import '../router.dart';
import '../videos/views/components/compact_video.dart';
import 'platform.dart' show ctDesktop;

/// Вкладки как в приложении YouTube: Главная · Shorts · Музыка · Сейчас в эфире …
/// «Главная» — наша лента /api/v1/popular, остальное — разделы сервиса ленты (поиск q=ct:<раздел>).
class CtSection {
  final String id;
  final String label;

  const CtSection(this.id, this.label);
}

const ctSections = <CtSection>[
  CtSection('', 'Главная'),
  CtSection('music', 'Музыка'),
  CtSection('live', 'Сейчас в эфире'),
  CtSection('news', 'Новости'),
  CtSection('sport', 'Спорт'),
  CtSection('gaming', 'Видеоигры'),
  CtSection('podcasts', 'Подкасты'),
  CtSection('movies', 'Фильмы'),
];

/// [fill] — догружать первую страницу до ~24 роликов (для сетки; рядам ТВ не нужно — быстрее старт).
/// [delay] — отложить первую загрузку (ряды разделов ТВ не мешают главной ленте).
/// Первая страница «Главной» загружена (или не удалась).
final ctHomeReady = Completer<void>();

PaginatedList<Video> ctSectionList(String id, {bool fill = true, Duration delay = Duration.zero}) {
  // «Главная»: на сервере с дополнениями /api/v1/popular — персональная лента;
  // на обычном Invidious «популярное» часто выключено — тогда тренды.
  if (id.isEmpty && ctDirectActive) {
    // без сервера: «Главная» — бесконечная подборка поиском
    return CtPagedList<Video>((page) async {
      try {
        return await service.search('ct:home', page: page).then((r) => r.videos);
      } finally {
        if (page == 1 && !ctHomeReady.isCompleted) {
          ctHomeReady.complete();
          CtPerf.firstVideos();
        }
      }
    }, fill: fill);
  }
  if (id.isEmpty && !ctDirectActive && (ctYtRefreshToken?.isNotEmpty ?? false)) {
    // свой сервер + вход в аккаунт YouTube: «Главная» — рекомендации аккаунта, как на ТВ;
    // не получилось — обычная лента сервера
    return CtPagedList<Video>((page) async {
      try {
        final r = await ctYtAccountHome(page);
        if (r.isNotEmpty || page > 1) return r.map(Video.fromJson).toList();
      } catch (_) {
        if (page > 1) return <Video>[];
      } finally {
        if (page == 1 && !ctHomeReady.isCompleted) {
          ctHomeReady.complete();
          CtPerf.firstVideos();
        }
      }
      try {
        final l = await service.getPopular();
        if (l.isNotEmpty) return l;
      } catch (_) {}
      return service.getTrending();
    }, fill: fill);
  }
  if (id.isEmpty) {
    return SingleEndpointList<Video>(() async {
      try {
        final l = await service.getPopular();
        if (l.isNotEmpty) return l;
      } catch (_) {
      } finally {
        if (!ctHomeReady.isCompleted) {
          ctHomeReady.complete();
          CtPerf.firstVideos();
        }
      }
      return service.getTrending();
    });
  }
  return CtPagedList<Video>((page) async {
    if (page == 1 && delay > Duration.zero) {
      // ряды разделов ТВ ждут «Главную» (не больше 4 с) — она появляется первой и быстро,
      // без борьбы за сеть с шестью рядами сразу
      await ctHomeReady.future.timeout(const Duration(seconds: 4), onTimeout: () {});
      await Future.delayed(delay);
    }
    final addons = await CtServer.hasAddons();
    return addons || ctDirectActive
        ? service.search('ct:$id', page: page).then((r) => r.videos)
        : CtServer.fallbackSection(id, page);
  }, fill: fill);
}

class CtHomeFeed extends StatefulWidget {
  final int initialIndex;

  const CtHomeFeed({super.key, this.initialIndex = 0});

  @override
  State<CtHomeFeed> createState() => _CtHomeFeedState();
}

class _CtHomeFeedState extends State<CtHomeFeed> {
  late int index = widget.initialIndex;

  /// Полосу «Продолжить просмотр» закрыли крестиком (до перезапуска).
  static bool _continueClosed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final section = ctSections[index];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 44,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            itemCount: ctSections.length,
            itemBuilder: (context, i) {
              final on = i == index;
              return InkWell(
                onTap: () => setState(() => index = i),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                          color: on ? CtColors.red : Colors.transparent, width: 3),
                    ),
                  ),
                  child: Text(
                    ctSections[i].label,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: on ? colors.onSurface : colors.onSurfaceVariant),
                  ),
                ),
              );
            },
          ),
        ),
        // недосмотренное из истории аккаунта YouTube — над «Главной»
        if (index == 0 && CtYtSync.enabled && !_continueClosed && !isTv)
          _CtContinueStrip(onClose: () => setState(() => _continueClosed = true)),
        Expanded(
          child: VideoList<Video>(
            key: ValueKey('ct-section-${section.id}'),
            animateDownload: true,
            paginatedVideoList: ctSectionList(section.id),
          ),
        ),
      ],
    );
  }
}


/// Постраничный список: следующая страница грузится, пока сервер отдаёт хоть что-то
/// (у Clipious список обрывался, если страница короче 24 — у YouTube их по ~20).
class CtPagedList<T> extends PaginatedList<T> {
  final Future<List<T>> Function(int page) fetch;
  int page = 1;
  bool hasMore = true;
  final bool fill;

  CtPagedList(this.fetch, {this.fill = true});

  @override
  bool getHasMore() => hasMore;

  @override
  Future<List<T>> getItems() async {
    final list = await fetch(page);
    hasMore = list.isNotEmpty && page < 30;
    // первая порция должна заполнить экран (иначе прокрутки нет и следующая страница не грузится)
    var extra = 0;
    while (fill && page == 1 + extra && list.length < 24 && hasMore && extra < 3) {
      extra++;
      try {
        final more = await fetch(page + extra);
        if (more.isEmpty) break;
        list.addAll(more);
      } catch (_) {
        break;
      }
    }
    page += extra;
    return list;
  }

  @override
  Future<List<T>> getMoreItems() async {
    page++;
    try {
      return await getItems();
    } catch (e) {
      page--;
      rethrow;
    }
  }

  @override
  bool hasRefresh() => true;

  @override
  Future<List<T>> refresh() async {
    page = 1;
    hasMore = true;
    return getItems();
  }
}


/// Полоса «Продолжить просмотр» над «Главной» (телефон, планшет): недосмотренное из истории
/// аккаунта YouTube, в том числе начатое на ТВ. Пустая — не показывается; крестик — скрыть.
class _CtContinueStrip extends StatefulWidget {
  final VoidCallback onClose;

  const _CtContinueStrip({required this.onClose});

  @override
  State<_CtContinueStrip> createState() => _CtContinueStripState();
}

class _CtContinueStripState extends State<_CtContinueStrip> {
  late final Future<List<Video>> _videos =
      CtYtSync.continueWatching().catchError((Object _) => const <Video>[]);

  void _open(BuildContext context, Video v) {
    if (isTv || ctDesktop) {
      AutoRouter.of(context).push(VideoRoute(videoId: v.videoId));
    } else {
      context.read<PlayerCubit>().playVideo([v]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FutureBuilder<List<Video>>(
      future: _videos,
      builder: (context, snap) {
        final list = snap.data ?? const <Video>[];
        if (list.isEmpty) return const SizedBox.shrink();
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Row(children: [
              Expanded(
                child: Text('Продолжить просмотр',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(color: colors.onSurfaceVariant)),
              ),
              IconButton(
                tooltip: 'Скрыть',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: widget.onClose,
              ),
            ]),
          ),
          // компактно: маленькая картинка и название рядом — полоса вдвое ниже прежней,
          // а названия видны лучше (раньше большие превью занимали полэкрана)
          SizedBox(
            height: compactVideoHeight + 8,
            child: LayoutBuilder(builder: (context, c) {
              final w = (c.maxWidth * 0.82).clamp(240.0, 340.0);
              return ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemCount: list.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) => SizedBox(
                  width: w,
                  child: CompactVideo(video: list[i], onTap: () => _open(context, list[i])),
                ),
              );
            }),
          ),
        ]);
      },
    );
  }
}
