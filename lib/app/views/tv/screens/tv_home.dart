import 'package:cloudtube/cloudtube/clock.dart';
import 'package:cloudtube/cloudtube/tv_pins.dart';
import 'package:cloudtube/cloudtube/theme.dart';
import '../../../../cloudtube/updater.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cloudtube/l10n/generated/app_localizations.dart';
import 'package:cloudtube/app/states/tv_home.dart';
import 'package:cloudtube/globals.dart';
import 'package:cloudtube/settings/states/settings.dart';
import 'package:cloudtube/utils/models/paginated_list.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:cloudtube/utils/views/tv/components/tv_button.dart';
import 'package:cloudtube/utils/views/tv/components/tv_overscan.dart';
import 'package:cloudtube/videos/views/components/subscriptions.dart';
import 'package:cloudtube/videos/views/components/trending.dart';

import '../../../../home/models/db/home_layout.dart';
import '../../../../router.dart';
import '../../../../utils/views/components/app_icon.dart';
import '../../../../cloudtube/tv_nav.dart';
import 'package:cloudtube/utils/views/tv/components/tv_horizontal_item_list.dart';
import '../../../../cloudtube/home_feed.dart';
import '../../../../cloudtube/voice.dart';
import '../../../../cloudtube/yt_sync.dart';
import '../../../../cloudtube/yt_auth.dart';
import '../../../../cloudtube/yt_login.dart';
import '../../../../videos/views/components/popular.dart';
import '../../../states/app.dart';

GlobalKey popularTitle = GlobalKey(debugLabel: 'popular title');
GlobalKey subscriptionTitle = GlobalKey(debugLabel: 'subscription title');
DateTime _ctLastBack = DateTime(2000);
final _ctRowKeys = {for (final c in ctSections.skip(1)) c.id: GlobalKey(debugLabel: 'row ${c.id}')};

/// Ряды разделов (Музыка, Новости, Спорт…) под основными лентами стартового экрана.
List<Widget> _ctSectionRows(BuildContext context) {
  final textTheme = Theme.of(context).textTheme;
  final colors = Theme.of(context).colorScheme;
  return [
    for (final (i, c) in ctSections.skip(1).where((c) => c.id != 'movies').indexed)
      CtTvRow(
        child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            key: _ctRowKeys[c.id],
            padding: const EdgeInsets.only(top: 10.0, bottom: 6, left: 4),
            child: Text(c.label, style: textTheme.titleMedium!.copyWith(color: colors.onSurfaceVariant)),
          ),
          TvHorizontalVideoList(
            // разделы грузятся после главной и подписок, по очереди
            paginatedVideoList: ctSectionList(c.id, fill: false, delay: Duration(milliseconds: 100 + 250 * i)),
            autoFocusedIndex: -1,
          ),
        ],
      )),
  ];
}
GlobalKey trendingTitle = GlobalKey(debugLabel: 'trending title');

@RoutePage()
class TvHomeScreen extends StatelessWidget {
  const TvHomeScreen({super.key});

  openSettings(BuildContext context) {
    AutoRouter.of(context).push(const TVSettingsRoute());
  }

  openPopular(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    AutoRouter.of(context).push(TvGridRoute(
        paginatedVideoList: ctSectionList(''),
        title: locals.home));
  }

  openTrending(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    AutoRouter.of(context).push(TvGridRoute(
        paginatedVideoList: SingleEndpointList(service.getTrending),
        title: locals.trending));
  }

  openSubscriptions(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    AutoRouter.of(context).push(TvGridRoute(
        paginatedVideoList: SubscriptionVideoList(),
        title: locals.subscriptions,
        showChannels: true));
  }

  openSearch(BuildContext context) => _ctOpenSearch(context);

  openPlaylists(BuildContext context) {
    AutoRouter.of(context).push(TvPlaylistGridRoute(
        playlistList: SingleEndpointList(service.getUserPlaylists)));
  }

  @override
  Widget build(BuildContext context) {
    TextTheme textTheme = Theme.of(context).textTheme;
    return _CtTvStartup(
      child: PopScope(
      // выход из приложения — двойным «Назад», как в SmartTube
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final now = DateTime.now();
        if (now.difference(_ctLastBack) < const Duration(milliseconds: 2500)) {
          SystemNavigator.pop();
          return;
        }
        _ctLastBack = now;
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(
              content: Text('Нажмите «Назад» ещё раз для выхода', textAlign: TextAlign.center),
              behavior: SnackBarBehavior.floating,
              width: 420,
              duration: Duration(milliseconds: 2500)));
      },
      child: Shortcuts(
      shortcuts: <LogicalKeySet, Intent>{
        LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, e) {
          if (e is KeyDownEvent && CtVoice.isVoiceKey(e.logicalKey)) {
            _ctOpenSearch(node.context ?? context, voice: true);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: BlocProvider(
        create: (BuildContext context) => TvHomeCubit(false),
        child: Scaffold(
          body: BlocBuilder<TvHomeCubit, bool>(builder: (context, homeState) {
            var homeCubit = context.read<TvHomeCubit>();
            var appLayout =
                context.select((SettingsCubit value) => value.state.appLayout);
            var isLoggedIn =
                context.select((AppCubit value) => value.isLoggedIn);
            var allowedPages = appLayout
                .where((element) => element.isPermitted(context, isLoggedIn))
                .toList();
            return BlocBuilder<AppCubit, AppState>(
                buildWhen: (previous, current) {
              return previous.server != current.server;
            }, builder: (context, state) {
              return DefaultTextStyle(
                style: textTheme.bodyLarge!,
                child: Stack(
                  children: [
                    Positioned.fill(
                      // CloudTube: стрелка влево у левого края открывает боковое меню
                      // ленты — отдельный виджет: открытие меню и переходы по нему больше не
                      // перерисовывают все ряды с картинками (раньше это давало подтормаживания)
                      child: const _CtTvRows(),
                    ),
                    Positioned(
                      left: 0, top: 0, bottom: 0,
                      // меню как у YouTube: слева всегда видна колонка иконок,
                      // стрелка «влево» с края лент раскрывает её с подписями поверх лент
                      child: _CtTvMenu(
                        expanded: homeState,
                        pages: allowedPages,
                        onFocus: homeCubit.menuItemFocusChanged,
                        onPage: (context, e) {
                          switch (e) {
                            case HomeDataSource.search:
                              openSearch(context);
                            case HomeDataSource.subscription:
                              openSubscriptions(context);
                            case HomeDataSource.playlist:
                              openPlaylists(context);
                            case HomeDataSource.trending:
                              openTrending(context);
                            case HomeDataSource.popular:
                              openPopular(context);
                            default:
                              break;
                          }
                        },
                        onSettings: openSettings,
                      ),
                    ),
                    // справа вверху — логотип и часы (как у YouTube на ТВ логотип в углу)
                    Positioned(
                      top: 20,
                      right: 36,
                      child: IgnorePointer(
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const CtClock(),
                          const SizedBox(width: 16),
                          const AppIcon(width: 30, height: 30),
                        ]),
                      ),
                    ),
                  ],
                ),
              );
            });
          }),
        ),
      ),
    ))));
  }
}

/// Ряды стартового экрана ТВ (перерисовываются только при смене раскладки, входа или сервера).
class _CtTvRows extends StatelessWidget {
  const _CtTvRows();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final locals = AppLocalizations.of(context)!;
    final homeCubit = context.read<TvHomeCubit>();
    final appLayout = context.select((SettingsCubit value) => value.state.appLayout);
    final isLoggedIn = context.select((AppCubit value) => value.isLoggedIn);
    context.select((AppCubit value) => value.state.server);
    final allowedPages = appLayout.where((element) => element.isPermitted(context, isLoggedIn)).toList();
    return Focus(
                      focusNode: ctTvContentArea,
                      canRequestFocus: false,
                      skipTraversal: true,
                      child: CtTvLeftEdge(
                      popRoute: false,
                      // terrible work around to be able to scroll to all the global keys
                      child: SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.only(
                              top: TvOverscan.vertical,
                              bottom: TvOverscan.vertical,
                              right: TvOverscan.horizontal,
                              // слева всегда видна колонка иконок меню
                              left: ctTvRailWidth),
                          child: ListView(
                            controller: homeCubit.scrollController,
                            physics: const NeverScrollableScrollPhysics(),
                            shrinkWrap: true,
                            // crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // поиск с микрофоном вверху главной, как у YouTube
                              const _CtTvSearchBar(),
                              // недосмотренное из истории аккаунта YouTube (вход в YouTube)
                              if (CtYtSync.enabled) const _CtTvContinueRow(),
                              ...allowedPages
                                .where((e) =>
                                    e == HomeDataSource.subscription ||
                                    e == HomeDataSource.trending ||
                                    e == HomeDataSource.popular)
                                .indexed
                                .map((r) {
                              final (i, e) = r;
                              GlobalKey? key = switch (e) {
                                (HomeDataSource.popular) => popularTitle,
                                (HomeDataSource.subscription) =>
                                  subscriptionTitle,
                                (HomeDataSource.trending) => trendingTitle,
                                (_) => null,
                              };

                              return CtTvRow(
                                // верхний ряд не прячет строку поиска над собой
                                toTop: i == 0,
                                child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    key: key,
                                    padding: const EdgeInsets.only(top: 10.0, bottom: 6, left: 4),
                                    child: Text(e.getLabel(locals),
                                        style: textTheme.titleMedium!.copyWith(color: colors.onSurfaceVariant)),
                                  ),
                                  switch (e) {
                                    (HomeDataSource.popular) => const Popular(),
                                    (HomeDataSource.subscription) => const Subscriptions(),
                                    (HomeDataSource.trending) => const Trending(),
                                    (_) => const SizedBox.shrink(),
                                  }
                                ],
                              ));
                            }),
                              // ещё ленты разделов, как в SmartTube: экран заполнен, вниз — новые ряды
                              ..._ctSectionRows(context),
                            ],
                          ),
                        ),
                      )));
  }
}

class MenuItemText extends StatelessWidget {
  final String text;
  final TextStyle? style;

  const MenuItemText(this.text, {super.key, this.style});

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      // компактное меню: всё, включая «Вход в YouTube», помещается в одну строку
      style: style ?? const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.fade,
    )
        .animate()
        .fadeIn(delay: const Duration(milliseconds: 50), duration: const Duration(milliseconds: 110))
        .slideX(curve: Curves.easeOutCubic, duration: const Duration(milliseconds: 160));
  }
}


/// Проверка обновления приложения после запуска (как на телефоне).
class _CtTvStartup extends StatefulWidget {
  final Widget child;

  const _CtTvStartup({required this.child});

  @override
  State<_CtTvStartup> createState() => _CtTvStartupState();
}

class _CtTvStartupState extends State<_CtTvStartup> {
  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(seconds: 5), () {
      if (mounted) CtUpdater.check(context);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}


/// Область бокового меню ТВ (чтобы открыть его стрелкой влево с левого края контента).
final ctTvMenuScope = FocusScopeNode(debugLabel: 'ct-tv-menu');

/// Ролик, с которого ушли в меню (чтобы стрелкой вправо вернуться к нему).
FocusNode? ctTvLastContent;

/// Область лент стартового экрана.
final ctTvContentArea = FocusNode(debugLabel: 'ct-tv-content', canRequestFocus: false, skipTraversal: true);

/// Первый видимый ролик (верхний ряд, левее всех).
FocusNode? ctTvFirstVisibleContent() {
  FocusNode? best;
  for (final n in ctTvContentArea.descendants) {
    if (n is FocusScopeNode || !n.canRequestFocus || n.skipTraversal || n.context == null) continue;
    final r = n.rect;
    if (r.isEmpty || r.bottom < 0) continue;
    if (best == null ||
        r.top < best.rect.top - 8 ||
        ((r.top - best.rect.top).abs() <= 8 && r.left < best.rect.left)) {
      best = n;
    }
  }
  return best;
}

/// Пункт «Главная» в меню ТВ: на него встаёт фокус при первом открытии меню.
final ctTvMenuHome = FocusNode(debugLabel: 'ct-tv-menu-home');

void ctOpenTvMenu() {
  if (ctTvMenuScope.focusedChild != null) {
    ctTvMenuScope.focusedChild!.requestFocus();
  } else if (ctTvMenuHome.context != null && ctTvMenuHome.canRequestFocus) {
    ctTvMenuHome.requestFocus();
  } else {
    // закрытое меню исключено из обхода стрелками — фокусируем первый пункт напрямую
    final first = ctTvMenuScope.descendants
        .where((n) => n is! FocusScopeNode && n.canRequestFocus && n.context != null)
        .firstOrNull;
    if (first != null) {
      first.requestFocus();
    } else {
      ctTvMenuScope.requestFocus();
    }
  }
}


/// Открыть поиск на ТВ; [voice] — сразу голосовой ввод.
void _ctOpenSearch(BuildContext context, {bool voice = false}) {
  if (voice) CtVoice.requestOnOpen();
  AutoRouter.of(context).push(const TvSearchRoute());
}

/// Ширина свёрнутого меню ТВ — колонки иконок, которая всегда видна слева.
const ctTvRailWidth = 88.0;

/// Ширина раскрытого меню (с подписями).
const _ctTvMenuWidth = 300.0;

/// Отступ пунктов меню от левого края: иконка встаёт по центру свёрнутой колонки.
const _ctTvMenuPad = 20.0;

/// Боковое меню главного экрана ТВ, как у YouTube: свёрнутое — колонка иконок без фона,
/// раскрытое (фокус в меню) — панель с подписями поверх лент.
/// Сверху — вход в аккаунт, затем разделы (поиск первым), закреплённые каналы, внизу настройки.
class _CtTvMenu extends StatelessWidget {
  final bool expanded;
  final List<HomeDataSource> pages;
  final void Function(bool focus) onFocus;
  final void Function(BuildContext context, HomeDataSource page) onPage;
  final void Function(BuildContext context) onSettings;

  const _CtTvMenu({
    required this.expanded,
    required this.pages,
    required this.onFocus,
    required this.onPage,
    required this.onSettings,
  });

  /// Стрелка вправо из меню — обратно к роликам, туда, откуда пришли.
  KeyEventResult _keys(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.arrowRight) return KeyEventResult.ignored;
    final back = ctTvLastContent;
    if (back != null && back.context != null && back.canRequestFocus) {
      back.requestFocus();
      return KeyEventResult.handled;
    }
    // некуда вернуться (вернулись с другого экрана, старт приложения) — первый видимый ролик
    final first = ctTvFirstVisibleContent();
    if (first != null) {
      first.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final locals = AppLocalizations.of(context)!;
    final panel = ctIsGlass(colors) ? ctGlassPanel(colors) : colors.surfaceContainer.withValues(alpha: 0.97);
    // поиск — первым пунктом, остальные разделы — в порядке из настроек
    final ordered = [
      ...pages.where((e) => e == HomeDataSource.search),
      ...pages.where((e) => e != HomeDataSource.search),
    ];

    Widget item(IconData icon, String label, void Function(BuildContext) onPressed, {bool current = false}) =>
        _CtTvMenuItem(
          // первое открытие меню — фокус на текущем разделе (главной), а не на верхнем пункте
          focusNode: current ? ctTvMenuHome : null,
          icon: icon,
          label: label,
          expanded: expanded,
          current: current,
          onFocus: onFocus,
          onPressed: onPressed,
        );

    return AnimatedContainer(
      width: expanded ? _ctTvMenuWidth : ctTvRailWidth,
      duration: animationDuration ~/ 2,
      curve: Curves.easeInOutQuad,
      decoration: BoxDecoration(
        // свёрнутое — без фона, как у YouTube; раскрытое — панель поверх лент
        color: expanded ? panel : panel.withValues(alpha: 0),
        boxShadow: [BoxShadow(blurRadius: 24, color: Colors.black.withValues(alpha: expanded ? 0.54 : 0))],
      ),
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: _ctTvMenuWidth,
          maxWidth: _ctTvMenuWidth,
          child: Padding(
            padding: const EdgeInsets.only(
                top: TvOverscan.vertical, bottom: TvOverscan.vertical, left: _ctTvMenuPad, right: 12),
            child: FocusScope(
              // свёрнутое меню не участвует в переходах стрелками: «влево» по роликам ведёт
              // к соседнему ролику, а меню открывается только с края ряда
              node: ctTvMenuScope..descendantsAreTraversable = expanded,
              skipTraversal: true,
              onKeyEvent: _keys,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // вход в YouTube — как в SmartTube, в обоих режимах (со своим сервером личное — из аккаунта)
                item(
                  CtYtAuth.signedIn ? Icons.account_circle : Icons.account_circle_outlined,
                  CtYtAuth.signedIn ? 'Аккаунт YouTube' : 'Вход в YouTube',
                  (context) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CtYtLoginScreen())),
                ),
                const SizedBox(height: 16),
                // разделов и закреплённых каналов может быть много — середина прокручивается
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      for (final e in ordered)
                        item(e.getIcon(), e.getLabel(locals), (context) => onPage(context, e),
                            current: e == HomeDataSource.popular),
                      // список «Смотреть позже» аккаунта YouTube
                      if (CtYtSync.enabled)
                        item(
                            Icons.watch_later_outlined,
                            'Смотреть позже',
                            (context) => AutoRouter.of(context).push(TvGridRoute(
                                paginatedVideoList: CtPagedList<Video>(CtYtSync.watchLaterPage),
                                title: 'Смотреть позже'))),
                      // закреплённые каналы и плейлисты (кнопка «Закрепить в меню» на их экранах)
                      ValueListenableBuilder<List<CtTvPin>>(
                        valueListenable: CtTvPins.list,
                        builder: (context, pins, _) => pins.isEmpty
                            ? const SizedBox.shrink()
                            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 6),
                                  child: SizedBox(
                                    width: expanded ? _ctTvMenuWidth - _ctTvMenuPad - 12 : 48,
                                    child: Divider(height: 1, color: colors.outlineVariant),
                                  ),
                                ),
                                for (final p in pins)
                                  item(p.isChannel ? Icons.account_circle_outlined : Icons.playlist_play_rounded,
                                      p.name, (context) => CtTvPins.open(context, p)),
                              ]),
                      ),
                    ]),
                  ),
                ),
                const SizedBox(height: 8),
                item(Icons.settings_outlined, locals.settings, onSettings),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Пункт меню ТВ: круглая кнопка с иконкой; в раскрытом меню — во всю ширину с подписью.
class _CtTvMenuItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool expanded;

  /// Текущий раздел (главная) — иконка ярче остальных, как у YouTube.
  final bool current;
  final void Function(bool focus) onFocus;
  final void Function(BuildContext context) onPressed;
  final FocusNode? focusNode;

  const _CtTvMenuItem({
    this.focusNode,
    required this.icon,
    required this.label,
    required this.expanded,
    required this.current,
    required this.onFocus,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: TvButton(
        focusNode: focusNode,
        onFocusChanged: onFocus,
        onPressed: onPressed,
        unfocusedColor: colors.secondaryContainer.withValues(alpha: 0),
        builder: (context, hasFocus) {
          // в фокусе цвет задаёт сама кнопка; без фокуса текущий раздел — ярче
          final color = hasFocus ? null : (current ? colors.onSurface : colors.onSurfaceVariant);
          return SizedBox(
            width: expanded ? _ctTvMenuWidth - _ctTvMenuPad - 12 : 48,
            height: 48,
            child: Row(children: [
              SizedBox(width: 48, child: Icon(icon, size: 26, color: color)),
              if (expanded)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10, right: 12),
                    child: MenuItemText(label,
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                            color: color)),
                  ),
                ),
            ]),
          );
        },
      ),
    );
  }
}

/// Строка «Поиск» с микрофоном вверху главной ТВ. Микрофон виден, только если на приставке
/// есть распознавание речи.
class _CtTvSearchBar extends StatelessWidget {
  const _CtTvSearchBar();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final bg = colors.surfaceContainerHighest.withValues(alpha: 0.85);
    return CtTvRow(
      toTop: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 10, left: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          ValueListenableBuilder<bool>(
            valueListenable: CtVoice.available,
            builder: (context, ok, _) => !ok
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(right: 14),
                    child: TvButton(
                      unfocusedColor: bg,
                      onPressed: (context) => _ctOpenSearch(context, voice: true),
                      child: const SizedBox(width: 52, height: 52, child: Icon(Icons.mic_none_rounded, size: 28)),
                    ),
                  ),
          ),
          TvButton(
            unfocusedColor: bg,
            onPressed: (context) => _ctOpenSearch(context),
            child: SizedBox(
              // уже экрана с крупным масштабом: справа остаётся место для часов и логотипа
              width: 440,
              height: 52,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: Row(children: [
                  const Icon(Icons.search_rounded, size: 26),
                  const SizedBox(width: 14),
                  Text('Поиск', style: textTheme.titleMedium),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}


/// Ряд «Продолжить просмотр» на главной ТВ: недосмотренное из истории аккаунта YouTube —
/// в том числе начатое на телефоне или в официальном приложении. Пустой — не показывается.
class _CtTvContinueRow extends StatefulWidget {
  const _CtTvContinueRow();

  @override
  State<_CtTvContinueRow> createState() => _CtTvContinueRowState();
}

class _CtTvContinueRowState extends State<_CtTvContinueRow> {
  late final Future<List<Video>> _videos =
      CtYtSync.continueWatching().catchError((Object _) => const <Video>[]);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return FutureBuilder<List<Video>>(
      future: _videos,
      builder: (context, snap) {
        final list = snap.data ?? const <Video>[];
        if (list.isEmpty) return const SizedBox.shrink();
        return CtTvRow(
          toTop: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 10.0, bottom: 6, left: 4),
                child: Text('Продолжить просмотр',
                    style: textTheme.titleMedium!.copyWith(color: colors.onSurfaceVariant)),
              ),
              TvHorizontalVideoList(
                paginatedVideoList: SingleEndpointList<Video>(() async => list),
                autoFocusedIndex: -1,
              ),
            ],
          ),
        );
      },
    );
  }
}
