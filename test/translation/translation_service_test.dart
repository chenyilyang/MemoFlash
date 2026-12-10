import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:memojourney/translation/network_status.dart';
import 'package:memojourney/translation/source_language_resolver.dart';
import 'package:memojourney/translation/translation_backend.dart';
import 'package:memojourney/translation/translation_cache.dart';
import 'package:memojourney/translation/translation_service.dart';
import 'package:memojourney/translation/translation_settings.dart';

class _FakeTranslatorBackend implements TranslationEngineBackend {
  bool available = true;
  bool throwOnCheck = false;
  bool throwOnTranslate = false;
  bool failDownload = false;
  bool failDelete = false;
  bool throwOnDelete = false;
  final Set<TranslateLanguage> downloaded = <TranslateLanguage>{};
  final List<(TranslateLanguage, bool)> downloadCalls =
      <(TranslateLanguage, bool)>[];
  final List<TranslateLanguage> deleteCalls = <TranslateLanguage>[];
  int translateCalls = 0;
  final List<String> translatedInputs = <String>[];

  @override
  Future<bool> checkAvailability() async {
    if (throwOnCheck) {
      throw MissingPluginException('no channel');
    }
    return available;
  }

  @override
  Future<bool> isModelDownloaded(TranslateLanguage language) async =>
      downloaded.contains(language);

  @override
  Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = true,
  }) async {
    downloadCalls.add((language, isWifiRequired));
    if (failDownload) return false;
    downloaded.add(language);
    return true;
  }

  @override
  Future<bool> deleteModel(TranslateLanguage language) async {
    deleteCalls.add(language);
    if (throwOnDelete) {
      throw PlatformException(code: 'DEL_ERR', message: 'native delete error');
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
  }) async {
    translateCalls++;
    translatedInputs.add(text);
    if (throwOnTranslate) {
      throw PlatformException(code: 'ERR', message: 'internal failure');
    }
    return '[${target.bcpCode}] $text';
  }

  @override
  Future<void> dispose() async {}
}

class _FakeNetworkStatusProvider implements NetworkStatusProvider {
  _FakeNetworkStatusProvider([
    this.connectionType = NetworkConnectionType.wifi,
  ]);

  NetworkConnectionType connectionType;

  @override
  Future<NetworkConnectionType> currentConnectionType() async =>
      connectionType;
}

class _FakeLangIdBackend implements LanguageIdBackend {
  bool available = true;
  bool throwOnCheck = false;
  List<LanguageCandidate> candidates = const [
    LanguageCandidate(languageTag: 'en', confidence: 0.95),
  ];
  final List<String> identifiedInputs = <String>[];

  @override
  Future<bool> checkAvailability() async {
    if (throwOnCheck) {
      throw PlatformException(code: 'NO_LANG_ID');
    }
    return available;
  }

  @override
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text) async {
    identifiedInputs.add(text);
    return candidates;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  group('TranslationSettingsStore', () {
    test('defaults to device locale and falls back to English when unsupported', () {
      final zhStore = TranslationSettingsStore(deviceLocaleTag: 'zh_CN');
      expect(zhStore.settings.targetLanguage, TranslateLanguage.chinese);

      final jaStore = TranslationSettingsStore(deviceLocaleTag: 'ja-JP');
      expect(jaStore.settings.targetLanguage, TranslateLanguage.japanese);

      final fallbackStore = TranslationSettingsStore(deviceLocaleTag: 'xx-ZZ');
      expect(fallbackStore.settings.targetLanguage, TranslateLanguage.english);
    });

    test('persists target language to JSON file and reloads', () async {
      final dir = await Directory.systemTemp.createTemp('memo-tsettings-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/translation_settings.json');

      final store1 = TranslationSettingsStore(
        deviceLocaleTag: 'en-US',
        storageFileProvider: () async => file,
      );
      await store1.selectTargetLanguage(TranslateLanguage.japanese);
      expect(store1.settings.targetLanguage, TranslateLanguage.japanese);

      final store2 = TranslationSettingsStore(
        deviceLocaleTag: 'en-US',
        storageFileProvider: () async => file,
      );
      await store2.load();
      expect(store2.settings.targetLanguage, TranslateLanguage.japanese);
    });

    test('persists deletedLanguages while keeping backward compatibility with legacy JSON', () async {
      final dir = await Directory.systemTemp.createTemp('memo-tsettings-del-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/translation_settings.json');
      await file.writeAsString('{"targetLanguage":"zh"}');

      final legacyStore = TranslationSettingsStore(
        deviceLocaleTag: 'en-US',
        storageFileProvider: () async => file,
      );
      await legacyStore.load();
      expect(legacyStore.settings.targetLanguage, TranslateLanguage.chinese);
      expect(legacyStore.settings.deletedLanguages, isEmpty);

      await legacyStore.markLanguageDeleted(TranslateLanguage.french);
      await legacyStore.markLanguageDeleted(TranslateLanguage.chinese);

      final reloaded = TranslationSettingsStore(
        deviceLocaleTag: 'en-US',
        storageFileProvider: () async => file,
      );
      await reloaded.load();
      expect(
        reloaded.settings.deletedLanguages,
        {TranslateLanguage.french, TranslateLanguage.chinese},
      );

      await reloaded.selectTargetLanguage(TranslateLanguage.chinese);
      expect(
        reloaded.settings.deletedLanguages,
        {TranslateLanguage.french},
      );
    });
  });

  group('TranslationService capability & translation', () {
    test('capability detection returns false gracefully on unsupported/error without throwing', () async {
      final translator = _FakeTranslatorBackend()..throwOnCheck = true;
      final langId = _FakeLangIdBackend();
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      final ok = await service.ensureAvailabilityChecked();
      expect(ok, isFalse);
      expect(service.isAvailable, isFalse);

      final outcome = await service.translateSentence(rawText: 'Hello.');
      expect(outcome, isA<TranslationFailed>());
      expect((outcome as TranslationFailed).message, isNot(contains('MissingPluginException')));
    });

    test('capability detection returns false when languageId probe fails', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend()..throwOnCheck = true;
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      expect(await service.ensureAvailabilityChecked(), isFalse);
      expect(service.isAvailable, isFalse);
    });

    test('selecting target language triggers Wi-Fi pre-download', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'en-US'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );
      await service.ensureAvailabilityChecked();

      await service.selectAndPredownloadTargetLanguage(TranslateLanguage.chinese);
      expect(
        translator.downloadCalls,
        contains((TranslateLanguage.chinese, true)),
      );
      expect(service.isTargetModelDownloaded, isTrue);
    });

    test('downloads missing models on first translate tap, then caches result', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      final stages = <String>[];
      final first = await service.translateSentence(
        rawText: '<b>Hello</b> [sound:a.mp3] world.',
        onProgress: stages.add,
      );

      expect(first, isA<TranslationSuccess>());
      final success1 = first as TranslationSuccess;
      expect(success1.translatedText, '[zh] Hello world.');
      expect(success1.fromCache, isFalse);
      expect(stages, contains('downloading'));
      expect(
        translator.downloadCalls,
        containsAll([
          (TranslateLanguage.english, false),
          (TranslateLanguage.chinese, false),
        ]),
      );
      expect(translator.translateCalls, 1);

      // Second call hits cache and does not invoke translator again.
      final second = await service.translateSentence(
        rawText: 'Hello world.',
      );
      expect(second, isA<TranslationSuccess>());
      final success2 = second as TranslationSuccess;
      expect(success2.fromCache, isTrue);
      expect(success2.translatedText, '[zh] Hello world.');
      expect(translator.translateCalls, 1);
    });

    test('skips translation when source equals target language', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend()
        ..candidates = const [
          LanguageCandidate(languageTag: 'zh', confidence: 0.99),
        ];
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      final outcome = await service.translateSentence(rawText: '你好世界。');
      expect(outcome, isA<TranslationSameLanguage>());
      expect(translator.downloadCalls, isEmpty);
      expect(translator.translateCalls, 0);
    });

    test('returns candidates on low-confidence LangID and translates after user override', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend()
        ..candidates = const [
          LanguageCandidate(languageTag: 'es', confidence: 0.30),
          LanguageCandidate(languageTag: 'it', confidence: 0.25),
        ];
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      final first = await service.translateSentence(rawText: 'Hola');
      expect(first, isA<TranslationNeedsSourceConfirmation>());
      expect(
        (first as TranslationNeedsSourceConfirmation).candidates,
        [TranslateLanguage.spanish, TranslateLanguage.italian],
      );
      expect(translator.translateCalls, 0);

      final second = await service.translateSentence(
        rawText: 'Hola',
        sourceOverride: TranslateLanguage.spanish,
      );
      expect(second, isA<TranslationSuccess>());
      expect((second as TranslationSuccess).sourceLanguage, TranslateLanguage.spanish);
      expect(translator.translateCalls, 1);
    });

    test('unrevealed cloze text never reaches LangID or translator', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      final outcome = await service.translateSentence(
        rawText: 'Paris is the {{c1::secretanswer}} of France.',
        revealed: false,
        activeClozeOrd: 0,
      );
      expect(outcome, isA<TranslationSuccess>());
      expect(langId.identifiedInputs.single, isNot(contains('secretanswer')));
      expect(translator.translatedInputs.single, isNot(contains('secretanswer')));
    });

    test('model download failure and translate error return friendly Chinese error', () async {
      final translator = _FakeTranslatorBackend()..failDownload = true;
      final langId = _FakeLangIdBackend();
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      final downloadFail = await service.translateSentence(rawText: 'Hello.');
      expect(downloadFail, isA<TranslationFailed>());
      expect((downloadFail as TranslationFailed).message, contains('下载'));

      translator
        ..failDownload = false
        ..throwOnTranslate = true;
      final translateFail = await service.translateSentence(rawText: 'Hello again.');
      expect(translateFail, isA<TranslationFailed>());
      expect(
        (translateFail as TranslationFailed).message,
        isNot(contains('internal failure')),
      );
    });
  });

  group('Cellular confirmation (Requirement 1)', () {
    test('cellular with missing models cancels cleanly when declined', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final network = _FakeNetworkStatusProvider(NetworkConnectionType.cellular);
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
        networkStatusProvider: network,
      );

      var confirmCalls = 0;
      List<TranslateLanguage>? promptedMissing;
      final stages = <String>[];

      final outcome = await service.translateSentence(
        rawText: 'Hello world.',
        onProgress: stages.add,
        confirmCellularDownload: (missing) async {
          confirmCalls++;
          promptedMissing = missing;
          return false;
        },
      );

      expect(outcome, isA<TranslationDownloadCancelled>());
      expect(confirmCalls, 1);
      expect(
        promptedMissing,
        [TranslateLanguage.english, TranslateLanguage.chinese],
      );
      expect(stages, isNot(contains('downloading')));
      expect(translator.downloadCalls, isEmpty);
      expect(translator.translateCalls, 0);
    });

    test('cellular with missing models downloads (isWifiRequired: false) and translates when confirmed', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final network = _FakeNetworkStatusProvider(NetworkConnectionType.cellular);
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
        networkStatusProvider: network,
      );

      final stages = <String>[];
      final outcome = await service.translateSentence(
        rawText: 'Hello world.',
        onProgress: stages.add,
        confirmCellularDownload: (_) async => true,
      );

      expect(outcome, isA<TranslationSuccess>());
      expect(stages, contains('downloading'));
      expect(
        translator.downloadCalls,
        [
          (TranslateLanguage.english, false),
          (TranslateLanguage.chinese, false),
        ],
      );
      expect(translator.translateCalls, 1);
    });

    test('cellular with null confirmCellularDownload cancels safely without downloading', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final network = _FakeNetworkStatusProvider(NetworkConnectionType.cellular);
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
        networkStatusProvider: network,
      );

      final outcome = await service.translateSentence(rawText: 'Hello.');
      expect(outcome, isA<TranslationDownloadCancelled>());
      expect(translator.downloadCalls, isEmpty);
      expect(translator.translateCalls, 0);
    });

    test('wifi or unknown network downloads without invoking cellular confirmation', () async {
      for (final conn in [NetworkConnectionType.wifi, NetworkConnectionType.unknown]) {
        final translator = _FakeTranslatorBackend();
        final langId = _FakeLangIdBackend();
        final network = _FakeNetworkStatusProvider(conn);
        final service = TranslationService(
          settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
          translatorBackend: translator,
          languageIdBackend: langId,
          cacheStore: InMemoryTranslationCache(),
          networkStatusProvider: network,
        );

        var confirmCalls = 0;
        final outcome = await service.translateSentence(
          rawText: 'Hello.',
          confirmCellularDownload: (_) async {
            confirmCalls++;
            return false;
          },
        );
        expect(outcome, isA<TranslationSuccess>());
        expect(confirmCalls, 0);
        expect(
          translator.downloadCalls,
          [
            (TranslateLanguage.english, false),
            (TranslateLanguage.chinese, false),
          ],
        );
      }
    });

    test('cellular skips confirmation when models already downloaded or cached', () async {
      final translator = _FakeTranslatorBackend()
        ..downloaded.addAll([TranslateLanguage.english, TranslateLanguage.chinese]);
      final langId = _FakeLangIdBackend();
      final network = _FakeNetworkStatusProvider(NetworkConnectionType.cellular);
      final cache = InMemoryTranslationCache();
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: cache,
        networkStatusProvider: network,
      );

      var confirmCalls = 0;
      final first = await service.translateSentence(
        rawText: 'Hello.',
        confirmCellularDownload: (_) async {
          confirmCalls++;
          return false;
        },
      );
      expect(first, isA<TranslationSuccess>());
      expect(confirmCalls, 0);

      // Even if models are removed from disk later, cache hit still skips confirmation.
      translator.downloaded.clear();
      final second = await service.translateSentence(
        rawText: 'Hello.',
        confirmCellularDownload: (_) async {
          confirmCalls++;
          return false;
        },
      );
      expect(second, isA<TranslationSuccess>());
      expect((second as TranslationSuccess).fromCache, isTrue);
      expect(confirmCalls, 0);
    });

    test('predownload on settings selection keeps isWifiRequired: true even on cellular', () async {
      final translator = _FakeTranslatorBackend();
      final langId = _FakeLangIdBackend();
      final network = _FakeNetworkStatusProvider(NetworkConnectionType.cellular);
      final service = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'en-US'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
        networkStatusProvider: network,
      );

      await service.selectAndPredownloadTargetLanguage(TranslateLanguage.chinese);
      expect(
        translator.downloadCalls,
        [(TranslateLanguage.chinese, true)],
      );
    });
  });

  group('Model management & deletion capability gating (Requirement 3)', () {
    test('refreshDownloadedModels returns models in LanguageCatalog order and deleteDownloadedModel updates state', () async {
      final translator = _FakeTranslatorBackend()
        ..downloaded.addAll([
          TranslateLanguage.french,
          TranslateLanguage.chinese,
          TranslateLanguage.english,
        ]);
      final langId = _FakeLangIdBackend();
      final settingsStore = TranslationSettingsStore(deviceLocaleTag: 'zh-CN');
      final service = TranslationService(
        settingsStore: settingsStore,
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );

      await service.ensureAvailabilityChecked();
      expect(
        service.downloadedModels,
        [
          TranslateLanguage.chinese,
          TranslateLanguage.english,
          TranslateLanguage.french,
        ],
      );

      final deleted = await service.deleteDownloadedModel(TranslateLanguage.chinese);
      expect(deleted, isTrue);
      expect(translator.deleteCalls, [TranslateLanguage.chinese]);
      expect(
        service.downloadedModels,
        [TranslateLanguage.english, TranslateLanguage.french],
      );
      expect(service.deletedLanguages, contains(TranslateLanguage.chinese));
      expect(service.isTargetModelDownloaded, isFalse);

      // Failure or exception never throws raw error.
      translator.throwOnDelete = true;
      final failed = await service.deleteDownloadedModel(TranslateLanguage.english);
      expect(failed, isFalse);
      expect(service.downloadedModels, contains(TranslateLanguage.english));
    });

    test('deleting target or source language hides injection capability and re-selecting target restores it', () async {
      final translator = _FakeTranslatorBackend()
        ..downloaded.addAll([
          TranslateLanguage.chinese,
          TranslateLanguage.english,
          TranslateLanguage.french,
        ]);
      final langId = _FakeLangIdBackend();
      final settingsStore = TranslationSettingsStore(deviceLocaleTag: 'zh-CN');
      final service = TranslationService(
        settingsStore: settingsStore,
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );
      await service.ensureAvailabilityChecked();

      expect(
        await service.canInjectForCard(
          context: const CardLanguageContext(deckName: 'French Deck'),
          sampleText: 'Bonjour',
        ),
        isTrue,
      );

      // Delete French source model: French card hidden, English card still allowed.
      await service.deleteDownloadedModel(TranslateLanguage.french);
      expect(
        service.isBlockedByDeletedModelSync(
          context: const CardLanguageContext(deckName: 'French Deck'),
          sampleText: 'Bonjour',
        ),
        isTrue,
      );
      expect(
        await service.canInjectForCard(
          context: const CardLanguageContext(deckName: 'French Deck'),
          sampleText: 'Bonjour',
        ),
        isFalse,
      );

      // LangID-resolved French card (neutral deck) also hidden.
      langId.candidates = const [
        LanguageCandidate(languageTag: 'fr', confidence: 0.9),
      ];
      expect(
        await service.canInjectForCard(
          context: const CardLanguageContext(deckName: 'Mixed'),
          sampleText: 'Bonjour',
        ),
        isFalse,
      );

      // English card stays enabled.
      langId.candidates = const [
        LanguageCandidate(languageTag: 'en', confidence: 0.9),
      ];
      expect(
        await service.canInjectForCard(
          context: const CardLanguageContext(deckName: 'Mixed'),
          sampleText: 'Hello world',
        ),
        isTrue,
      );

      // Deleting target language blocks all cards.
      await service.deleteDownloadedModel(TranslateLanguage.chinese);
      expect(
        service.isBlockedByDeletedModelSync(
          context: const CardLanguageContext(deckName: 'English'),
          sampleText: 'Hello',
        ),
        isTrue,
      );
      expect(
        await service.canInjectForCard(
          context: const CardLanguageContext(deckName: 'English'),
          sampleText: 'Hello',
        ),
        isFalse,
      );

      // Re-selecting deleted target language clears deleted marker and restores capability.
      await service.selectAndPredownloadTargetLanguage(TranslateLanguage.chinese);
      expect(service.deletedLanguages, isNot(contains(TranslateLanguage.chinese)));
      expect(
        await service.canInjectForCard(
          context: const CardLanguageContext(deckName: 'English'),
          sampleText: 'Hello',
        ),
        isTrue,
      );
    });
  });
}
