import 'dart:collection';
import 'dart:io';

import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

/// A candidate language returned by language identification.
class LanguageCandidate {
  const LanguageCandidate({
    required this.languageTag,
    required this.confidence,
  });

  final String languageTag;
  final double confidence;
}

/// Abstraction over on-device language identification so tests can inject fakes.
abstract class LanguageIdBackend {
  Future<bool> checkAvailability();
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text);
  Future<void> dispose();
}

/// Abstraction over on-device translation & model management.
abstract class TranslationEngineBackend {
  Future<bool> checkAvailability();
  Future<bool> isModelDownloaded(TranslateLanguage language);
  Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = true,
  });
  Future<bool> deleteModel(TranslateLanguage language);
  Future<String> translate({
    required String text,
    required TranslateLanguage source,
    required TranslateLanguage target,
  });
  Future<void> dispose();
}

/// Real ML Kit language identification backend (Android/iOS only).
///
/// Uses `confidenceThreshold: 0.01` so [identifyPossibleLanguages] returns
/// low-confidence candidates for user confirmation; [SourceLanguageResolver]
/// enforces the higher acceptance threshold (0.5).
class MlKitLanguageIdBackend implements LanguageIdBackend {
  MlKitLanguageIdBackend({bool? isPlatformSupported})
      : _isPlatformSupported =
            isPlatformSupported ?? (Platform.isAndroid || Platform.isIOS);

  final bool _isPlatformSupported;
  LanguageIdentifier? _identifier;

  LanguageIdentifier _ensureIdentifier() {
    return _identifier ??= LanguageIdentifier(confidenceThreshold: 0.01);
  }

  @override
  Future<bool> checkAvailability() async {
    if (!_isPlatformSupported) return false;
    try {
      await _ensureIdentifier().identifyPossibleLanguages('hello');
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text) async {
    if (!_isPlatformSupported || text.trim().isEmpty) {
      return const <LanguageCandidate>[];
    }
    try {
      final results = await _ensureIdentifier().identifyPossibleLanguages(text);
      return results
          .map(
            (r) => LanguageCandidate(
              languageTag: r.languageTag,
              confidence: r.confidence,
            ),
          )
          .toList(growable: false);
    } catch (_) {
      return const <LanguageCandidate>[];
    }
  }

  @override
  Future<void> dispose() async {
    final id = _identifier;
    _identifier = null;
    if (id != null) {
      try {
        await id.close();
      } catch (_) {}
    }
  }
}

/// Real ML Kit on-device translation backend (Android/iOS only).
///
/// Keeps a small LRU cache of active [OnDeviceTranslator] instances (max 4)
/// to avoid reloading 30–150MB native models per sentence while bounding memory.
class MlKitTranslationBackend implements TranslationEngineBackend {
  MlKitTranslationBackend({bool? isPlatformSupported})
      : _isPlatformSupported =
            isPlatformSupported ?? (Platform.isAndroid || Platform.isIOS);

  static const int _maxTranslators = 4;

  final bool _isPlatformSupported;
  OnDeviceTranslatorModelManager? _modelManager;
  final LinkedHashMap<String, OnDeviceTranslator> _translators =
      LinkedHashMap<String, OnDeviceTranslator>();

  OnDeviceTranslatorModelManager _ensureModelManager() {
    return _modelManager ??= OnDeviceTranslatorModelManager();
  }

  @override
  Future<bool> checkAvailability() async {
    if (!_isPlatformSupported) return false;
    try {
      await _ensureModelManager()
          .isModelDownloaded(TranslateLanguage.english.bcpCode);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> isModelDownloaded(TranslateLanguage language) async {
    if (!_isPlatformSupported) return false;
    return _ensureModelManager().isModelDownloaded(language.bcpCode);
  }

  @override
  Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = true,
  }) async {
    if (!_isPlatformSupported) return false;
    return _ensureModelManager().downloadModel(
      language.bcpCode,
      isWifiRequired: isWifiRequired,
    );
  }

  @override
  Future<bool> deleteModel(TranslateLanguage language) async {
    if (!_isPlatformSupported) return false;
    final code = language.bcpCode;
    final keysToClose = _translators.keys
        .where((key) => key.startsWith('$code->') || key.endsWith('->$code'))
        .toList(growable: false);
    for (final key in keysToClose) {
      final translator = _translators.remove(key);
      if (translator != null) {
        try {
          await translator.close();
        } catch (_) {}
      }
    }
    try {
      return await _ensureModelManager().deleteModel(code);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> translate({
    required String text,
    required TranslateLanguage source,
    required TranslateLanguage target,
  }) async {
    if (!_isPlatformSupported) {
      throw UnsupportedError('On-device translation is unsupported here.');
    }
    final key = '${source.bcpCode}->${target.bcpCode}';
    var translator = _translators.remove(key);
    if (translator == null) {
      if (_translators.length >= _maxTranslators) {
        final oldestKey = _translators.keys.first;
        final evicted = _translators.remove(oldestKey);
        if (evicted != null) {
          try {
            await evicted.close();
          } catch (_) {}
        }
      }
      translator = OnDeviceTranslator(
        sourceLanguage: source,
        targetLanguage: target,
      );
    }
    _translators[key] = translator;
    return translator.translateText(text);
  }

  @override
  Future<void> dispose() async {
    final active = _translators.values.toList();
    _translators.clear();
    for (final translator in active) {
      try {
        await translator.close();
      } catch (_) {}
    }
  }
}
