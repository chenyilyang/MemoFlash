import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'audio/audio_service.dart';
import 'features/decks/deck_home.dart';
import 'features/import/import_page.dart';
import 'features/review/review_page.dart';
import 'features/settings/settings_page.dart';
import 'features/stats/stats_page.dart';
import 'theme/app_shell.dart';
import 'theme/app_theme.dart';
import 'translation/translation_backend.dart';
import 'translation/translation_cache.dart';
import 'translation/translation_service.dart';
import 'translation/translation_settings.dart';

void main() {
  runApp(const MemoJourneyApp());
}

class MemoJourneyApp extends StatefulWidget {
  const MemoJourneyApp({super.key});

  @override
  State<MemoJourneyApp> createState() => _MemoJourneyAppState();
}

class _MemoJourneyAppState extends State<MemoJourneyApp> {
  /// The one live audio-settings store, shared by the 复习 tab's
  /// sessions and the 我的 tab's settings page, persisted to disk.
  late final AudioSettingsStore audioSettings = AudioSettingsStore(
    storageFileProvider: () async {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/memojourney/audio_settings.json');
    },
  );

  @override
  void initState() {
    super.initState();
    unawaited(audioSettings.load());
  }

  /// Shared on-device translation settings store.
  late final TranslationSettingsStore translationSettings =
      TranslationSettingsStore(
    storageFileProvider: () async {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/memojourney/translation_settings.json');
    },
  );

  /// Shared on-device translation service (ML Kit + SQLite cache).
  late final TranslationService translationService = TranslationService(
    settingsStore: translationSettings,
    translatorBackend: MlKitTranslationBackend(),
    languageIdBackend: MlKitLanguageIdBackend(),
    cacheOpener: () async {
      final dir = await getApplicationDocumentsDirectory();
      return SqliteTranslationCache.open(
        '${dir.path}/memojourney/translation_cache.db',
      );
    },
  );

  /// Shared store-change signal (Task 11): the import page
  /// notifies it on a successful import, and the deck-home and
  /// review loaders reload from the store. The tab shell keeps
  /// pages alive in an IndexedStack, so without this a newly
  /// imported deck would not appear until an app restart.
  /// A [ValueNotifier] (not a bare [ChangeNotifier]) so the
  /// import page can bump it through the public `value` setter.
  final ValueNotifier<int> storeVersion = ValueNotifier<int>(0);

  /// Visibility signal for the 复习 tab's WebView host (Task 16):
  /// false while another tab is selected, so an overlay-window
  /// WebView cannot linger over it. App-lifetime, like
  /// [storeVersion]; never disposed.
  final ValueNotifier<bool> reviewHostVisible = ValueNotifier<bool>(false);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '忆途 MemoJourney',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: AppTheme.ink800),
        scaffoldBackgroundColor: AppTheme.canvas,
        useMaterial3: true,
      ),
      home: AppShell(
        reviewHostVisible: reviewHostVisible,
        tabs: <Widget>[
          DeckHomeLoader(
            settingsStore: audioSettings,
            refreshSignal: storeVersion,
            translationSettingsStore: translationSettings,
            translationService: translationService,
            // Review-pop refresh (2026-11-03 fix): bumping the
            // shared version reloads this loader and the review
            // tab through their existing refreshSignal listeners.
            onReviewClosed: () {
              storeVersion.value++;
            },
            onDeckDeleted: () {
              storeVersion.value++;
            },
          ),
          ReviewSessionLoader(
            settingsStore: audioSettings,
            showAppBar: false,
            refreshSignal: storeVersion,
            hostVisible: reviewHostVisible,
            translationSettingsStore: translationSettings,
            translationService: translationService,
          ),
          StatsPageLoader(refreshSignal: storeVersion),
          ImportPage(
            pickFile: pickApkgFile,
            onImported: () {
              storeVersion.value++;
            },
          ),
          SettingsPage(
            settingsStore: audioSettings,
            showAppBar: false,
            translationSettingsStore: translationSettings,
            translationService: translationService,
          ),
        ],
      ),
    );
  }
}
