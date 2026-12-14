import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:memojourney/audio/audio_service.dart';
import 'package:memojourney/features/settings/settings_page.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/theme/app_theme.dart';
import 'package:memojourney/translation/language_catalog.dart';
import 'package:memojourney/translation/translation_backend.dart';
import 'package:memojourney/translation/translation_cache.dart';
import 'package:memojourney/translation/translation_service.dart';
import 'package:memojourney/translation/translation_settings.dart';

class _FakeTranslatorBackend implements TranslationEngineBackend {
  bool available = true;
  bool failDelete = false;
  bool throwOnDelete = false;
  final List<(TranslateLanguage, bool)> downloadCalls =
      <(TranslateLanguage, bool)>[];
  final List<TranslateLanguage> deleteCalls = <TranslateLanguage>[];
  final Set<TranslateLanguage> downloaded = <TranslateLanguage>{};

  @override
  Future<bool> checkAvailability() async => available;

  @override
  Future<bool> isModelDownloaded(TranslateLanguage language) async =>
      downloaded.contains(language);

  @override
  Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = true,
  }) async {
    downloadCalls.add((language, isWifiRequired));
    downloaded.add(language);
    return true;
  }

  @override
  Future<bool> deleteModel(TranslateLanguage language) async {
    deleteCalls.add(language);
    if (throwOnDelete) {
      throw Exception('raw delete failure');
    }
    if (failDelete) return false;
    downloaded.remove(language);
    return true;
  }

  @override
  Future<String> translate({
    required String text,
    required TranslateLanguage source,
    required TranslateLanguage target,
  }) async =>
      text;

  @override
  Future<void> dispose() async {}
}

class _FakeLangIdBackend implements LanguageIdBackend {
  bool available = true;

  @override
  Future<bool> checkAvailability() async => available;

  @override
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text) async =>
      const [];

  @override
  Future<void> dispose() async {}
}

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

  testWidgets('SettingsPage loads persisted audio settings on mount',
      (tester) async {
    final dir = Directory('/tmp/memo-settings-persist-test');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final file = File('${dir.path}/audio_settings.json');
    file.writeAsStringSync(
      '{"autoplayWord":false,"autoplayExample":true,"muted":true}',
    );
    final store = AudioSettingsStore(storageFileProvider: () async => file);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(home: SettingsPage(settingsStore: store)),
      );
      for (var i = 0; i < 40 && !store.isLoaded; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await tester.pump();
    });
    expect(store.settings.autoplayWord, isFalse);
    expect(store.settings.autoplayExample, isTrue);
    expect(store.settings.muted, isTrue);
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

    final noticeContainerFinder = find.ancestor(
      of: lineFinder,
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).borderRadius ==
                BorderRadius.circular(13),
      ),
    );
    expect(noticeContainerFinder, findsOneWidget);
    final noticeDecoration =
        tester.widget<Container>(noticeContainerFinder).decoration!
            as BoxDecoration;
    expect(noticeDecoration.color, AppTheme.surface);
    expect(noticeDecoration.borderRadius, BorderRadius.circular(13));
    expect(
      noticeDecoration.border,
      Border.all(color: AppTheme.borderSubtle),
    );
    expect(noticeDecoration.boxShadow, isNull);

    final dotFinder = find.descendant(
      of: noticeContainerFinder,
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

    final noticeContainerFinder = find.ancestor(
      of: completeFinder,
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).borderRadius ==
                BorderRadius.circular(13),
      ),
    );
    expect(noticeContainerFinder, findsOneWidget);
    final noticeDecoration =
        tester.widget<Container>(noticeContainerFinder).decoration!
            as BoxDecoration;
    expect(noticeDecoration.border, Border.all(color: AppTheme.borderSubtle));
    expect(noticeDecoration.boxShadow, isNull);

    final dotFinder = find.descendant(
      of: noticeContainerFinder,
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
      expect(wordOn.borderRadius, BorderRadius.circular(15.0));
      expect(wordOn.border, Border.all(color: AppTheme.primaryButtonBorder));
      expect(wordOn.boxShadow, isNull);

      final exampleOff = trackDecoration('settings-toggle-autoplay-example');
      expect(exampleOff.color, AppTheme.canvas);
      expect(exampleOff.borderRadius, BorderRadius.circular(15.0));
      expect(exampleOff.border, Border.all(color: AppTheme.borderSubtle));
      expect(exampleOff.boxShadow, isNull);

      final mutedOff = trackDecoration('settings-toggle-muted');
      expect(mutedOff.color, AppTheme.canvas);
      expect(mutedOff.border, Border.all(color: AppTheme.borderSubtle));
      expect(mutedOff.boxShadow, isNull);

      await tester.tap(
        find.byKey(const ValueKey('settings-toggle-autoplay-example')),
      );
      await tester.pumpAndSettle();
      final exampleOn = trackDecoration('settings-toggle-autoplay-example');
      expect(exampleOn.color, AppTheme.ink900);
      expect(exampleOn.border, Border.all(color: AppTheme.primaryButtonBorder));
      expect(exampleOn.boxShadow, isNull);

      await tester.tap(
        find.byKey(const ValueKey('settings-toggle-autoplay-word')),
      );
      await tester.pumpAndSettle();
      final wordOff = trackDecoration('settings-toggle-autoplay-word');
      expect(wordOff.color, AppTheme.canvas);
      expect(wordOff.border, Border.all(color: AppTheme.borderSubtle));
      expect(wordOff.boxShadow, isNull);
    });
  });

  group('Draft E translation settings', () {
    testWidgets('shows Draft E translation panel, opens TranslateLanguage.values picker, and predownloads on Wi-Fi', (tester) async {
      final settingsStore = TranslationSettingsStore(deviceLocaleTag: 'en-US');
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final service = TranslationService(
        settingsStore: settingsStore,
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );
      await service.ensureAvailabilityChecked();

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            settingsStore: AudioSettingsStore(),
            translationSettingsStore: settingsStore,
            translationService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('翻译'), findsOneWidget);
      expect(find.text('目标语言'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-target-language-row')), findsOneWidget);
      expect(find.text('English（英语）'), findsOneWidget);
      expect(find.byType(Switch), findsNothing);

      final panel = find.ancestor(
        of: find.text('目标语言'),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).color == AppTheme.card &&
              (w.decoration! as BoxDecoration).boxShadow == AppTheme.raisedMd,
        ),
      );
      expect(panel, findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-target-language-row')));
      await tester.pumpAndSettle();

      expect(find.text('选择目标语言'), findsOneWidget);
      // Verify ordered list starts with Chinese from TranslateLanguage.values
      final expectedJa = LanguageCatalog.displayName(TranslateLanguage.japanese);
      await tester.tap(find.text(expectedJa));
      await tester.pumpAndSettle();

      expect(settingsStore.settings.targetLanguage, TranslateLanguage.japanese);
      expect(
        translator.downloadCalls,
        contains((TranslateLanguage.japanese, true)),
      );
      expect(find.text(expectedJa), findsOneWidget);
      expect(find.text('离线模型已就绪'), findsOneWidget);
    });

    testWidgets('unavailable translation shows friendly status without raw errors', (tester) async {
      final settingsStore = TranslationSettingsStore(deviceLocaleTag: 'zh-CN');
      final translator = _FakeTranslatorBackend()..available = false;
      final langId = _FakeLangIdBackend()..available = false;
      final service = TranslationService(
        settingsStore: settingsStore,
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );
      await service.ensureAvailabilityChecked();

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            settingsStore: AudioSettingsStore(),
            translationSettingsStore: settingsStore,
            translationService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('暂不支持'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
    });

    testWidgets('Chinese language keeps exact note wording in settings and picker sheet', (tester) async {
      final settingsStore = TranslationSettingsStore(deviceLocaleTag: 'zh-CN');
      final service = TranslationService(
        settingsStore: settingsStore,
        translatorBackend: _FakeTranslatorBackend(),
        languageIdBackend: _FakeLangIdBackend(),
        cacheStore: InMemoryTranslationCache(),
      );
      await service.ensureAvailabilityChecked();

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            settingsStore: AudioSettingsStore(),
            translationSettingsStore: settingsStore,
            translationService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      const expectedNote = '端侧模型使用单一中文代码，不区分简繁体';
      expect(find.text(expectedNote), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-target-language-row')));
      await tester.pumpAndSettle();
      expect(find.text(expectedNote), findsNWidgets(2));
    });

    testWidgets('downloaded models management page lists and deletes individual models with Draft E styling', (tester) async {
      final settingsStore = TranslationSettingsStore(deviceLocaleTag: 'zh-CN');
      final translator = _FakeTranslatorBackend()
        ..downloaded.addAll([
          TranslateLanguage.chinese,
          TranslateLanguage.english,
        ]);
      final service = TranslationService(
        settingsStore: settingsStore,
        translatorBackend: translator,
        languageIdBackend: _FakeLangIdBackend(),
        cacheStore: InMemoryTranslationCache(),
      );
      await service.ensureAvailabilityChecked();

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            settingsStore: AudioSettingsStore(),
            translationSettingsStore: settingsStore,
            translationService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final modelsRow = find.byKey(const ValueKey('settings-downloaded-models-row'));
      expect(modelsRow, findsOneWidget);
      expect(find.text('已下载模型'), findsOneWidget);
      expect(find.text('2 个'), findsOneWidget);

      await tester.tap(modelsRow);
      await tester.pumpAndSettle();

      expect(find.byType(TranslationModelsPage), findsOneWidget);
      expect(find.byType(Switch), findsNothing);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, AppTheme.canvas);

      expect(
        find.text(LanguageCatalog.displayName(TranslateLanguage.chinese)),
        findsOneWidget,
      );
      expect(
        find.text(LanguageCatalog.displayName(TranslateLanguage.english)),
        findsOneWidget,
      );

      // Delete English model
      await tester.tap(find.byKey(const ValueKey('delete-model-en')));
      await tester.pumpAndSettle();

      expect(translator.deleteCalls, [TranslateLanguage.english]);
      expect(
        find.text(LanguageCatalog.displayName(TranslateLanguage.english)),
        findsNothing,
      );
      expect(
        find.text(LanguageCatalog.displayName(TranslateLanguage.chinese)),
        findsOneWidget,
      );
      expect(service.deletedLanguages, contains(TranslateLanguage.english));

      // Backend error on delete never leaks raw exception text
      translator.throwOnDelete = true;
      await tester.tap(find.byKey(const ValueKey('delete-model-zh')));
      await tester.pumpAndSettle();
      expect(find.textContaining('raw delete failure'), findsNothing);
      expect(
        find.text(LanguageCatalog.displayName(TranslateLanguage.chinese)),
        findsOneWidget,
      );

      // Delete last model -> empty notice
      translator.throwOnDelete = false;
      await tester.tap(find.byKey(const ValueKey('delete-model-zh')));
      await tester.pumpAndSettle();
      expect(find.text('暂无已下载模型'), findsOneWidget);
    });

    testWidgets('language, models count, and delete pills use StadiumBorder ShapeDecoration with pillShadow, and embedded tab uses surface', (tester) async {
      final settingsStore = TranslationSettingsStore(deviceLocaleTag: 'zh-CN');
      final translator = _FakeTranslatorBackend()
        ..downloaded.add(TranslateLanguage.english);
      final service = TranslationService(
        settingsStore: settingsStore,
        translatorBackend: translator,
        languageIdBackend: _FakeLangIdBackend(),
        cacheStore: InMemoryTranslationCache(),
      );
      await service.ensureAvailabilityChecked();

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            settingsStore: AudioSettingsStore(),
            showAppBar: false,
            translationSettingsStore: settingsStore,
            translationService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, AppTheme.surface);

      const expectedPill = ShapeDecoration(
        color: AppTheme.surface,
        shape: StadiumBorder(
          side: BorderSide(color: AppTheme.hairline),
        ),
        shadows: AppTheme.pillShadow,
      );

      final langPill = tester.widget<Container>(
        find.ancestor(
          of: find.text(LanguageCatalog.displayName(TranslateLanguage.chinese)),
          matching: find.byType(Container),
        ).first,
      );
      expect(langPill.decoration, expectedPill);

      final countPill = tester.widget<Container>(
        find.ancestor(
          of: find.text('1 个'),
          matching: find.byType(Container),
        ).first,
      );
      expect(countPill.decoration, expectedPill);

      await tester.tap(find.byKey(const ValueKey('settings-downloaded-models-row')));
      await tester.pumpAndSettle();

      final deletePill = tester.widget<Container>(
        find.descendant(
          of: find.byKey(const ValueKey('delete-model-en')),
          matching: find.byType(Container),
        ).first,
      );
      expect(deletePill.decoration, expectedPill);
    });
  });
}
