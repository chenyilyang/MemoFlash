import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/audio/audio_service.dart';
import 'package:memojourney/features/settings/settings_page.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/theme/app_theme.dart';

void main() {
  testWidgets('settings switches update the store', (tester) async {
    final store = AudioSettingsStore();
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settingsStore: store)),
    );
    expect(store.settings.muted, isFalse);
    await tester.tap(find.text('静音'));
    await tester.pumpAndSettle();
    expect(store.settings.muted, isTrue);
    await tester.tap(find.text('答案侧自动播放'));
    await tester.pumpAndSettle();
    expect(store.settings.autoplayExample, isTrue);
  });

  testWidgets('top bar carries elevation (top-bar exception)', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settingsStore: AudioSettingsStore())),
    );
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.backgroundColor, AppTheme.tonalPanel);
    expect(appBar.elevation, 4.0);
  });

  testWidgets('missing counts line shows per-track numbers',
      (tester) async {
    const counts = MissingMediaCounts(
      total: 2,
      word: 0,
      meaning: 1,
      example: 1,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          settingsStore: AudioSettingsStore(),
          missingCounts: counts,
        ),
      ),
    );
    expect(find.textContaining('缺失音频'), findsOneWidget);
    expect(find.textContaining('例句 1'), findsOneWidget);
  });

  testWidgets('autoplay subtitles describe side semantics',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settingsStore: AudioSettingsStore())),
    );
    expect(find.text('显示卡片时自动播放问题侧音频'), findsOneWidget);
    expect(find.text('显示答案时自动播放答案侧音频'), findsOneWidget);
  });

  group('Task R6: label above flat panel, audio only', () {
    // RUL-6: helper defined locally in this test file.
    Widget settingsPage({bool showAppBar = true}) {
      return MaterialApp(
        home: SettingsPage(
          settingsStore: AudioSettingsStore(),
          showAppBar: showAppBar,
        ),
      );
    }

    testWidgets('audio switches present, no deferred features',
        (tester) async {
      await tester.pumpWidget(settingsPage());
      expect(find.byType(Switch), findsNWidgets(3));
      expect(find.text('深色模式'), findsNothing);
      // Same guard for the other four deferred features.
      expect(find.textContaining('自动同步'), findsNothing);
      expect(find.textContaining('本地备份'), findsNothing);
      expect(find.textContaining('每日新卡上限'), findsNothing);
      expect(find.textContaining('每日复习上限'), findsNothing);
      expect(find.textContaining('积分'), findsNothing);
    });

    testWidgets('label above flat panel, toggles right',
        (tester) async {
      await tester.pumpWidget(settingsPage());
      final label = tester.widget<Text>(find.text('音频'));
      expect(label.style?.fontSize, 16.0);
      expect(label.style?.fontWeight, FontWeight.w500);
      expect(label.style?.color, AppTheme.ink);
      final desc =
          tester.widget<Text>(find.text('问题侧、答案侧自动播放与静音'));
      expect(desc.style?.fontSize, 14.0);
      expect(desc.style?.color, AppTheme.muted);
      // Panel: the tonalPanel Material ancestor of a switch title
      // (the Scaffold Material is white ground, not a match).
      final panel = find.ancestor(
        of: find.text('问题侧自动播放'),
        matching: find.byWidgetPredicate(
          (w) => w is Material && w.color == AppTheme.tonalPanel,
        ),
      );
      expect(panel, findsOneWidget);
      expect(tester.getTopLeft(find.text('音频')).dy,
          lessThan(tester.getTopLeft(panel).dy));
      final material = tester.widget<Material>(panel);
      expect(material.color, AppTheme.tonalPanel);
      expect(material.elevation, 0.0);
      expect(material.borderRadius, BorderRadius.circular(16));
      // Toggles sit right of their titles.
      final switchCenter = tester.getCenter(find.byType(Switch).first);
      final titleCenter = tester.getCenter(find.text('问题侧自动播放'));
      expect(switchCenter.dx, greaterThan(titleCenter.dx));
    });
  });
}
