import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:memojourney/translation/language_catalog.dart';

void main() {
  group('LanguageCatalog', () {
    test('orderedLanguages uses TranslateLanguage.values as single source of truth', () {
      final ordered = LanguageCatalog.orderedLanguages();
      expect(ordered, hasLength(TranslateLanguage.values.length));
      expect(ordered.toSet(), TranslateLanguage.values.toSet());
      // Common languages appear first in defined order.
      expect(
        ordered.take(7).toList(),
        [
          TranslateLanguage.chinese,
          TranslateLanguage.english,
          TranslateLanguage.japanese,
          TranslateLanguage.korean,
          TranslateLanguage.french,
          TranslateLanguage.german,
          TranslateLanguage.spanish,
        ],
      );
    });

    test('fromBcp47 normalizes Chinese variants, region tags, and legacy aliases', () {
      expect(LanguageCatalog.fromBcp47('zh'), TranslateLanguage.chinese);
      expect(LanguageCatalog.fromBcp47('zh-Hans'), TranslateLanguage.chinese);
      expect(LanguageCatalog.fromBcp47('zh-Hant'), TranslateLanguage.chinese);
      expect(LanguageCatalog.fromBcp47('zh_CN'), TranslateLanguage.chinese);
      expect(LanguageCatalog.fromBcp47('zh-TW'), TranslateLanguage.chinese);
      expect(LanguageCatalog.fromBcp47('en-US'), TranslateLanguage.english);
      expect(LanguageCatalog.fromBcp47('en_GB'), TranslateLanguage.english);
      expect(LanguageCatalog.fromBcp47('ja-JP'), TranslateLanguage.japanese);
      expect(LanguageCatalog.fromBcp47('nb'), TranslateLanguage.norwegian);
      expect(LanguageCatalog.fromBcp47('nn-NO'), TranslateLanguage.norwegian);
      expect(LanguageCatalog.fromBcp47('iw'), TranslateLanguage.hebrew);
      expect(LanguageCatalog.fromBcp47('fil'), TranslateLanguage.tagalog);
      expect(LanguageCatalog.fromBcp47('in'), TranslateLanguage.indonesian);

      expect(LanguageCatalog.fromBcp47('und'), isNull);
      expect(LanguageCatalog.fromBcp47(''), isNull);
      expect(LanguageCatalog.fromBcp47(null), isNull);
      expect(LanguageCatalog.fromBcp47('xx-ZZ'), isNull);
    });

    test('resolveDefaultTargetLanguage matches device locale or falls back to English', () {
      expect(
        LanguageCatalog.resolveDefaultTargetLanguage('zh_CN'),
        TranslateLanguage.chinese,
      );
      expect(
        LanguageCatalog.resolveDefaultTargetLanguage('zh-Hant-TW'),
        TranslateLanguage.chinese,
      );
      expect(
        LanguageCatalog.resolveDefaultTargetLanguage('ja-JP'),
        TranslateLanguage.japanese,
      );
      expect(
        LanguageCatalog.resolveDefaultTargetLanguage('xx-ZZ'),
        TranslateLanguage.english,
      );
      expect(
        LanguageCatalog.resolveDefaultTargetLanguage(''),
        TranslateLanguage.english,
      );
      expect(
        LanguageCatalog.resolveDefaultTargetLanguage(null),
        TranslateLanguage.english,
      );
    });

    test('displayName covers every TranslateLanguage value and chinese has note', () {
      for (final lang in TranslateLanguage.values) {
        final label = LanguageCatalog.displayName(lang);
        expect(label.trim(), isNotEmpty, reason: 'missing displayName for $lang');
      }
      expect(LanguageCatalog.displayName(TranslateLanguage.chinese), contains('中文'));
      expect(
        LanguageCatalog.languageNote(TranslateLanguage.chinese),
        '端侧模型使用单一中文代码，不区分简繁体',
      );
      expect(LanguageCatalog.languageNote(TranslateLanguage.english), isNull);
    });
  });
}
