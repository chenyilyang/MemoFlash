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

    await tester.tap(
      find.byKey(const ValueKey('settings-toggle-autoplay-word')),
    );
    await tester.pumpAndSettle();
    expect(store.settings.autoplayWord, isFalse);

    await tester.tap(find.byKey(const ValueKey('settings-toggle-muted')));
    await tester.pumpAndSettle();
    expect(store.settings.muted, isFalse);
  });

  testWidgets('top bar carries elevation (top-bar exception)', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settingsStore: AudioSettingsStore())),
    );
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, AppTheme.canvas);

    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.backgroundColor, AppTheme.surface);
    expect(appBar.foregroundColor, AppTheme.ink900);
    expect(appBar.elevation, 4.0);
  });

  testWidgets('missing counts line shows per-track numbers and inset dot',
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
    final lineFinder = find.textContaining('缺失音频');
    expect(lineFinder, findsOneWidget);
    expect(find.textContaining('例句 1'), findsOneWidget);

    final textWidget = tester.widget<Text>(lineFinder);
    expect(textWidget.style?.color, AppTheme.ink700);
    expect(
      textWidget.style?.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );

    final insetContainerFinder = find.ancestor(
      of: lineFinder,
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).boxShadow == AppTheme.insetSm,
      ),
    );
    expect(insetContainerFinder, findsOneWidget);
    final insetDecoration =
        tester.widget<Container>(insetContainerFinder).decoration!
            as BoxDecoration;
    expect(insetDecoration.color, AppTheme.surface);
    expect(insetDecoration.borderRadius, BorderRadius.circular(13));
    expect(insetDecoration.boxShadow, AppTheme.insetSm);

    final dotFinder = find.descendant(
      of: insetContainerFinder,
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).color == AppTheme.ink800 &&
            (w.decoration! as BoxDecoration).shape == BoxShape.circle,
      ),
    );
    expect(dotFinder, findsOneWidget);
    expect(tester.getSize(dotFinder), const Size(7, 7));
  });

  testWidgets('missing counts zero renders complete audio line in inset box',
      (tester) async {
    const counts = MissingMediaCounts(
      total: 0,
      word: 0,
      meaning: 0,
      example: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          settingsStore: AudioSettingsStore(),
          missingCounts: counts,
        ),
      ),
    );
    final completeFinder = find.text('音频齐全');
    expect(completeFinder, findsOneWidget);

    final insetContainerFinder = find.ancestor(
      of: completeFinder,
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).boxShadow == AppTheme.insetSm,
      ),
    );
    expect(insetContainerFinder, findsOneWidget);

    final dotFinder = find.descendant(
      of: insetContainerFinder,
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).color == AppTheme.ink800 &&
            (w.decoration! as BoxDecoration).shape == BoxShape.circle,
      ),
    );
    expect(dotFinder, findsOneWidget);
    expect(tester.getSize(dotFinder), const Size(7, 7));
  });

  testWidgets('autoplay subtitles describe side semantics', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settingsStore: AudioSettingsStore())),
    );
    expect(find.text('显示卡片时自动播放问题侧音频'), findsOneWidget);
    expect(find.text('显示答案时自动播放答案侧音频'), findsOneWidget);
    expect(find.text('关闭自动播放，手动点按仍可播放'), findsOneWidget);
  });

  group('Draft E neumorphic settings panel, audio only', () {
    // RUL-6: helper defined locally in this test file.
    Widget settingsPage({bool showAppBar = true}) {
      return MaterialApp(
        home: SettingsPage(
          settingsStore: AudioSettingsStore(),
          showAppBar: showAppBar,
        ),
      );
    }

    testWidgets('audio toggles present, no deferred features', (tester) async {
      await tester.pumpWidget(settingsPage());
      expect(
        find.byKey(const ValueKey('settings-toggle-autoplay-word')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-toggle-autoplay-example')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-toggle-muted')),
        findsOneWidget,
      );
      expect(find.byType(Switch), findsNothing);
      expect(find.text('深色模式'), findsNothing);
      // Same guard for the other deferred features.
      expect(find.textContaining('自动同步'), findsNothing);
      expect(find.textContaining('本地备份'), findsNothing);
      expect(find.textContaining('每日新卡上限'), findsNothing);
      expect(find.textContaining('每日复习上限'), findsNothing);
      expect(find.textContaining('积分'), findsNothing);
    });

    testWidgets('label above neumorphic panel, toggles right',
        (tester) async {
      await tester.pumpWidget(settingsPage());
      final label = tester.widget<Text>(find.text('音频'));
      expect(label.style?.fontSize, 16.0);
      expect(label.style?.fontWeight, FontWeight.w500);
      expect(label.style?.color, AppTheme.ink900);
      final desc =
          tester.widget<Text>(find.text('问题侧、答案侧自动播放与静音'));
      expect(desc.style?.fontSize, 14.0);
      expect(desc.style?.color, AppTheme.ink500);

      final panel = find.ancestor(
        of: find.text('问题侧自动播放'),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).color == AppTheme.card,
        ),
      );
      expect(panel, findsOneWidget);
      expect(
        tester.getTopLeft(find.text('音频')).dy,
        lessThan(tester.getTopLeft(panel).dy),
      );
      final decoration =
          tester.widget<Container>(panel).decoration! as BoxDecoration;
      expect(decoration.color, AppTheme.card);
      expect(
        decoration.borderRadius,
        BorderRadius.circular(AppTheme.panelRadius),
      );
      expect(decoration.boxShadow, AppTheme.raisedMd);
      expect(
        decoration.border,
        const Border.fromBorderSide(BorderSide(color: AppTheme.hairline)),
      );

      // Toggles sit right of their titles.
      final pairs = [
        ('问题侧自动播放', 'settings-toggle-autoplay-word'),
        ('答案侧自动播放', 'settings-toggle-autoplay-example'),
        ('静音', 'settings-toggle-muted'),
      ];
      for (final (title, keyName) in pairs) {
        final toggleCenter = tester.getCenter(find.byKey(ValueKey(keyName)));
        final titleCenter = tester.getCenter(find.text(title));
        expect(toggleCenter.dx, greaterThan(titleCenter.dx));
      }
    });

    testWidgets('neumorphic toggle visuals reflect ON and OFF states',
        (tester) async {
      await tester.pumpWidget(settingsPage());

      BoxDecoration trackDecoration(String keyName) {
        final toggleFinder = find.byKey(ValueKey(keyName));
        expect(toggleFinder, findsOneWidget);
        expect(tester.getSize(toggleFinder), const Size(52, 30));
        final track = tester.widget<AnimatedContainer>(
          find.descendant(
            of: toggleFinder,
            matching: find.byType(AnimatedContainer),
          ),
        );
        return track.decoration! as BoxDecoration;
      }

      final wordOn = trackDecoration('settings-toggle-autoplay-word');
      expect(wordOn.color, AppTheme.ink900);
      expect(
        wordOn.borderRadius,
        BorderRadius.circular(AppTheme.controlRadius),
      );

      final exampleOff = trackDecoration('settings-toggle-autoplay-example');
      expect(exampleOff.color, AppTheme.surface);
      expect(exampleOff.boxShadow, AppTheme.insetMd);
      expect(
        exampleOff.borderRadius,
        BorderRadius.circular(AppTheme.controlRadius),
      );

      final mutedOff = trackDecoration('settings-toggle-muted');
      expect(mutedOff.color, AppTheme.surface);
      expect(mutedOff.boxShadow, AppTheme.insetMd);

      await tester.tap(
        find.byKey(const ValueKey('settings-toggle-autoplay-example')),
      );
      await tester.pumpAndSettle();
      expect(
        trackDecoration('settings-toggle-autoplay-example').color,
        AppTheme.ink900,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-toggle-autoplay-word')),
      );
      await tester.pumpAndSettle();
      final wordOff = trackDecoration('settings-toggle-autoplay-word');
      expect(wordOff.color, AppTheme.surface);
      expect(wordOff.boxShadow, AppTheme.insetMd);
    });
  });
}
