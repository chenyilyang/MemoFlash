import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'language_catalog.dart';
import 'translation_backend.dart';

/// Metadata hints from the current deck, note type, and note.
class CardLanguageContext {
  const CardLanguageContext({
    this.deckName = '',
    this.noteTypeName = '',
    this.noteTags = const <String>[],
    this.fieldNames = const <String>[],
  });

  final String deckName;
  final String noteTypeName;
  final List<String> noteTags;
  final List<String> fieldNames;
}

/// How the source language was determined.
enum SourceLanguageOrigin {
  userOverride,
  metadata,
  languageId,
}

sealed class SourceLanguageResolution {
  const SourceLanguageResolution();
}

final class SourceLanguageResolved extends SourceLanguageResolution {
  const SourceLanguageResolved({
    required this.language,
    required this.origin,
    this.confidence = 1.0,
  });

  final TranslateLanguage language;
  final SourceLanguageOrigin origin;
  final double confidence;
}

final class SourceLanguageNeedsConfirmation extends SourceLanguageResolution {
  const SourceLanguageNeedsConfirmation({
    required this.candidates,
  });

  final List<TranslateLanguage> candidates;
}

/// Resolves a sentence's source language:
/// 1. Explicit user override
/// 2. Deck / note-type / tag metadata (with script contradiction check)
/// 3. ML Kit language identification (confidence >= [confidenceThreshold])
/// Otherwise returns top candidates for user confirmation without guessing.
class SourceLanguageResolver {
  SourceLanguageResolver({
    required this.languageIdBackend,
    this.confidenceThreshold = 0.5,
  });

  final LanguageIdBackend languageIdBackend;
  final double confidenceThreshold;

  static final RegExp _cjkOrKana = RegExp(
    r'[\u3040-\u30ff\u3400-\u9fff]',
  );
  static final RegExp _kana = RegExp(r'[\u3040-\u30ff]');
  static final RegExp _hangul = RegExp(r'[\uac00-\ud7af]');
  static final RegExp _latin = RegExp(r'[A-Za-z\u00C0-\u024F]');
  static final RegExp _cyrillic = RegExp(r'[\u0400-\u04FF]');
  static final RegExp _arabic = RegExp(r'[\u0600-\u06FF]');

  static const Set<TranslateLanguage> _latinLanguages = <TranslateLanguage>{
    TranslateLanguage.english,
    TranslateLanguage.french,
    TranslateLanguage.german,
    TranslateLanguage.spanish,
    TranslateLanguage.italian,
    TranslateLanguage.portuguese,
    TranslateLanguage.dutch,
    TranslateLanguage.polish,
    TranslateLanguage.turkish,
    TranslateLanguage.vietnamese,
    TranslateLanguage.indonesian,
    TranslateLanguage.malay,
    TranslateLanguage.swedish,
    TranslateLanguage.norwegian,
    TranslateLanguage.danish,
    TranslateLanguage.finnish,
    TranslateLanguage.czech,
    TranslateLanguage.romanian,
    TranslateLanguage.hungarian,
  };

  /// Infers a source language solely from card metadata if present and
  /// consistent with [text]'s script (or when [text] is empty).
  TranslateLanguage? inferMetadataLanguage({
    required CardLanguageContext context,
    String text = '',
  }) {
    final metadataLang = _inferFromMetadata(context);
    if (metadataLang == null) return null;
    if (text.trim().isNotEmpty && _contradictsScript(metadataLang, text)) {
      return null;
    }
    return metadataLang;
  }

  /// Resolves the source language for [text].
  Future<SourceLanguageResolution> resolve({
    required String text,
    CardLanguageContext context = const CardLanguageContext(),
    TranslateLanguage? sourceOverride,
  }) async {
    if (sourceOverride != null) {
      return SourceLanguageResolved(
        language: sourceOverride,
        origin: SourceLanguageOrigin.userOverride,
      );
    }

    final metadataLang = _inferFromMetadata(context);
    if (metadataLang != null && !_contradictsScript(metadataLang, text)) {
      return SourceLanguageResolved(
        language: metadataLang,
        origin: SourceLanguageOrigin.metadata,
      );
    }

    List<LanguageCandidate> rawCandidates;
    try {
      rawCandidates = await languageIdBackend.identifyPossibleLanguages(text);
    } catch (_) {
      rawCandidates = const <LanguageCandidate>[];
    }

    final bestByLang = <TranslateLanguage, double>{};
    for (final candidate in rawCandidates) {
      final lang = LanguageCatalog.fromBcp47(candidate.languageTag);
      if (lang == null) continue;
      final prev = bestByLang[lang];
      if (prev == null || candidate.confidence > prev) {
        bestByLang[lang] = candidate.confidence;
      }
    }

    final sorted = bestByLang.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    if (sorted.isNotEmpty && sorted.first.value >= confidenceThreshold) {
      return SourceLanguageResolved(
        language: sorted.first.key,
        origin: SourceLanguageOrigin.languageId,
        confidence: sorted.first.value,
      );
    }

    return SourceLanguageNeedsConfirmation(
      candidates: sorted.take(3).map((e) => e.key).toList(growable: false),
    );
  }

  TranslateLanguage? _inferFromMetadata(CardLanguageContext context) {
    // Explicit lang:xx / language:xx tags take precedence inside metadata.
    for (final tag in context.noteTags) {
      final lower = tag.trim().toLowerCase();
      if (lower.startsWith('lang:') || lower.startsWith('language:')) {
        final code = lower.split(':').last;
        final resolved = LanguageCatalog.fromBcp47(code);
        if (resolved != null) return resolved;
      }
    }

    final corpus = [
      context.deckName,
      context.noteTypeName,
      ...context.noteTags,
    ].join(' ').toLowerCase();
    if (corpus.trim().isEmpty) return null;

    for (final rule in _metadataRules) {
      if (rule.pattern.hasMatch(corpus)) {
        return rule.language;
      }
    }
    return null;
  }

  bool _contradictsScript(TranslateLanguage meta, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;

    final hasLatin = _latin.hasMatch(trimmed);
    final hasCjk = _cjkOrKana.hasMatch(trimmed);
    final hasHangul = _hangul.hasMatch(trimmed);
    final hasCyrillic = _cyrillic.hasMatch(trimmed);
    final hasArabic = _arabic.hasMatch(trimmed);

    if (_latinLanguages.contains(meta)) {
      return !hasLatin && (hasCjk || hasHangul || hasCyrillic || hasArabic);
    }
    if (meta == TranslateLanguage.japanese) {
      return !hasCjk && !_kana.hasMatch(trimmed) && hasLatin;
    }
    if (meta == TranslateLanguage.chinese) {
      return !hasCjk && (hasLatin || hasHangul || hasCyrillic || hasArabic);
    }
    if (meta == TranslateLanguage.korean) {
      return !hasHangul && (hasLatin || hasCyrillic || hasArabic);
    }
    if (meta == TranslateLanguage.russian) {
      return !hasCyrillic && (hasLatin || hasCjk || hasHangul);
    }
    if (meta == TranslateLanguage.arabic) {
      return !hasArabic && (hasLatin || hasCjk || hasHangul);
    }
    return false;
  }

  static final List<({RegExp pattern, TranslateLanguage language})>
      _metadataRules = <({RegExp pattern, TranslateLanguage language})>[
    (
      pattern: RegExp(r'\b(japanese|jlpt|kanji|hiragana|katakana)\b|日语|日本語'),
      language: TranslateLanguage.japanese,
    ),
    (
      pattern: RegExp(r'\b(french|français|francais)\b|法语|法文'),
      language: TranslateLanguage.french,
    ),
    (
      pattern: RegExp(r'\b(german|deutsch)\b|德语|德文'),
      language: TranslateLanguage.german,
    ),
    (
      pattern: RegExp(r'\b(spanish|español|espanol)\b|西班牙语|西语'),
      language: TranslateLanguage.spanish,
    ),
    (
      pattern: RegExp(r'\b(korean|topik|hangul)\b|韩语|韓語|한국어'),
      language: TranslateLanguage.korean,
    ),
    (
      pattern: RegExp(r'\b(italian|italiano)\b|意大利语'),
      language: TranslateLanguage.italian,
    ),
    (
      pattern: RegExp(r'\b(portuguese|português)\b|葡萄牙语'),
      language: TranslateLanguage.portuguese,
    ),
    (
      pattern: RegExp(r'\b(russian)\b|俄语'),
      language: TranslateLanguage.russian,
    ),
    (
      pattern: RegExp(r'\b(arabic)\b|阿拉伯语'),
      language: TranslateLanguage.arabic,
    ),
    (
      pattern: RegExp(
        r'\b(english|gre|toefl|ielts|sat|vocab|essential)\b|英语|英文|考研|红宝书|四级|六级',
      ),
      language: TranslateLanguage.english,
    ),
    (
      pattern: RegExp(r'\b(chinese|mandarin|hsk)\b|中文|汉语'),
      language: TranslateLanguage.chinese,
    ),
  ];
}
