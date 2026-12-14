import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'language_catalog.dart';
import 'network_status.dart';
import 'sentence_sanitizer.dart';
import 'source_language_resolver.dart';
import 'translation_backend.dart';
import 'translation_cache.dart';
import 'translation_settings.dart';

typedef CellularDownloadConfirmer = Future<bool> Function(
  List<TranslateLanguage> missingModels,
);

sealed class TranslationOutcome {
  const TranslationOutcome();
}

final class TranslationSuccess extends TranslationOutcome {
  const TranslationSuccess({
    required this.translatedText,
    required this.sourceLanguage,
    required this.targetLanguage,
    required this.fromCache,
  });

  final String translatedText;
  final TranslateLanguage sourceLanguage;
  final TranslateLanguage targetLanguage;
  final bool fromCache;
}

final class TranslationNeedsSourceConfirmation extends TranslationOutcome {
  const TranslationNeedsSourceConfirmation({required this.candidates});

  final List<TranslateLanguage> candidates;
}

final class TranslationSameLanguage extends TranslationOutcome {
  const TranslationSameLanguage({required this.language});

  final TranslateLanguage language;
}

final class TranslationDownloadCancelled extends TranslationOutcome {
  const TranslationDownloadCancelled();
}

final class TranslationFailed extends TranslationOutcome {
  const TranslationFailed({required this.message});

  final String message;
}

/// Orchestrates capability probing, Wi-Fi model pre-download, on-demand
/// model download with cellular confirmation, model management,
/// source-language resolution, caching, and offline ML Kit translation.
class TranslationService extends ChangeNotifier {
  TranslationService({
    required this.settingsStore,
    required TranslationEngineBackend translatorBackend,
    required LanguageIdBackend languageIdBackend,
    TranslationCacheStore? cacheStore,
    Future<TranslationCacheStore> Function()? cacheOpener,
    NetworkStatusProvider? networkStatusProvider,
    double confidenceThreshold = 0.5,
  })  : _translatorBackend = translatorBackend, // ignore: prefer_initializing_formals
        _languageIdBackend = languageIdBackend,
        _cacheStore = cacheStore, // ignore: prefer_initializing_formals
        _cacheOpener = cacheOpener, // ignore: prefer_initializing_formals
        _networkStatusProvider =
            networkStatusProvider ?? MethodChannelNetworkStatusProvider(),
        _sourceResolver = SourceLanguageResolver(
          languageIdBackend: languageIdBackend,
          confidenceThreshold: confidenceThreshold,
        );

  final TranslationSettingsStore settingsStore;
  final TranslationEngineBackend _translatorBackend;
  final LanguageIdBackend _languageIdBackend;
  final SourceLanguageResolver _sourceResolver;
  final Future<TranslationCacheStore> Function()? _cacheOpener;
  final NetworkStatusProvider _networkStatusProvider;

  TranslationCacheStore? _cacheStore;
  Future<TranslationCacheStore>? _openingCache;
  Future<bool>? _availabilityFuture;

  bool _availabilityChecked = false;
  bool _isAvailable = false;
  bool? _isTargetModelDownloaded;
  bool _isDownloadingTargetModel = false;
  String? _statusMessage;

  List<TranslateLanguage> _downloadedModels = const <TranslateLanguage>[];
  bool _isLoadingModels = false;
  final Set<TranslateLanguage> _deletingModels = <TranslateLanguage>{};

  bool get availabilityChecked => _availabilityChecked;
  bool get isAvailable => _isAvailable;
  bool? get isTargetModelDownloaded => _isTargetModelDownloaded;
  bool get isDownloadingTargetModel => _isDownloadingTargetModel;
  String? get statusMessage => _statusMessage;
  List<TranslateLanguage> get downloadedModels => _downloadedModels;
  bool get isLoadingModels => _isLoadingModels;
  Set<TranslateLanguage> get deletingModels =>
      Set<TranslateLanguage>.unmodifiable(_deletingModels);
  Set<TranslateLanguage> get deletedLanguages =>
      settingsStore.settings.deletedLanguages;

  /// Probes platform, translator model manager, and language identifier once.
  /// Never throws; sets [isAvailable] to false if any component is unavailable.
  Future<bool> ensureAvailabilityChecked() {
    if (_availabilityChecked) return Future<bool>.value(_isAvailable);
    return _availabilityFuture ??= _probeAvailability();
  }

  Future<bool> _probeAvailability() async {
    await settingsStore.load();
    var ok = false;
    try {
      final translatorOk = await _translatorBackend.checkAvailability();
      final langIdOk = await _languageIdBackend.checkAvailability();
      ok = translatorOk && langIdOk;
    } catch (_) {
      ok = false;
    }
    _availabilityChecked = true;
    _isAvailable = ok;
    if (ok) {
      await refreshDownloadedModels();
    } else {
      _downloadedModels = const <TranslateLanguage>[];
      _isTargetModelDownloaded = null;
      _statusMessage = '当前设备暂不支持端侧翻译';
    }
    _availabilityFuture = null;
    notifyListeners();
    return ok;
  }

  /// Refreshes whether the currently selected target language model exists locally.
  Future<void> refreshTargetModelStatus() async {
    if (!_isAvailable) return;
    try {
      final target = settingsStore.settings.targetLanguage;
      _isTargetModelDownloaded =
          await _translatorBackend.isModelDownloaded(target);
      if (deletedLanguages.contains(target) &&
          _isTargetModelDownloaded != true) {
        _statusMessage = '当前目标语言模型已删除，重新选择目标语言可恢复';
      } else {
        _statusMessage = _isTargetModelDownloaded == true
            ? '离线模型已就绪'
            : '离线模型未下载，点击翻译或在 Wi-Fi 下自动获取';
      }
    } catch (_) {
      _isTargetModelDownloaded = null;
      _statusMessage = null;
    }
    notifyListeners();
  }

  /// Scans all catalogued languages to list locally downloaded ML Kit models.
  Future<List<TranslateLanguage>> refreshDownloadedModels() async {
    if (!_isAvailable) {
      _downloadedModels = const <TranslateLanguage>[];
      notifyListeners();
      return _downloadedModels;
    }
    _isLoadingModels = true;
    notifyListeners();

    final found = <TranslateLanguage>[];
    for (final lang in LanguageCatalog.orderedLanguages()) {
      try {
        if (await _translatorBackend.isModelDownloaded(lang)) {
          found.add(lang);
          await settingsStore.clearLanguageDeleted(lang);
        }
      } catch (_) {
        // Ignore single-language probe errors.
      }
    }
    _downloadedModels = List<TranslateLanguage>.unmodifiable(found);

    final target = settingsStore.settings.targetLanguage;
    _isTargetModelDownloaded = found.contains(target);
    if (deletedLanguages.contains(target) &&
        _isTargetModelDownloaded != true) {
      _statusMessage = '当前目标语言模型已删除，重新选择目标语言可恢复';
    } else {
      _statusMessage = _isTargetModelDownloaded == true
          ? '离线模型已就绪'
          : '离线模型未下载，点击翻译或在 Wi-Fi 下自动获取';
    }

    _isLoadingModels = false;
    notifyListeners();
    return _downloadedModels;
  }

  /// Deletes a single downloaded offline language model from local storage.
  Future<bool> deleteDownloadedModel(TranslateLanguage language) async {
    if (!await ensureAvailabilityChecked()) return false;
    if (_deletingModels.contains(language)) return false;

    _deletingModels.add(language);
    notifyListeners();

    var ok = false;
    try {
      ok = await _translatorBackend.deleteModel(language);
      if (ok) {
        _downloadedModels = List<TranslateLanguage>.unmodifiable(
          _downloadedModels.where((lang) => lang != language),
        );
        await settingsStore.markLanguageDeleted(language);
        if (settingsStore.settings.targetLanguage == language) {
          _isTargetModelDownloaded = false;
          _statusMessage = '当前目标语言模型已删除，重新选择目标语言可恢复';
        }
      }
    } catch (_) {
      ok = false;
    } finally {
      _deletingModels.remove(language);
      notifyListeners();
    }
    return ok;
  }

  /// Synchronous capability check for whether [context] + [sampleText] is
  /// blocked because the target language or metadata source language was deleted.
  bool isBlockedByDeletedModelSync({
    CardLanguageContext context = const CardLanguageContext(),
    String sampleText = '',
  }) {
    if (!_isAvailable) return true;
    final deleted = deletedLanguages;
    if (deleted.contains(settingsStore.settings.targetLanguage)) return true;
    if (deleted.isEmpty) return false;

    final metaLang = _sourceResolver.inferMetadataLanguage(
      context: context,
      text: sampleText,
    );
    if (metaLang != null && deleted.contains(metaLang)) {
      return true;
    }
    return false;
  }

  /// Asynchronous capability check (including LangID when metadata is absent)
  /// to decide whether translation buttons may be injected for this card.
  Future<bool> canInjectForCard({
    CardLanguageContext context = const CardLanguageContext(),
    String sampleText = '',
  }) async {
    if (!await ensureAvailabilityChecked()) return false;
    final deleted = deletedLanguages;
    if (deleted.contains(settingsStore.settings.targetLanguage)) return false;
    if (deleted.isEmpty) return true;

    final metaLang = _sourceResolver.inferMetadataLanguage(
      context: context,
      text: sampleText,
    );
    if (metaLang != null) {
      return !deleted.contains(metaLang);
    }

    if (sampleText.trim().isNotEmpty) {
      final res = await _sourceResolver.resolve(
        text: sampleText,
        context: context,
      );
      if (res is SourceLanguageResolved && deleted.contains(res.language)) {
        return false;
      }
    }
    return true;
  }

  /// Persists a newly chosen target language and pre-downloads its model on Wi-Fi.
  Future<void> selectAndPredownloadTargetLanguage(
    TranslateLanguage language,
  ) async {
    await settingsStore.selectTargetLanguage(language);
    if (!await ensureAvailabilityChecked()) return;
    await predownloadTargetModel(language);
  }

  /// Downloads [language] on Wi-Fi only if not already present.
  Future<bool> predownloadTargetModel(TranslateLanguage language) async {
    if (!await ensureAvailabilityChecked()) return false;
    try {
      final already = await _translatorBackend.isModelDownloaded(language);
      if (already) {
        _addDownloadedModel(language);
        await settingsStore.clearLanguageDeleted(language);
        if (settingsStore.settings.targetLanguage == language) {
          _isTargetModelDownloaded = true;
          _statusMessage = '离线模型已就绪';
          notifyListeners();
        }
        return true;
      }
      _isDownloadingTargetModel = true;
      _statusMessage = '正在 Wi-Fi 下预下载模型…';
      notifyListeners();

      final ok = await _translatorBackend.downloadModel(
        language,
        isWifiRequired: true,
      );
      _isDownloadingTargetModel = false;
      if (ok) {
        _addDownloadedModel(language);
        await settingsStore.clearLanguageDeleted(language);
      }
      if (settingsStore.settings.targetLanguage == language) {
        _isTargetModelDownloaded = ok;
        _statusMessage = ok ? '离线模型已就绪' : '需连接 Wi-Fi 以预下载模型';
      }
      notifyListeners();
      return ok;
    } catch (_) {
      _isDownloadingTargetModel = false;
      if (settingsStore.settings.targetLanguage == language) {
        _isTargetModelDownloaded = false;
        _statusMessage = '预下载模型失败，将在首次翻译时重试';
      }
      notifyListeners();
      return false;
    }
  }

  /// Translates one sentence after sanitization, source resolution, caching,
  /// and on-demand model download (with cellular confirmation). Never throws.
  Future<TranslationOutcome> translateSentence({
    required String rawText,
    CardLanguageContext context = const CardLanguageContext(),
    TranslateLanguage? sourceOverride,
    bool revealed = true,
    int activeClozeOrd = 0,
    void Function(String stage)? onProgress,
    CellularDownloadConfirmer? confirmCellularDownload,
  }) async {
    try {
      if (!await ensureAvailabilityChecked()) {
        return const TranslationFailed(message: '当前设备暂不支持端侧翻译');
      }

      final cleaned = SentenceSanitizer.sanitize(
        rawText,
        revealed: revealed,
        activeClozeOrd: activeClozeOrd,
      );
      if (!SentenceSanitizer.isTranslatable(cleaned)) {
        return const TranslationFailed(message: '无可翻译文本');
      }

      final resolution = await _sourceResolver.resolve(
        text: cleaned,
        context: context,
        sourceOverride: sourceOverride,
      );

      switch (resolution) {
        case SourceLanguageNeedsConfirmation(:final candidates):
          return TranslationNeedsSourceConfirmation(candidates: candidates);
        case SourceLanguageResolved(:final language):
          final target = settingsStore.settings.targetLanguage;
          if (language == target) {
            return TranslationSameLanguage(language: target);
          }

          if (deletedLanguages.contains(target) ||
              deletedLanguages.contains(language)) {
            return const TranslationFailed(message: '离线模型已删除，请重新选择语言');
          }

          final cache = await _getCache();
          final cached = await cache.get(
            sentence: cleaned,
            source: language,
            target: target,
          );
          if (cached != null) {
            return TranslationSuccess(
              translatedText: cached,
              sourceLanguage: language,
              targetLanguage: target,
              fromCache: true,
            );
          }

          final sourceReady =
              await _translatorBackend.isModelDownloaded(language);
          final targetReady = await _translatorBackend.isModelDownloaded(target);
          if (!sourceReady || !targetReady) {
            final missingModels = <TranslateLanguage>[
              if (!sourceReady) language,
              if (!targetReady) target,
            ];
            final connectionType =
                await _networkStatusProvider.currentConnectionType();
            if (connectionType == NetworkConnectionType.cellular) {
              if (confirmCellularDownload == null) {
                return const TranslationDownloadCancelled();
              }
              final confirmed = await confirmCellularDownload(missingModels);
              if (!confirmed) {
                return const TranslationDownloadCancelled();
              }
            }

            onProgress?.call('downloading');
            var downloadedAnyModel = false;
            if (!sourceReady) {
              var ok = false;
              try {
                ok = await _translatorBackend.downloadModel(
                  language,
                  isWifiRequired: false,
                );
              } catch (_) {
                ok = false;
              }
              if (!ok) {
                return const TranslationFailed(
                  message: '源语言模型下载失败，请检查网络连接后重试',
                );
              }
              _addDownloadedModel(language);
              await settingsStore.clearLanguageDeleted(language);
              downloadedAnyModel = true;
            }
            if (!targetReady) {
              var ok = false;
              try {
                ok = await _translatorBackend.downloadModel(
                  target,
                  isWifiRequired: false,
                );
              } catch (_) {
                ok = false;
              }
              if (!ok) {
                if (downloadedAnyModel) {
                  notifyListeners();
                }
                return const TranslationFailed(
                  message: '目标语言模型下载失败，请检查网络连接后重试',
                );
              }
              _addDownloadedModel(target);
              await settingsStore.clearLanguageDeleted(target);
              _isTargetModelDownloaded = true;
              _statusMessage = '离线模型已就绪';
            }
            notifyListeners();
          }

          onProgress?.call('translating');
          final translated = await _translatorBackend.translate(
            text: cleaned,
            source: language,
            target: target,
          );

          await cache.put(
            sentence: cleaned,
            source: language,
            target: target,
            translatedText: translated,
          );

          return TranslationSuccess(
            translatedText: translated,
            sourceLanguage: language,
            targetLanguage: target,
            fromCache: false,
          );
      }
    } catch (_) {
      return const TranslationFailed(message: '翻译暂时不可用，请稍后重试');
    }
  }

  void _addDownloadedModel(TranslateLanguage language) {
    if (_downloadedModels.contains(language)) return;
    final set = <TranslateLanguage>{..._downloadedModels, language};
    _downloadedModels = List<TranslateLanguage>.unmodifiable(
      LanguageCatalog.orderedLanguages().where(set.contains),
    );
  }

  Future<TranslationCacheStore> _getCache() async {
    final existing = _cacheStore;
    if (existing != null) return existing;
    final opener = _cacheOpener;
    if (opener == null) {
      return _cacheStore = InMemoryTranslationCache();
    }
    return _openingCache ??= opener().then((store) {
      _cacheStore = store;
      _openingCache = null;
      return store;
    });
  }

  @override
  Future<void> dispose() async {
    await _translatorBackend.dispose();
    await _languageIdBackend.dispose();
    await _cacheStore?.close();
    super.dispose();
  }
}
