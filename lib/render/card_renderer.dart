import 'package:memojourney/data/models.dart';
import 'package:memojourney/media/media_store.dart';

/// Renders one card side to a full HTML document for the WebView.
///
/// Template-led rendering (design decision): the template's HTML,
/// CSS, and JS pass through as authored. The renderer only performs
/// the substitutions Anki itself performs, and adds nothing the
/// template did not ask for:
/// - `{{Field}}` → the note's field value (raw HTML, as Anki does).
/// - `{{FrontSide}}` → the rendered question side, answer side only.
/// - `{{text:Field}}` → the field value with HTML tags stripped.
/// - `{{cloze:Field}}` → cloze-deletion transform (see below).
/// - `{{type:Field}}` → an input element on the question side; on
///   the answer side, and ONLY because the template itself contains
///   the type field there, the typed answer beside the correct
///   answer. A template without a type field on the answer side
///   gets no comparison block from this renderer (no app-added
///   comparison card, per the design decision).
/// - `[sound:file]` → a button element wired to the [Bridge]
///   `playAudio` channel. This renders the template's own sound
///   reference; a template with no `[sound:]` gets no playback
///   control injected.
/// - Cloze markers `{{cN::text}}` / `{{cN::text::hint}}` inside a
///   field value: the active cloze (N == card.ord + 1) is hidden
///   (`[...]` or the hint) on the question side and revealed on the
///   answer side; inactive clozes show their full text on both
///   sides. A field value without cloze markers is unaffected.
///
/// Media: when [mediaBaseUri] (Task 4's loopback server) is given,
/// sound elements carry server URLs; otherwise [mediaStore] is
/// consulted (untracked resolve — Task 8 does tracked resolution
/// for its audio buttons) and a missing file renders a
/// `data-missing` button instead of a playable one. Relative
/// `<img>`/media references in template HTML are left as-is: they
/// resolve against the loopback server base URL the widget layer
/// loads the page with.
///
/// Script-error isolation: template scripts pass through untouched
/// (Dart never executes them), and [load] never throws — any
/// build failure falls back to a minimal error page carrying the
/// first field's text, with the failure recorded in [loadError].
/// The session therefore survives any single broken card.
///
/// Harmonization is NOT applied here: Task 7 composes
/// `Harmonization.applyTokens(page.load())`, keeping visual-token
/// overrides a separate, testable step.
class CardRenderer {
  CardRenderer(
    this.card, {
    required this.note,
    required this.noteType,
    this.mediaStore,
    this.mediaBaseUri,
    this.typedAnswer,
  });

  final Card card;
  final Note note;
  final NoteType noteType;

  /// Media store for `[sound:]` resolution (Task 4, directory mode
  /// in production). Null means sound elements carry no URL.
  final MediaStore? mediaStore;

  /// Loopback server base URI (Task 4). When given, sound URLs
  /// use it; it is also the base URL the widget layer should load
  /// the page with so relative media references resolve.
  final Uri? mediaBaseUri;

  /// Answer typed into a `{{type:}}` input, wired by Task 7 from
  /// the bridge's last submitted answer. Null means no answer yet.
  final String? typedAnswer;

  /// Last build failure, if [load] fell back to the error page.
  String? loadError;

  bool get hasError => loadError != null;

  /// Builds the full HTML document for one side. Never throws.
  String load({bool showAnswer = false}) {
    try {
      final body = _renderSide(
        showAnswer ? noteType.afmt : noteType.qfmt,
        showAnswer: showAnswer,
      );
      loadError = null;
      return '<!DOCTYPE html><html><head><meta charset="utf-8">'
          '<meta name="viewport" content="width=device-width, initial-scale=1.0, '
          'maximum-scale=1.0, user-scalable=no">'
          '<style>${noteType.css}</style>$_bridgeShim'
          '</head><body class="card">$body</body></html>';
    } catch (e) {
      loadError = '$e';
      return _fallbackPage();
    }
  }

  String _renderSide(String template, {required bool showAnswer}) {
    var out = template;
    // FrontSide first: the question rendering it expands to must
    // not itself re-enter answer-side handling.
    if (showAnswer) {
      final question = _renderSide(noteType.qfmt, showAnswer: false);
      out = out.replaceAll('{{FrontSide}}', question);
    } else {
      out = out.replaceAll('{{FrontSide}}', '');
    }
    // Type fields before plain fields (they contain a colon, so the
    // plain-field pattern below would not match them anyway).
    out = out.replaceAllMapped(_typePattern, (match) {
      final field = match.group(1)!;
      if (!showAnswer) {
        return '<input type="text" class="memo-type" '
            'data-field="${_escapeAttr(field)}" '
            'autocomplete="off" autocapitalize="off" />';
      }
      final correct = _fieldValue(field);
      final typed = typedAnswer;
      if (typed == null) {
        return '<span class="memo-type-correct">$correct</span>';
      }
      return '<span class="memo-type-answer">'
          '<span class="memo-type-given">${_escapeHtml(typed)}</span>'
          '<span class="memo-type-correct">$correct</span>'
          '</span>';
    });
    out = out.replaceAllMapped(_clozeFilterPattern, (match) {
      return _applyCloze(_fieldValue(match.group(1)!), showAnswer);
    });
    out = out.replaceAllMapped(_textFilterPattern, (match) {
      return _stripTags(_fieldValue(match.group(1)!));
    });
    out = out.replaceAllMapped(_fieldPattern, (match) {
      return _applyCloze(_fieldValue(match.group(1)!), showAnswer);
    });
    // Sound tags live in field values (or the template itself), so
    // this pass runs after substitution.
    out = out.replaceAllMapped(_soundPattern, (match) {
      return _soundElement(match.group(1)!);
    });
    return out;
  }

  String _fieldValue(String name) {
    // Template authors write `{{ Word }}` with spaces; the field
    // list holds bare names, so trim before lookup (covers type /
    // cloze / text patterns too — they all funnel through here).
    final index = noteType.fieldNames.indexOf(name.trim());
    if (index < 0 || index >= note.fields.length) return '';
    return note.fields[index];
  }

  String _applyCloze(String value, bool showAnswer) {
    final active = card.ord + 1;
    return value.replaceAllMapped(_clozePattern, (match) {
      final number = int.parse(match.group(1)!);
      final text = match.group(2)!;
      final hint = match.group(3);
      if (number != active) return text;
      if (!showAnswer) return hint ?? '[...]';
      return '<span class="cloze">$text</span>';
    });
  }

  String _soundElement(String filename) {
    final name = _basename(filename);
    final escaped = _escapeAttr(name);
    final base = mediaBaseUri;
    if (base != null) {
      final segments = base.pathSegments.toList()
        ..add(Uri.encodeComponent(name));
      final src = base.replace(pathSegments: segments).toString();
      return '<button type="button" class="memo-sound" '
          'data-sound="$escaped" data-src="${_escapeAttr(src)}">▶</button>';
    }
    final store = mediaStore;
    if (store == null) {
      return '<button type="button" class="memo-sound" '
          'data-sound="$escaped">▶</button>';
    }
    // File-set (test) mode has no real paths: its URIs are
    // placeholders that must not be loaded (Task 4 contract), so
    // resolve only for miss accounting and never emit data-src.
    if (store.directory == null) {
      if (store.resolve(name) == null) {
        return '<button type="button" class="memo-sound" '
            'data-sound="$escaped" data-missing="true">▶</button>';
      }
      return '<button type="button" class="memo-sound" '
          'data-sound="$escaped">▶</button>';
    }
    final uri = store.resolve(name);
    if (uri == null) {
      return '<button type="button" class="memo-sound" '
          'data-sound="$escaped" data-missing="true">▶</button>';
    }
    return '<button type="button" class="memo-sound" '
        'data-sound="$escaped" data-src="${_escapeAttr(uri.toString())}">▶</button>';
  }

  String _fallbackPage() {
    final text =
        note.fields.isEmpty ? '' : _escapeHtml(note.fields.first);
    return '<!DOCTYPE html><html><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width, initial-scale=1.0, '
        'maximum-scale=1.0, user-scalable=no"></head>'
        '<body class="card">'
        '<p class="memo-error">This card could not be rendered.</p>'
        '<p>$text</p></body></html>';
  }

  static String _basename(String filename) {
    final slash = filename.lastIndexOf('/');
    final backslash = filename.lastIndexOf(r'\');
    final cut = slash > backslash ? slash : backslash;
    return cut < 0 ? filename : filename.substring(cut + 1);
  }

  static String _stripTags(String value) =>
      value.replaceAll(RegExp(r'<[^>]*>'), '');

  static String _escapeHtml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  static String _escapeAttr(String value) =>
      _escapeHtml(value).replaceAll('"', '&quot;');

  static final _typePattern = RegExp(r'\{\{type:([^}]+)\}\}');
  static final _clozeFilterPattern = RegExp(r'\{\{cloze:([^}]+)\}\}');
  static final _textFilterPattern = RegExp(r'\{\{text:([^}]+)\}\}');
  static final _fieldPattern = RegExp(r'\{\{([^:{}]+)\}\}');
  static final _clozePattern =
      RegExp(r'\{\{c(\d+)::(.+?)(?:::([^}]*))?\}\}');
  static final _soundPattern = RegExp(r'\[sound:([^\]]+)\]');

  /// Minimal page-side shim: wires the template's own `[sound:]`
  /// buttons and `{{type:}}` inputs to the [Bridge] channel. It
  /// adds no visible controls and never throws (a missing channel
  /// is swallowed), so an unbridged load stays silent.
  static const String _bridgeShim = r'''<script>
(function(){function post(msg){try{if(window.MemoBridgeChannel){window.MemoBridgeChannel.postMessage(JSON.stringify(msg));}}catch(e){}}window.MemoBridge={post:post};document.addEventListener('click',function(e){var t=e.target.closest?e.target.closest('[data-sound]'):null;if(t){e.preventDefault();post({type:'playAudio',src:t.getAttribute('data-sound')});}});document.addEventListener('keydown',function(e){if(e.key==='Enter'&&e.target.classList&&e.target.classList.contains('memo-type')){post({type:'submitAnswer',value:e.target.value});}});document.addEventListener('focusin',function(e){if(e.target&&e.target.classList&&e.target.classList.contains('memo-type')){var el=e.target;setTimeout(function(){try{el.scrollIntoView({block:'center',behavior:'smooth'});}catch(_){try{el.scrollIntoView();}catch(__){}}},150);}});window.addEventListener('resize',function(){var ae=document.activeElement;if(ae&&ae.classList&&ae.classList.contains('memo-type')){try{ae.scrollIntoView({block:'nearest'});}catch(_){}}});})();
</script>''';
}
