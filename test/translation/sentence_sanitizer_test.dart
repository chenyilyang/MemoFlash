import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/translation/sentence_sanitizer.dart';

void main() {
  group('SentenceSanitizer', () {
    test('strips [sound:] tags and HTML tags while preserving inner text', () {
      const raw =
          '<div class="ex"><b>Hello</b> [sound:word.mp3] world &amp; '
          '<span class="conj">friends</span>![sound:ex.wav]</div>';
      expect(
        SentenceSanitizer.sanitize(raw),
        'Hello world & friends!',
      );
    });

    test('removes interactive controls, scripts, styles, and type inputs', () {
      const raw = '<p>Type here:</p>'
          '<input type="text" class="memo-type" value="secret-typed" />'
          '<textarea>user draft</textarea>'
          '<button class="memo-sound" data-sound="a.mp3">▶</button>'
          '<span class="memo-type-given">wrong-typed</span>'
          '<script>var x = "bad";</script>'
          '<style>.x{color:red}</style>'
          '<p>Translate this sentence.</p>';
      final cleaned = SentenceSanitizer.sanitize(raw);
      expect(cleaned, 'Type here: Translate this sentence.');
      expect(cleaned, isNot(contains('secret-typed')));
      expect(cleaned, isNot(contains('user draft')));
      expect(cleaned, isNot(contains('wrong-typed')));
      expect(cleaned, isNot(contains('bad')));
      expect(cleaned, isNot(contains('color:red')));
    });

    test('never leaks unrevealed cloze answers', () {
      const raw = 'Paris is the {{c1::capital}} of {{c2::France}}.';
      final questionSide = SentenceSanitizer.sanitize(
        raw,
        revealed: false,
        activeClozeOrd: 0,
      );
      expect(questionSide, isNot(contains('capital')));
      expect(questionSide, contains('France'));
      expect(questionSide, 'Paris is the of France.');

      const withHint = 'Paris is the {{c1::capital::city}} of France.';
      final questionHint = SentenceSanitizer.sanitize(
        withHint,
        revealed: false,
        activeClozeOrd: 0,
      );
      expect(questionHint, isNot(contains('capital')));
      expect(questionHint, 'Paris is the of France.');
    });

    test('expands active cloze when revealed and inactive clozes always', () {
      const raw = 'Paris is the {{c1::capital}} of {{c2::France}}.';
      final answerSide = SentenceSanitizer.sanitize(
        raw,
        revealed: true,
        activeClozeOrd: 0,
      );
      expect(answerSide, 'Paris is the capital of France.');
    });

    test('strips cloze placeholders and flags non-translatable noise', () {
      expect(SentenceSanitizer.sanitize('[...]'), '');
      expect(SentenceSanitizer.sanitize('___'), '');
      expect(SentenceSanitizer.isTranslatable('[...]'), isFalse);
      expect(SentenceSanitizer.isTranslatable('12345'), isFalse);
      expect(SentenceSanitizer.isTranslatable('...?!'), isFalse);
      expect(SentenceSanitizer.isTranslatable('Hello world.'), isTrue);
      expect(SentenceSanitizer.isTranslatable('你好世界'), isTrue);
    });

    test('caps sentence length at maxSentenceLength', () {
      final longText = 'a' * (SentenceSanitizer.maxSentenceLength + 200);
      final cleaned = SentenceSanitizer.sanitize(longText);
      expect(cleaned.length, SentenceSanitizer.maxSentenceLength);
    });

    test('splitSentences splits English, Chinese, Japanese and guards abbreviations', () {
      expect(
        SentenceSanitizer.splitSentences('Hello world. How are you? Fine!'),
        ['Hello world.', 'How are you?', 'Fine!'],
      );
      expect(
        SentenceSanitizer.splitSentences('你好世界。今天天气真好！对吗？'),
        ['你好世界。', '今天天气真好！', '对吗？'],
      );
      expect(
        SentenceSanitizer.splitSentences('おはようございます。元気ですか？'),
        ['おはようございます。', '元気ですか？'],
      );
      expect(
        SentenceSanitizer.splitSentences('Use e.g. apples and pi is 3.14 today.'),
        ['Use e.g. apples and pi is 3.14 today.'],
      );
      expect(
        SentenceSanitizer.splitSentences('Dr. Smith went home. He slept.'),
        ['Dr. Smith went home.', 'He slept.'],
      );
    });
  });
}
