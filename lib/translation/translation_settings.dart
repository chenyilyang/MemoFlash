import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'language_catalog.dart';

/// Immutable translation settings edited under 我的→设置.
class TranslationSettings {
  const TranslationSettings({
    required this.targetLanguage,
    this.deletedLanguages = const <TranslateLanguage>{},
  });

  final TranslateLanguage targetLanguage;
  final Set<TranslateLanguage> deletedLanguages;

  TranslationSettings copyWith({
    TranslateLanguage? targetLanguage,
    Set<TranslateLanguage>? deletedLanguages,
  }) {
    return TranslationSettings(
      targetLanguage: targetLanguage ?? this.targetLanguage,
      deletedLanguages: deletedLanguages ?? this.deletedLanguages,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TranslationSettings &&
      other.targetLanguage == targetLanguage &&
      setEquals(other.deletedLanguages, deletedLanguages);

  @override
  int get hashCode => Object.hash(
        targetLanguage,
        Object.hashAllUnordered(deletedLanguages),
      );
}

/// Live store for translation settings with optional JSON file persistence.
class TranslationSettingsStore extends ChangeNotifier {
  TranslationSettingsStore({
    TranslationSettings? initial,
    String? deviceLocaleTag,
    Future<File> Function()? storageFileProvider,
  })  : _storageFileProvider = storageFileProvider, // ignore: prefer_initializing_formals
        _settings = initial ??
            TranslationSettings(
              targetLanguage: LanguageCatalog.resolveDefaultTargetLanguage(
                deviceLocaleTag ?? Platform.localeName,
              ),
            );

  final Future<File> Function()? _storageFileProvider;
  TranslationSettings _settings;
  bool _loaded = false;

  TranslationSettings get settings => _settings;

  /// Loads persisted settings from disk if available (idempotent).
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final provider = _storageFileProvider;
    if (provider == null) return;
    try {
      final file = await provider();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, Object?>) {
        var nextTarget = _settings.targetLanguage;
        final code = decoded['targetLanguage'];
        if (code is String) {
          final parsed = LanguageCatalog.fromBcp47(code);
          if (parsed != null) {
            nextTarget = parsed;
          }
        }
        final nextDeleted = <TranslateLanguage>{..._settings.deletedLanguages};
        final rawDeleted = decoded['deletedLanguages'];
        if (rawDeleted is List) {
          nextDeleted.clear();
          for (final item in rawDeleted) {
            if (item is String) {
              final parsed = LanguageCatalog.fromBcp47(item);
              if (parsed != null) {
                nextDeleted.add(parsed);
              }
            }
          }
        }
        final updated = _settings.copyWith(
          targetLanguage: nextTarget,
          deletedLanguages: Set<TranslateLanguage>.unmodifiable(nextDeleted),
        );
        if (updated != _settings) {
          _settings = updated;
          notifyListeners();
        }
      }
    } catch (_) {
      // Corrupt or inaccessible settings file falls back to default.
    }
  }

  /// Updates the target language, clears any deleted marker on it,
  /// and persists when a file provider is set.
  Future<void> selectTargetLanguage(TranslateLanguage language) async {
    _loaded = true;
    final nextDeleted = <TranslateLanguage>{..._settings.deletedLanguages}
      ..remove(language);
    final updated = _settings.copyWith(
      targetLanguage: language,
      deletedLanguages: Set<TranslateLanguage>.unmodifiable(nextDeleted),
    );
    if (updated != _settings) {
      _settings = updated;
      notifyListeners();
    }
    await _persist();
  }

  /// Marks [language] as explicitly deleted by the user so capability gating
  /// hides translation buttons for that language until re-enabled.
  Future<void> markLanguageDeleted(TranslateLanguage language) async {
    _loaded = true;
    if (_settings.deletedLanguages.contains(language)) return;
    final nextDeleted = <TranslateLanguage>{..._settings.deletedLanguages, language};
    _settings = _settings.copyWith(
      deletedLanguages: Set<TranslateLanguage>.unmodifiable(nextDeleted),
    );
    notifyListeners();
    await _persist();
  }

  /// Removes [language] from the deleted set if present.
  Future<void> clearLanguageDeleted(TranslateLanguage language) async {
    _loaded = true;
    if (!_settings.deletedLanguages.contains(language)) return;
    final nextDeleted = <TranslateLanguage>{..._settings.deletedLanguages}
      ..remove(language);
    _settings = _settings.copyWith(
      deletedLanguages: Set<TranslateLanguage>.unmodifiable(nextDeleted),
    );
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    final provider = _storageFileProvider;
    if (provider == null) return;
    try {
      final file = await provider();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'targetLanguage': _settings.targetLanguage.bcpCode,
          'deletedLanguages':
              _settings.deletedLanguages.map((l) => l.bcpCode).toList(),
        }),
      );
    } catch (_) {
      // Persistence failure never breaks the in-memory session.
    }
  }
}
