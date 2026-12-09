import 'package:flutter/material.dart';

import 'audio/audio_service.dart';
import 'features/decks/deck_home.dart';
import 'features/import/import_page.dart';
import 'features/review/review_page.dart';
import 'features/settings/settings_page.dart';
import 'features/stats/stats_page.dart';
import 'theme/app_shell.dart';
import 'theme/app_theme.dart';

void main() {
  runApp(MemoJourneyApp());
}

class MemoJourneyApp extends StatelessWidget {
  MemoJourneyApp({super.key});

  /// The one live audio-settings store, shared by the 复习 tab's
  /// sessions and the 我的 tab's settings page.
  final AudioSettingsStore audioSettings = AudioSettingsStore();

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
        colorScheme: ColorScheme.fromSeed(seedColor: AppTheme.accent),
        scaffoldBackgroundColor: AppTheme.ground,
        useMaterial3: true,
      ),
      home: AppShell(
        reviewHostVisible: reviewHostVisible,
        tabs: <Widget>[
          DeckHomeLoader(
            settingsStore: audioSettings,
            refreshSignal: storeVersion,
            // Review-pop refresh (2026-11-03 fix): bumping the
            // shared version reloads this loader and the review
            // tab through their existing refreshSignal listeners.
            onReviewClosed: () { storeVersion.value++; },
          ),
          ReviewSessionLoader(
            settingsStore: audioSettings,
            showAppBar: false,
            refreshSignal: storeVersion,
            hostVisible: reviewHostVisible,
          ),
          StatsPageLoader(refreshSignal: storeVersion),
          ImportPage(
            pickFile: pickApkgFile,
            onImported: () { storeVersion.value++; },
          ),
          SettingsPage(
            settingsStore: audioSettings,
            showAppBar: false,
          ),
        ],
      ),
    );
  }
}
