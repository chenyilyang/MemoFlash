/// Sanitizes card HTML/Anki text before language ID and translation,
/// and splits clean text into sentences when JS fallback is needed.
class SentenceSanitizer {
  SentenceSanitizer._();

  static const int maxSentenceLength = 1000;

  static final RegExp _soundTag = RegExp(r'\[sound:[^\]]*\]');
  static final RegExp _clozeTag =
      RegExp(r'\{\{c(\d+)::(.+?)(?:::([^}]*))?\}\}', dotAll: true);
  static final RegExp _controlBlock = RegExp(
    r'<(script|style|textarea|button)\b[^>]*>[\s\S]*?</\1>',
    caseSensitive: false,
  );
  static final RegExp _typeGivenBlock = RegExp(
    r'<span\b[^>]*class\s*=\s*["\x27][^"\x27]*\bmemo-type-given\b[^"\x27]*["\x27][^>]*>[\s\S]*?</span>',
    caseSensitive: false,
  );
  static final RegExp _inputTag = RegExp(
    r'<input\b[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _blockTags = RegExp(
    r'</?(?:p|div|li|tr|h[1-6]|blockquote|section|article|header|footer|br)\b[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _anyHtmlTag = RegExp(r'<[^>]*>');
  static final RegExp _clozePlaceholder = RegExp(r'\[\.\.\.\]|\[\u2026\]');
  static final RegExp _underscoreBlank = RegExp(r'_{2,}');
  static final RegExp _multiSpace = RegExp(r'\s+');
  static final RegExp _hasLetterOrCjk = RegExp(
    r'[\p{L}\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]',
    unicode: true,
  );

  static const Set<String> _abbreviations = <String>{
    'e.g.',
    'i.e.',
    'etc.',
    'vs.',
    'dr.',
    'mr.',
    'mrs.',
    'ms.',
    'prof.',
    'sr.',
    'jr.',
    'st.',
    'no.',
    'fig.',
    'vol.',
    'al.',
  };

  /// Strips `[sound:]`, HTML, interactive inputs/buttons, and unrevealed
  /// cloze answers so neither LangID nor translation leaks or gets polluted.
  static String sanitize(
    String raw, {
    bool revealed = true,
    int activeClozeOrd = 0,
  }) {
    if (raw.isEmpty) return '';
    var text = raw;

    // 1. Strip [sound:...] markers.
    text = text.replaceAll(_soundTag, ' ');

    // 2. Handle Anki cloze markers before HTML stripping.
    final activeNum = activeClozeOrd + 1;
    text = text.replaceAllMapped(_clozeTag, (match) {
      final num = int.tryParse(match.group(1) ?? '');
      final inner = match.group(2) ?? '';
      if (num == activeNum && !revealed) {
        // Unrevealed cloze answer must never be exposed to LangID/translation.
        return ' ';
      }
      return inner;
    });

    // 3. Remove interactive controls, scripts, styles, and typed input spans.
    text = text.replaceAll(_controlBlock, ' ');
    text = text.replaceAll(_typeGivenBlock, ' ');
    text = text.replaceAll(_inputTag, ' ');

    // 4. Separate block boundaries with spaces so adjacent blocks don't merge.
    text = text.replaceAll(_blockTags, ' ');
    text = text.replaceAll(_anyHtmlTag, '');

    // 5. Decode common HTML entities.
    text = _decodeEntities(text);

    // 6. Remove cloze placeholders ([...], ___) and normalize whitespace.
    text = text.replaceAll(_clozePlaceholder, ' ');
    text = text.replaceAll(_underscoreBlank, ' ');
    text = text.replaceAll(_multiSpace, ' ').trim();

    if (text.length > maxSentenceLength) {
      text = text.substring(0, maxSentenceLength).trimRight();
    }
    return text;
  }

  /// Returns true when [cleaned] contains actual linguistic text worth translating.
  static bool isTranslatable(String cleaned) {
    final trimmed = cleaned.trim();
    if (trimmed.isEmpty) return false;
    return _hasLetterOrCjk.hasMatch(trimmed);
  }

  /// Splits [text] into sentence strings, handling CJK and Latin punctuation
  /// while guarding common abbreviations and decimal numbers.
  static List<String> splitSentences(String text) {
    final cleaned = text.replaceAll(_multiSpace, ' ').trim();
    if (cleaned.isEmpty) return const <String>[];

    final sentences = <String>[];
    final buffer = StringBuffer();

    for (var i = 0; i < cleaned.length; i++) {
      final ch = cleaned[i];
      buffer.write(ch);

      if (ch == '。' || ch == '！' || ch == '？' || ch == '；') {
        final s = buffer.toString().trim();
        if (s.isNotEmpty) sentences.add(s);
        buffer.clear();
        continue;
      }

      if (ch == '.' || ch == '!' || ch == '?') {
        final next = i + 1 < cleaned.length ? cleaned[i + 1] : '';
        final prev = i > 0 ? cleaned[i - 1] : '';

        // Decimal number guard (e.g. 3.14).
        if (ch == '.' && _isDigit(prev) && _isDigit(next)) {
          continue;
        }

        // Consecutive punctuation (e.g. "?!", "...").
        if (next == '.' || next == '!' || next == '?') {
          continue;
        }

        // Abbreviation guard (e.g. "e.g.", "Dr.").
        if (ch == '.' && _endsWithAbbreviation(buffer.toString())) {
          continue;
        }

        if (next.isEmpty || next == ' ') {
          final s = buffer.toString().trim();
          if (s.isNotEmpty) sentences.add(s);
          buffer.clear();
        }
      }
    }

    final tail = buffer.toString().trim();
    if (tail.isNotEmpty) {
      sentences.add(tail);
    }
    return sentences;
  }

  static bool _isDigit(String ch) =>
      ch.isNotEmpty && ch.codeUnitAt(0) >= 48 && ch.codeUnitAt(0) <= 57;

  static bool _endsWithAbbreviation(String current) {
    final lower = current.toLowerCase();
    for (final abbr in _abbreviations) {
      if (lower.endsWith(abbr)) {
        final beforeIdx = lower.length - abbr.length - 1;
        if (beforeIdx < 0 || lower[beforeIdx] == ' ') {
          return true;
        }
      }
    }
    return false;
  }

  static String _decodeEntities(String input) {
    return input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
  }
}
