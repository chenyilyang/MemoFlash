import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:memojourney/translation/source_language_resolver.dart';
import 'package:memojourney/translation/translation_backend.dart';

class _FakeLanguageIdBackend implements LanguageIdBackend {
  _FakeLanguageIdBackend({
    this.candidates = const <LanguageCandidate>[],
  });

  final List<LanguageCandidate> candidates;
  int callCount = 0;

  @override
  Future<bool> checkAvailability() async => true;

  @override
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text) async {
    callCount++;
    return candidates;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  group('SourceLanguageResolver', () {
    test('explicit sourceOverride wins over metadata and ML Kit LangID', () async {
      final langId = _FakeLanguageIdBackend(
        candidates: [const LanguageCandidate(languageTag: 'fr', confidence: 0.99)],
      );
      final resolver = SourceLanguageResolver(languageIdBackend: langId);

      final res = await resolver.resolve(
        text: 'Bonjour',
        context: const CardLanguageContext(deckName: 'JLPT N3'),
        sourceOverride: TranslateLanguage.german,
      );

      expect(res, isA<SourceLanguageResolved>());
      final resolved = res as SourceLanguageResolved;
      expect(resolved.language, TranslateLanguage.german);
      expect(resolved.origin, SourceLanguageOrigin.userOverride);
      expect(langId.callCount, 0);
    });

    test('infers language from explicit tags and deck/notetype metadata without calling LangID', () async {
      final langId = _FakeLanguageIdBackend();
      final resolver = SourceLanguageResolver(languageIdBackend: langId);

      final cases = <(CardLanguageContext, String, TranslateLanguage)>[
        (
          const CardLanguageContext(
            deckName: '5000 Most Common French Words',
          ),
          'Je parle français.',
          TranslateLanguage.french,
        ),
        (
          const CardLanguageContext(
            deckName: 'NEW-JLPT::eggrolls-JLPT10k-v3.5::3-N3',
          ),
          '麻婆茄子を食べる。',
          TranslateLanguage.japanese,
        ),
        (
          const CardLanguageContext(
            deckName: '极品GRE红宝书',
          ),
          'abandon',
          TranslateLanguage.english,
        ),
        (
          const CardLanguageContext(
            deckName: '德语高频词',
          ),
          'Guten Morgen',
          TranslateLanguage.german,
        ),
        (
          const CardLanguageContext(
            deckName: '西班牙语阅读',
          ),
          'Buenos días',
          TranslateLanguage.spanish,
        ),
        (
          const CardLanguageContext(
            deckName: '韩语 TOPIK',
          ),
          '안녕하세요',
          TranslateLanguage.korean,
        ),
        (
          const CardLanguageContext(
            deckName: 'Mixed Deck',
            noteTags: ['lang:it'],
          ),
          'Ciao mondo',
          TranslateLanguage.italian,
        ),
      ];

      for (final (ctx, text, expected) in cases) {
        final res = await resolver.resolve(text: text, context: ctx);
        expect(res, isA<SourceLanguageResolved>(), reason: 'failed for ${ctx.deckName}');
        expect((res as SourceLanguageResolved).language, expected);
        expect(res.origin, SourceLanguageOrigin.metadata);
      }
      expect(langId.callCount, 0);
    });

    test('script contradiction falls back to ML Kit LangID instead of forcing deck metadata', () async {
      final langId = _FakeLanguageIdBackend(
        candidates: [const LanguageCandidate(languageTag: 'zh', confidence: 0.95)],
      );
      final resolver = SourceLanguageResolver(languageIdBackend: langId);

      // English deck, but the sentence itself is a Chinese explanation.
      final res = await resolver.resolve(
        text: '放弃；放纵',
        context: const CardLanguageContext(deckName: '极品GRE红宝书'),
      );

      expect(langId.callCount, 1);
      expect(res, isA<SourceLanguageResolved>());
      final resolved = res as SourceLanguageResolved;
      expect(resolved.language, TranslateLanguage.chinese);
      expect(resolved.origin, SourceLanguageOrigin.languageId);
    });

    test('uses ML Kit LangID when metadata is missing and resolves if confidence >= 0.5', () async {
      final langId = _FakeLanguageIdBackend(
        candidates: const [
          LanguageCandidate(languageTag: 'fr-FR', confidence: 0.82),
          LanguageCandidate(languageTag: 'en', confidence: 0.12),
        ],
      );
      final resolver = SourceLanguageResolver(languageIdBackend: langId);

      final res = await resolver.resolve(text: 'Bonjour tout le monde.');

      expect(res, isA<SourceLanguageResolved>());
      final resolved = res as SourceLanguageResolved;
      expect(resolved.language, TranslateLanguage.french);
      expect(resolved.origin, SourceLanguageOrigin.languageId);
      expect(resolved.confidence, 0.82);
    });

    test('returns candidates for user confirmation when confidence < 0.5 or und', () async {
      final lowConf = _FakeLanguageIdBackend(
        candidates: const [
          LanguageCandidate(languageTag: 'und', confidence: 0.9),
          LanguageCandidate(languageTag: 'es', confidence: 0.34),
          LanguageCandidate(languageTag: 'pt', confidence: 0.29),
          LanguageCandidate(languageTag: 'it', confidence: 0.18),
          LanguageCandidate(languageTag: 'fr', confidence: 0.05),
        ],
      );
      final resolver = SourceLanguageResolver(languageIdBackend: lowConf);

      final res = await resolver.resolve(text: 'Hola');

      expect(res, isA<SourceLanguageNeedsConfirmation>());
      final confirm = res as SourceLanguageNeedsConfirmation;
      expect(
        confirm.candidates,
        [
          TranslateLanguage.spanish,
          TranslateLanguage.portuguese,
          TranslateLanguage.italian,
        ],
      );
    });

    test('returns empty candidates when LangID throws or returns nothing', () async {
      final emptyLangId = _FakeLanguageIdBackend(candidates: const []);
      final resolver = SourceLanguageResolver(languageIdBackend: emptyLangId);

      final res = await resolver.resolve(text: '???');
      expect(res, isA<SourceLanguageNeedsConfirmation>());
      expect((res as SourceLanguageNeedsConfirmation).candidates, isEmpty);
    });

    test('default confidenceThreshold is 0.5 boundary (0.5 resolves, 0.49 confirms)', () async {
      final resolverAtBoundary = SourceLanguageResolver(
        languageIdBackend: _FakeLanguageIdBackend(
          candidates: const [
            LanguageCandidate(languageTag: 'fr', confidence: 0.5),
          ],
        ),
      );
      expect(resolverAtBoundary.confidenceThreshold, 0.5);
      final atBoundary = await resolverAtBoundary.resolve(text: 'Bonjour');
      expect(atBoundary, isA<SourceLanguageResolved>());
      expect((atBoundary as SourceLanguageResolved).origin, SourceLanguageOrigin.languageId);

      final resolverBelow = SourceLanguageResolver(
        languageIdBackend: _FakeLanguageIdBackend(
          candidates: const [
            LanguageCandidate(languageTag: 'fr', confidence: 0.49),
          ],
        ),
      );
      final below = await resolverBelow.resolve(text: 'Bonjour');
      expect(below, isA<SourceLanguageNeedsConfirmation>());
      expect((below as SourceLanguageNeedsConfirmation).candidates, [TranslateLanguage.french]);
    });

    test('inferMetadataLanguage returns language when consistent and null on contradiction or absence', () {
      final resolver = SourceLanguageResolver(
        languageIdBackend: _FakeLanguageIdBackend(),
      );

      expect(
        resolver.inferMetadataLanguage(
          context: const CardLanguageContext(deckName: 'French Vocabulary'),
          text: 'Bonjour',
        ),
        TranslateLanguage.french,
      );
      expect(
        resolver.inferMetadataLanguage(
          context: const CardLanguageContext(deckName: '极品GRE红宝书'),
          text: '放弃；放纵',
        ),
        isNull,
      );
      expect(
        resolver.inferMetadataLanguage(
          context: const CardLanguageContext(deckName: 'Mixed'),
          text: 'Hello',
        ),
        isNull,
      );
    });
  });
}
