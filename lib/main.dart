import 'package:cloudtube/cloudtube/yt_tv_player.dart';
import 'package:cloudtube/cloudtube/frame_stats.dart';
import 'package:river_player/river_player.dart' show RiverSurface;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:cloudtube/cloudtube/trace.dart';
import 'package:cloudtube/cloudtube/backup.dart';
import 'package:cloudtube/cloudtube/nodpi.dart';
import 'package:cloudtube/cloudtube/tv_scale.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:cloudtube/settings/models/db/server.dart';
import 'package:cloudtube/cloudtube/direct.dart';
import 'package:cloudtube/cloudtube/yt_auth.dart';
import 'package:cloudtube/cloudtube/yt_cookies.dart';
import 'package:cloudtube/cloudtube/platform.dart';
import 'package:cloudtube/cloudtube/desktop_player.dart';
import 'dart:async';
import 'dart:io';

import 'cloudtube/voice.dart';
import 'cloudtube/nodpi_guard.dart';
import 'cloudtube/yt_sync.dart';
import 'app/views/tv/screens/tv_home.dart' show ctOpenTvMenu;
import 'cloudtube/sponsor_toast.dart';
import 'cloudtube/yt_fast.dart';
import 'cloudtube/tv_nav.dart';
import 'cloudtube/tv_mouse.dart';
import 'cloudtube/perf.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'cloudtube/updater.dart' show ctWinFinishUpdate;
import 'package:cloudtube/cloudtube/theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:cloudtube/l10n/generated/app_localizations.dart';
import 'package:cloudtube/app/states/app.dart';
import 'package:cloudtube/downloads/states/download_manager.dart';
import 'package:cloudtube/globals.dart';
import 'package:cloudtube/home/models/db/home_layout.dart';
import 'package:cloudtube/http_overrides.dart';
import 'package:cloudtube/media_handler.dart';
import 'package:cloudtube/notifications/notifications.dart';
import 'package:cloudtube/player/states/player.dart';
import 'package:cloudtube/router.dart';
import 'package:cloudtube/settings/models/db/settings.dart';
import 'package:cloudtube/videos/models/sponsor_segment_types.dart';
import 'package:cloudtube/settings/states/settings.dart';
import 'package:cloudtube/utils.dart';
import 'package:cloudtube/utils/sembast_sqflite_database.dart';
import 'package:cloudtube/workmanager.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'settings/models/db/app_logs.dart';
import 'cloudtube/prefs.dart';
import 'cloudtube/compact.dart';

const brandColor = Color(0xFF4f0096);

final scaffoldKey = GlobalKey<ScaffoldMessengerState>();

/// Сообщение внизу экрана; если интерфейс ещё не готов (идёт запуск) — чуть позже.
void _ctShowMessage(String text, [int tries = 0]) {
  final m = scaffoldKey.currentState;
  if (m != null) {
    m.showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 8)));
  } else if (tries < 30) {
    Future.delayed(const Duration(seconds: 1), () => _ctShowMessage(text, tries + 1));
  }
}
bool isTv = false;

late MediaHandler mediaHandler;

final Logger log = Logger('main');
final _ctLogQueue = <AppLog>[];
Timer? _ctLogFlush;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Windows: запуск новой версии, чтобы заменить файл старой (обновление) — без интерфейса
  if (await ctWinFinishUpdate(args)) return;
  CtPerf.appStarted();
  Logger.root.level =
      kDebugMode ? Level.FINEST : Level.INFO; // defaults to Level.INFO
  Logger.root.onRecord.listen((record) async {
    debugPrint(
        '[${record.level.name}] [${record.loggerName}] ${record.message}');
    // предупреждения и ошибки — в журнал воспроизведения (виден на ТВ)
    if (record.level >= Level.WARNING || record.loggerName == 'VideoPlayerCubit' || record.loggerName.contains('Player')) {
      if (record.level >= Level.INFO) {
        CtTrace.note('[${record.loggerName}] ${record.message}${record.error != null ? ' — ${record.error}' : ''}');
      }
    }
    // we don't want debug
    // в базу — пачками раз в 15 с, а не по записи на каждое сообщение (на ТВ это тормозило запуск)
    if (record.level == Level.INFO || record.level == Level.SEVERE) {
      _ctLogQueue.add(AppLog(
          logger: record.loggerName,
          level: record.level.name,
          time: record.time,
          message: record.message,
          stacktrace: record.stackTrace?.toString()));
      _ctLogFlush ??= Timer(const Duration(seconds: 15), () async {
        _ctLogFlush = null;
        final batch = List.of(_ctLogQueue);
        _ctLogQueue.clear();
        for (final l in batch.skip(batch.length > 200 ? batch.length - 200 : 0)) {
          try {
            await db.insertLogs(l);
          } catch (_) {}
        }
      });
    }
  });

  HttpOverrides.global = MyHttpOverrides();

  if (ctDesktop) CtDesktopPlayer.ensureInitialized();
  await ctInitDesktopCerts();

  packageInfo = await PackageInfo.fromPlatform();
  db = await SembastSqfDb.create();
  try {
    await fileDb.syncWithDb().timeout(const Duration(seconds: 3));
  } catch (_) {}

  // CloudTube: по умолчанию — проксировать видео через сервер и все категории SponsorBlock
  for (final n in [
    useProxySettingName,
    lockOrientationFullScreen,
    playerAutoplayOnLoad,
    ...SponsorSegmentType.values.map((t) => t.settingsName())
  ]) {
    if (db.getSettings(n) == null) {
      await db.saveSetting(SettingsValue(n, 'true'));
    }
  }

  ctThemeVariant.value = CtPrefs.variant;
  ctCompactMode.value = ctCompactModeFromPrefs();
  // защита обхода: сообщение, если он мешал и был выключен
  CtDpiGuard.notify = _ctShowMessage;
  // голосовой поиск: есть ли на устройстве распознавание речи (не задерживает запуск)
  unawaited(CtVoice.init());

  // автотест сборки (CI): режим без сервера и, при желании, сразу открыть видео
  if (ctDesktop && Platform.environment['CT_SMOKE_DIRECT'] == '1') {
    final s = db.getServer(kCtDirectUrl) ?? const Server(url: kCtDirectUrl);
    await db.upsertServer(s.copyWith(inUse: true));
    await db.useServer(s.copyWith(inUse: true));
    await CtPrefs.onboardingDone.set(true);
    // снимок интерфейса ТВ (меню, строка поиска) — на компьютере в режиме ТВ
    if (Platform.environment['CT_SMOKE_TV'] == '1') {
      await db.saveSetting(SettingsValue(forceTvUiSettingName, 'true'));
      // через 30 с раскрыть боковое меню — для второго снимка
      Future.delayed(const Duration(seconds: 30), ctOpenTvMenu);
    }
    final vid = Platform.environment['CT_SMOKE_VIDEO'];
    if (vid != null && vid.isNotEmpty) {
      Future.delayed(const Duration(seconds: 12), () => CtDesktopPlayer.open(Video(videoId: vid)));
    }
  }

  // обход замедления YouTube — до первых запросов к YouTube; запуск не задерживает дольше 2 с
  if (CtPrefs.noDpi.value != 0 || CtPrefs.noDpiMobile.value != 0) {
    try {
      await CtNoDpi.apply().timeout(const Duration(seconds: 2));
    } catch (_) {}
    // обход включён — через несколько секунд проверить, не мешает ли он (вдруг включён там,
    // где не нужен): если мешает, выключится сам, с сообщением
    Future.delayed(const Duration(seconds: 4), CtDpiGuard.check);
  }

  late final bool hasServer;
  try {
    final cur = await db.getCurrentlySelectedServer();
    ctDirectActive = ctIsDirectUrl(cur.url);
    CtYtCookies.load();
    CtYtAuth.apply(); // вход в YouTube действует и со своим сервером
    hasServer = true;
    // аккаунт YouTube: список «Смотреть позже» и позиции из истории — в фоне, после запуска
    Future.delayed(const Duration(seconds: 8), CtYtSync.refresh);
  } catch (err) {
    hasServer = false;
  }
  appRouter = AppRouter(hasServer: hasServer);

  // CloudTube: уведомления и частота экрана — только Android
  isTv = await isDeviceTv();
  // ТВ (Android 10+): видео прямо в SurfaceView — как в SmartTube, без копирования кадров в текстуру
  if (isTv && Platform.isAndroid) {
    try {
      final sdk = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
      RiverSurface.direct = sdk >= 29 && CtPrefs.tvDirectSurface.value;
    } catch (_) {}
  }
  if (Platform.isAndroid) {
    initializeNotifications();
    // телефон: включаем 90/120 Гц. На ТВ этот запрос заставляет телевизор переключать режим
    // HDMI — экран при запуске моргал, будто меняется разрешение. Поэтому на ТВ не трогаем
    if (!isTv) {
      try {
        log.fine("Forcing refresh rate");
        await FlutterDisplayMode.setHighRefreshRate();
      } catch (err) {
        log.severe("failed to set high refresh mode", err);
      }
    }
  }

  // без сервера и на ТВ, и на телефоне играем своим DASH с выбранным качеством: HLS от YouTube
  // ExoPlayer держит на 360p и выбрать качество в нём нельзя
  CtYtFast.wantAdaptive = !ctDesktop;
  if (isTv) ctLoadTvScale();
  ctLoadQuality(tv: isTv);
  await ctSponsorDefaults();
  WidgetsBinding.instance.addPostFrameCallback((_) => CtPerf.firstFrame());
  // ТВ: плавность интерфейса — в журнал воспроизведения
  if (isTv) CtFrameStats.start();
  // уборка разросшихся записей базы — после запуска, чтобы не задерживать его
  // автоматическая резервная копия, если подошёл срок — после запуска, не задерживая его
  Future.delayed(const Duration(seconds: 30), CtBackup.autoIfDue);
  // «YouTube напрямую»: заранее готовим путь «как SmartTube» (плеер ТВ, решатель), если обычные клиенты откажут
  // на ТВ — позже: не мешать первым минутам после запуска (их и так нагружает загрузка главной)
  Future.delayed(Duration(seconds: isTv ? 75 : 10), () {
    if (ctDirectActive) CtYtTvPlayer.warmUp();
  });
  // копия настроек для фоновой проверки уведомлений и её журнал — после запуска, не задерживая его
  Future.delayed(const Duration(seconds: 8), () async {
    try {
      await fileDb.mirrorSettings();
      final lines = await fileDb.takeBackgroundLog();
      for (final l in lines.skip(lines.length > 100 ? lines.length - 100 : 0)) {
        final p = l.split('\t');
        if (p.length < 4) continue;
        await db.insertLogs(AppLog(
            logger: p[2], level: p[1], time: DateTime.tryParse(p[0]) ?? DateTime.now(), message: p.sublist(3).join(' ')));
      }
    } catch (_) {}
  });
  Future.delayed(const Duration(minutes: 3), () async {
    final d = db;
    if (d is SembastSqfDb) {
      try {
        final sw = Stopwatch()..start();
        await d.trimCaches();
        CtTrace.mark('запуск: уборка базы ${sw.elapsedMilliseconds} мс');
      } catch (e) {
        log.info('уборка базы: $e');
      }
    }
  });
  runApp(MultiBlocProvider(providers: [
      BlocProvider(
        create: (context) {
          return AppCubit(AppState(0, null, HomeLayout()));
        },
      ),
      BlocProvider(
        create: (context) {
          var settingsCubit =
              SettingsCubit(SettingsState.init(), context.read<AppCubit>());
          configureBackgroundService(settingsCubit).then((_) => ensureTasks(settingsCubit));
          return settingsCubit;
        },
      ),
      BlocProvider(
        create: (context) =>
            PlayerCubit(PlayerState.init(null), context.read<SettingsCubit>()),
      ),
      BlocProvider(
        create: (context) => DownloadManagerCubit(
            const DownloadManagerState(), context.read<PlayerCubit>()),
      )
    ], child: const MyApp()));
}

late ColorScheme darkColorScheme;

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<AppCubit, AppState>(
        buildWhen: (previous, current) => previous.server != current.server,
        // we want to rebuild only when anything other than the navigation index is changed
        builder: (context, state) {
          bool useBlackBackground = context
              .select((SettingsCubit value) => value.state.blackBackground);
          String? locale =
              context.select((SettingsCubit value) => value.state.locale);
          ThemeMode themeMode =
              context.select((SettingsCubit value) => value.state.themeMode);

          var navigationBarBehavior = context
              .select((SettingsCubit s) => s.state.navigationBarLabelBehavior);

          return ValueListenableBuilder<CtCompactMode>(
              valueListenable: ctCompactMode,
              builder: (context, _, __) => ValueListenableBuilder<CtVariant>(
              valueListenable: ctThemeVariant,
              builder: (context, variant, _) => Builder(
              builder: (context) {
            // CloudTube: фиксированная палитра как у сайта (динамические цвета Android не используем)
            final ColorScheme lightColorScheme = switch (variant) {
              CtVariant.soft => ctSoftScheme,
              CtVariant.glass => ctGlassLightScheme,
              CtVariant.normal => ctLightScheme,
            };
            darkColorScheme = switch (variant) {
              CtVariant.soft => ctDimScheme,
              CtVariant.glass => ctGlassDarkScheme,
              CtVariant.normal => ctDarkScheme,
            };

            if (useBlackBackground && variant != CtVariant.glass) {
              darkColorScheme = darkColorScheme.copyWith(
                  surface: Colors.black, surfaceContainerLowest: Colors.black);
            }

            List<String>? localeString;
            var dbLocale = locale;
            if (dbLocale != null && dbLocale != 'null') {
              localeString = dbLocale.split('_');
            }

            log.fine(
                'locale from db ${db.getSettings(localeSettingName)?.value} from cubit: $dbLocale, $localeString');
            Locale? savedLocale = localeString != null
                ? Locale.fromSubtags(
                    languageCode: localeString[0],
                    scriptCode:
                        localeString.length >= 2 ? localeString[1] : null)
                : null;

            var colors = getColorSchemeOutsideOfMaterial(context,
                dark: darkColorScheme, light: lightColorScheme);

            var navigationBarTheme = NavigationBarThemeData(
              elevation: 0,
              height: 60,
              backgroundColor: colors.surface,
              indicatorColor: Colors.transparent,
              labelBehavior: navigationBarBehavior,
              labelTextStyle: WidgetStatePropertyAll(
                  TextStyle(fontSize: 11, color: colors.onSurface)),
              iconTheme:
                  WidgetStatePropertyAll(IconThemeData(color: colors.onSurface)),
            );

            var navigationRailTheme = NavigationRailThemeData(
              elevation: 0,
              backgroundColor: colors.surface,
            );

            var appBarTheme = AppBarTheme(
                backgroundColor: colors.surface,
                elevation: 0,
                scrolledUnderElevation: 0,
                systemOverlayStyle: getUiOverlayStyle(context,
                    dark: darkColorScheme, light: lightColorScheme));

            var sliderTheme =
                const SliderThemeData(inactiveTrackColor: Colors.blue);

            return MaterialApp.router(
              // ТВ: масштаб, мышь, плавные переходы. Телефон/ПК: «зерно» бумаги в теме «Пергамент»
              // (на ТВ его с дивана не видно, а лишний слой на слабой приставке ни к чему)
              // «Стекло»: цветные пятна под всем приложением (и под каждым экраном — см. ctGlassTheme)
              builder: isTv
                  ? (context, child) {
                      final app = CtTvScale(child: CtTvMouse(child: CtTvSmoothTraversal(child: child ?? const SizedBox())));
                      return ctIsGlass(Theme.of(context).colorScheme) ? CtGlassBackdrop(child: app) : app;
                    }
                  : (context, child) {
                      final c = Theme.of(context).colorScheme;
                      if (ctIsGlass(c)) return CtGlassBackdrop(child: child ?? const SizedBox());
                      return ctIsPaper(c) ? CtPaperGrain(child: child ?? const SizedBox()) : child ?? const SizedBox();
                    },
              routerConfig: appRouter.config(
                  navigatorObservers: () => [MyRouteObserver()],
                  includePrefixMatches: true),
              locale: savedLocale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              localeListResolutionCallback: (locales, supportedLocales) {
                log.info(
                    'device locales=$locales supported locales=$supportedLocales, saved: $savedLocale');
                // сохранённый язык мог быть из убранных переводов — тогда как у устройства
                if (savedLocale != null &&
                    supportedLocales.any((l) => l.languageCode == savedLocale.languageCode)) {
                  log.info("using saved locale, $savedLocale");
                  return savedLocale;
                }
                if (locales != null) {
                  for (Locale locale in locales) {
                    // if device language is supported by the app,
                    // just return it to set it as current app language
                    if (supportedLocales.contains(locale)) {
                      log.info("Locale match found, $locale");
                      return locale;
                    } else {
                      Locale? match = supportedLocales
                          .where((element) =>
                              element.languageCode == locale.languageCode)
                          .firstOrNull;
                      if (match != null) {
                        log.info("found partial match $locale with $match");
                        return match;
                      }
                    }
                  }
                }
                // if device language is not supported by the app,
                // the app will set it to english but return this to set to Bahasa instead
                log.info("locale not supported, returning english");
                return const Locale('en', 'US');
              },
              supportedLocales: AppLocalizations.supportedLocales,
              scaffoldMessengerKey: scaffoldKey,
              debugShowCheckedModeBanner: false,
              themeMode: ThemeMode.values.firstWhere(
                  (element) => element.name == themeMode.name,
                  orElse: () => ThemeMode.system),
              title: 'CloudTube',
              theme: ctGlassTheme(ThemeData(
                  useMaterial3: true,
                  colorScheme: lightColorScheme,
                  navigationBarTheme: navigationBarTheme,
                  navigationRailTheme: navigationRailTheme,
                  appBarTheme: appBarTheme,
                  checkboxTheme: ctCheckboxTheme(lightColorScheme),
                  // ПК: заметная полоса прокрутки, которую легко поймать мышью
                  scrollbarTheme: ctDesktop
                      ? ScrollbarThemeData(
                          thumbVisibility: const WidgetStatePropertyAll(true),
                          thickness: const WidgetStatePropertyAll(10),
                          radius: const Radius.circular(8),
                          interactive: true,
                          thumbColor: WidgetStatePropertyAll(lightColorScheme.onSurfaceVariant.withValues(alpha: 0.5)))
                      : null,
                  switchTheme: ctSwitchTheme(lightColorScheme),
                  snackBarTheme: ctSnackBarTheme,
                  radioTheme: ctRadioTheme(lightColorScheme),
                  scaffoldBackgroundColor: lightColorScheme.surface,
                  sliderTheme: sliderTheme.copyWith(
                      inactiveTrackColor: lightColorScheme.secondaryContainer),
                  progressIndicatorTheme: ProgressIndicatorThemeData(
                      circularTrackColor: ctAlpha(lightColorScheme.secondaryContainer, 0.8)))),
              darkTheme: ctGlassTheme(ThemeData(
                  useMaterial3: true,
                  colorScheme: darkColorScheme,
                  appBarTheme: appBarTheme,
                  navigationBarTheme: navigationBarTheme,
                  navigationRailTheme: navigationRailTheme,
                  checkboxTheme: ctCheckboxTheme(darkColorScheme),
                  // ПК: заметная полоса прокрутки, которую легко поймать мышью
                  scrollbarTheme: ctDesktop
                      ? ScrollbarThemeData(
                          thumbVisibility: const WidgetStatePropertyAll(true),
                          thickness: const WidgetStatePropertyAll(10),
                          radius: const Radius.circular(8),
                          interactive: true,
                          thumbColor: WidgetStatePropertyAll(darkColorScheme.onSurfaceVariant.withValues(alpha: 0.5)))
                      : null,
                  switchTheme: ctSwitchTheme(darkColorScheme),
                  snackBarTheme: ctSnackBarTheme,
                  radioTheme: ctRadioTheme(darkColorScheme),
                  scaffoldBackgroundColor: darkColorScheme.surface,
                  sliderTheme: sliderTheme.copyWith(
                      inactiveTrackColor: darkColorScheme.secondaryContainer),
                  progressIndicatorTheme: ProgressIndicatorThemeData(
                      circularTrackColor: ctAlpha(darkColorScheme.secondaryContainer, 0.8)))),
            );
          })));
        });
  }
}
