import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:memojourney/translation/network_status.dart';
import 'package:memojourney/translation/source_language_resolver.dart';
import 'package:memojourney/translation/translation_backend.dart';
import 'package:memojourney/translation/translation_bridge_controller.dart';
import 'package:memojourney/translation/translation_cache.dart';
import 'package:memojourney/translation/translation_service.dart';
import 'package:memojourney/translation/translation_settings.dart';

class _FakeTranslator implements TranslationEngineBackend {
  final Set<TranslateLanguage> downloaded = {
    TranslateLanguage.english,
    TranslateLanguage.chinese,
    TranslateLanguage.spanish,
  };
  int translateCalls = 0;

  @override
  Future<bool> checkAvailability() async => true;

  @override
  Future<bool> isModelDownloaded(TranslateLanguage language) async =>
      downloaded.contains(language);

  @override
  Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = true,
  }) async {
    downloaded.add(language);
    return true;
  }

  @override
  Future<bool> deleteModel(TranslateLanguage language) async {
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
    return '[${target.bcpCode}] $text';
  }

  @override
  Future<void> dispose() async {}
}

class _FakeLangId implements LanguageIdBackend {
  List<LanguageCandidate> candidates = const [
    LanguageCandidate(languageTag: 'en', confidence: 0.95),
  ];

  @override
  Future<bool> checkAvailability() async => true;

  @override
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text) async =>
      candidates;

  @override
  Future<void> dispose() async {}
}

void main() {
  late _FakeTranslator translator;
  late _FakeLangId langId;
  late TranslationService service;
  late List<String> pushedScripts;
  late TranslationBridgeController controller;

  setUp(() async {
    translator = _FakeTranslator();
    langId = _FakeLangId();
    service = TranslationService(
      settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
      translatorBackend: translator,
      languageIdBackend: langId,
      cacheStore: InMemoryTranslationCache(),
    );
    await service.ensureAvailabilityChecked();
    pushedScripts = <String>[];
    controller = TranslationBridgeController(
      translationService: service,
      onPushScript: pushedScripts.add,
    );
  });

  test('beginCardSide returns injection script when available, null when unavailable', () async {
    final script = controller.beginCardSide(
      cardKey: 'card-1-q',
      context: const CardLanguageContext(deckName: 'Test'),
      revealed: false,
    );
    expect(script, isNotNull);
    expect(controller.activeToken, isNotNull);
    expect(script, contains(controller.activeToken!));

    final unavailableService = TranslationService(
      settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
      translatorBackend: translator,
      languageIdBackend: _UnavailableLangId(),
      cacheStore: InMemoryTranslationCache(),
    );
    await unavailableService.ensureAvailabilityChecked();
    final disabledController = TranslationBridgeController(
      translationService: unavailableService,
      onPushScript: pushedScripts.add,
    );
    expect(
      disabledController.beginCardSide(
        cardKey: 'card-1-q',
        context: const CardLanguageContext(),
        revealed: false,
      ),
      isNull,
    );
  });

  test('rejects invalid token, unregistered sid, mismatched text, and oversize text', () async {
    controller.beginCardSide(
      cardKey: 'card-1-q',
      context: const CardLanguageContext(),
      revealed: true,
    );
    final token = controller.activeToken!;

    await controller.handleRegister({
      'token': token,
      'items': [
        {'sid': 's0', 'text': 'Hello world.'},
      ],
    });

    final badToken = await controller.handleRequest({
      'token': 'wrong',
      'sid': 's0',
      'text': 'Hello world.',
    });
    expect(badToken['status'], 'error');

    final unknownSid = await controller.handleRequest({
      'token': token,
      'sid': 's999',
      'text': 'Hello world.',
    });
    expect(unknownSid['status'], 'error');

    final forgedText = await controller.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Injected payload',
    });
    expect(forgedText['status'], 'error');

    final hugeText = await controller.handleRegister({
      'token': token,
      'items': [
        {'sid': 's1', 'text': 'x' * 1200},
      ],
    });
    expect(hugeText['status'], 'ok');
    // Oversize item was ignored during registration.
    final reqHuge = await controller.handleRequest({
      'token': token,
      'sid': 's1',
      'text': 'x' * 1200,
    });
    expect(reqHuge['status'], 'error');
    expect(translator.translateCalls, 0);
  });

  test('translates whitelisted request and pushes result via apply script', () async {
    controller.beginCardSide(
      cardKey: 'card-1-q',
      context: const CardLanguageContext(deckName: 'English'),
      revealed: true,
    );
    final token = controller.activeToken!;

    await controller.handleRegister({
      'token': token,
      'items': [
        {'sid': 's0', 'text': 'Hello world.'},
      ],
    });

    final reply = await controller.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hello world.',
    });
    expect(reply['status'], 'ok');
    expect(pushedScripts, isNotEmpty);
    expect(pushedScripts.last, contains('"status":"translated"'));
    expect(pushedScripts.last, contains('[zh] Hello world.'));
  });

  test('handles low-confidence source confirmation and remembers user choice per card', () async {
    langId.candidates = const [
      LanguageCandidate(languageTag: 'es', confidence: 0.31),
      LanguageCandidate(languageTag: 'it', confidence: 0.24),
    ];

    controller.beginCardSide(
      cardKey: 'card-2-q',
      context: const CardLanguageContext(),
      revealed: true,
    );
    final token = controller.activeToken!;

    await controller.handleRegister({
      'token': token,
      'items': [
        {'sid': 's0', 'text': 'Hola'},
      ],
    });

    await controller.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hola',
    });
    expect(pushedScripts.last, contains('"status":"chooseSource"'));
    expect(pushedScripts.last, contains('"code":"es"'));
    expect(translator.translateCalls, 0);

    await controller.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hola',
      'sourceLang': 'es',
    });
    expect(pushedScripts.last, contains('"status":"translated"'));
    expect(pushedScripts.last, contains('[zh] Hola'));
    expect(translator.translateCalls, 1);
  });

  test('invalidate discards in-flight or stale requests from previous card side', () async {
    controller.beginCardSide(
      cardKey: 'card-1-q',
      context: const CardLanguageContext(),
      revealed: false,
    );
    final token = controller.activeToken!;

    await controller.handleRegister({
      'token': token,
      'items': [
        {'sid': 's0', 'text': 'Hello.'},
      ],
    });

    controller.invalidate();
    final reply = await controller.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hello.',
    });
    expect(reply['status'], 'error');
    expect(pushedScripts, isEmpty);
  });

  test('cellular cancel pushes cancelled status and cellular confirm translates', () async {
    final cellTranslator = _FakeTranslator()
      ..downloaded.remove(TranslateLanguage.english);
    final cellNetwork = _FakeNetworkStatus(NetworkConnectionType.cellular);
    final cellService = TranslationService(
      settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
      translatorBackend: cellTranslator,
      languageIdBackend: langId,
      cacheStore: InMemoryTranslationCache(),
      networkStatusProvider: cellNetwork,
    );
    await cellService.ensureAvailabilityChecked();

    var allowDownload = false;
    final cellController = TranslationBridgeController(
      translationService: cellService,
      onPushScript: pushedScripts.add,
      onConfirmCellularDownload: (_) async => allowDownload,
    );

    cellController.beginCardSide(
      cardKey: 'card-cell',
      context: const CardLanguageContext(deckName: 'English'),
      revealed: true,
    );
    final token = cellController.activeToken!;
    await cellController.handleRegister({
      'token': token,
      'items': [
        {'sid': 's0', 'text': 'Hello.'},
      ],
    });

    await cellController.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hello.',
    });
    expect(pushedScripts.last, contains('"status":"cancelled"'));
    expect(pushedScripts.last, isNot(contains('"status":"error"')));
    expect(cellTranslator.translateCalls, 0);

    allowDownload = true;
    await cellController.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hello.',
    });
    expect(pushedScripts.last, contains('"status":"translated"'));
    expect(cellTranslator.translateCalls, 1);
  });

  test('pushes downloading and translating progress before final translation and allows retry after download failure',
      () async {
    final dlTranslator = _FailingThenSuccessTranslator()
      ..downloaded.remove(TranslateLanguage.chinese);
    final dlService = TranslationService(
      settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
      translatorBackend: dlTranslator,
      languageIdBackend: langId,
      cacheStore: InMemoryTranslationCache(),
      networkStatusProvider: _FakeNetworkStatus(NetworkConnectionType.wifi),
    );
    await dlService.ensureAvailabilityChecked();
    final dlController = TranslationBridgeController(
      translationService: dlService,
      onPushScript: pushedScripts.add,
    );

    dlController.beginCardSide(
      cardKey: 'card-dl',
      context: const CardLanguageContext(deckName: 'English'),
      revealed: true,
    );
    final token = dlController.activeToken!;
    await dlController.handleRegister({
      'token': token,
      'items': [
        {'sid': 's0', 'text': 'Hello.'},
      ],
    });

    // First attempt: download throws -> explicit error pushed, token stays valid
    await dlController.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hello.',
    });
    expect(pushedScripts.any((s) => s.contains('"status":"downloading"')), isTrue);
    expect(pushedScripts.last, contains('"status":"error"'));
    expect(pushedScripts.last, contains('下载失败'));
    expect(dlController.activeToken, token);

    // Retry with same token succeeds and pushes downloading -> translating -> translated
    pushedScripts.clear();
    dlTranslator.failNextDownload = false;
    await dlController.handleRequest({
      'token': token,
      'sid': 's0',
      'text': 'Hello.',
    });
    expect(pushedScripts.any((s) => s.contains('"status":"downloading"')), isTrue);
    expect(pushedScripts.any((s) => s.contains('"status":"translating"')), isTrue);
    expect(pushedScripts.last, contains('"status":"translated"'));
    expect(pushedScripts.last, contains('[zh] Hello.'));
  });

  test('beginCardSide returns null when target or metadata source model is deleted', () async {
    await service.deleteDownloadedModel(TranslateLanguage.spanish);
    expect(
      controller.beginCardSide(
        cardKey: 'es-card',
        context: const CardLanguageContext(deckName: 'Spanish'),
        revealed: false,
        sampleText: 'Hola',
      ),
      isNull,
    );

    expect(
      controller.beginCardSide(
        cardKey: 'en-card',
        context: const CardLanguageContext(deckName: 'English'),
        revealed: false,
        sampleText: 'Hello',
      ),
      isNotNull,
    );

    await service.deleteDownloadedModel(TranslateLanguage.chinese);
    expect(
      controller.beginCardSide(
        cardKey: 'en-card-2',
        context: const CardLanguageContext(deckName: 'English'),
        revealed: false,
        sampleText: 'Hello',
      ),
      isNull,
    );
  });
}

class _FakeNetworkStatus implements NetworkStatusProvider {
  _FakeNetworkStatus(this.type);
  NetworkConnectionType type;

  @override
  Future<NetworkConnectionType> currentConnectionType() async => type;
}

class _UnavailableLangId implements LanguageIdBackend {
  @override
  Future<bool> checkAvailability() async => false;

  @override
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text) async =>
      const [];

  @override
  Future<void> dispose() async {}
}

class _FailingThenSuccessTranslator extends _FakeTranslator {
  bool failNextDownload = true;

  @override
  Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = true,
  }) async {
    if (failNextDownload) {
      throw Exception('network error');
    }
    return super.downloadModel(language, isWifiRequired: isWifiRequired);
  }
}
