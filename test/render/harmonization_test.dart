import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/render/harmonization.dart';

// Layout-level harmonization (Task 14): the single injected style
// block now also carries visible layout rules — centered narrow
// column, padding, line-height, image presentation, type-input,
// round sound buttons, cloze emphasis, answer-comparison spacing.
// Still exactly one injected block; template structure, field
// order, scripts and interactions are untouched.
// Draft E re-token + strong unification: surface page (#e7ebf0),
// card surface (#eaeff4), ink-900 text (#181a20), 26px card
// radius, raisedLg neumorphic shadow (no !important), dark
// capsule button, round neumorphic sound button, ink-series type
// border, ink-900 cloze/correct, no gradient; `!important` only
// on the generic `button` rule and app-owned classes (`.memo-*`,
// `.cloze`) — never on template classes, span colors, or
// display/visibility.
String _harmonizationBlock(String html) {
  final start = html.indexOf('<style data-memojourney-harmonization>');
  expect(start, isNot(-1), reason: 'harmonization block must be present');
  final end = html.indexOf('</style>', start);
  return html.substring(start, end);
}

const _raisedLg =
    '10px 12px 24px rgba(166,174,189,0.58), -9px -9px 22px rgba(255,255,255,0.92)';
const _raisedSm =
    '4px 4px 9px rgba(166,174,189,0.48), -4px -4px 9px rgba(255,255,255,0.9)';

String _rule(String block, String selector) {
  final start = block.indexOf(selector);
  expect(start, isNot(-1), reason: 'rule $selector must be present');
  final end = block.indexOf('}', start);
  return block.substring(start, end + 1);
}

void main() {
  test('layout: body.card is a centered narrow column with padding and line-height', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('body.card'));
    expect(block, contains('max-width:640px'));
    expect(block, contains('margin:16px auto'));
    expect(block, contains('width:calc(100% - 32px)'));
    expect(block, contains('box-sizing:border-box'));
    expect(block, contains('padding:'));
    expect(block, contains('line-height:1.7'));
    expect(block, contains('font-size:17px'));
  });

  test('images do not overflow and are centered with rounded corners', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('img{'));
    expect(block, contains('max-width:100%'));
    expect(block, contains('height:auto'));
    expect(block, contains('border-radius:12px'));
    expect(block, contains('display:block'));
    expect(block, contains('margin:12px auto'));
  });

  test('type input is a padded rounded readable field, not the browser default box', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('.memo-type{'));
    expect(block, contains('padding:10px 14px'));
    expect(block, contains('border-radius:12px'));
    expect(block, contains('font-size:17px'));
  });

  test('sound buttons are round icon buttons, not stretched gradient pills', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('.memo-sound{'));
    expect(block, contains('width:36px'));
    expect(block, contains('height:36px'));
    expect(block, contains('border-radius:50%'));
    expect(block, contains('padding:0'));
  });

  test('cloze deletions are bold and use ink-900', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('.cloze{'));
    final cloze = _rule(block, '.cloze{');
    expect(cloze, contains('font-weight:bold'));
    // AppTheme.ink900 (#181A20) monochrome emphasis.
    expect(cloze, contains('#181a20'));
    expect(block.contains('#1b6e66'), isFalse);
  });

  test('answer comparison puts given and correct answers on separate lines', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('.memo-type-given{display:block'));
    expect(block, contains('.memo-type-correct{display:block'));
  });

  test('study card is a rounded shadow wrap on a tonal page', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('html{background:#e7ebf0'));
    expect(block, contains('body{background:#e7ebf0'));
    expect(block, contains('.card{background:#eaeff4'));
    expect(block, contains('border-radius:26px'));
    expect(block, contains('box-shadow:$_raisedLg'));
    expect(block.contains('box-shadow:0 8px 24px rgba(0,0,0,0.16)'), isFalse);
    expect(block.contains('box-shadow:$_raisedLg!important'), isFalse);
  });

  test('R7: block uses new tokens and strong unification', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('#1b1e24'));
    expect(block, contains('#f7f9fc'));
    expect(block, contains('!important'));
    expect(block.contains('linear-gradient'), isFalse);
    expect(block.contains('#1b6e66'), isFalse);
    expect(block, contains('box-shadow:$_raisedLg'));
  });

  test('R7: french conjugation colors survive', () {
    const templateCss = '.conj{color:#c00000;}';
    const template =
        '<html><head><style>$templateCss</style></head>'
        '<body class="card"><span class="conj">je parle</span></body></html>';
    final out = Harmonization.applyTokens(template);
    // Template's own style block is byte-identical in the output ...
    expect(out, contains(templateCss));
    // ... and the harmonization block has no rule that could override it.
    final block = _harmonizationBlock(out);
    expect(block.contains('.conj'), isFalse);
    expect(RegExp(r'span\s*\{[^}]*color').hasMatch(block), isFalse);
  });

  test('R7: structure untouched apart from the one block', () {
    const inputHtml =
        '<html><head><style>.x{color:red;}</style></head>'
        '<body class="card"><p>hello</p></body></html>';
    final out = Harmonization.applyTokens(inputHtml);
    final block = _harmonizationBlock(out);
    // The file's helper excludes the closing tag, so re-append it
    // to recover the full injected element.
    expect(out.replaceAll('$block</style>', ''), inputHtml);
  });

  test('guard: exactly one harmonization block and template inner rules survive verbatim', () {
    // A French-style template: inner elements carry their own
    // color/layout rules and a classed custom button. Harmonization
    // must not swallow them — template style text survives
    // verbatim. The generic `button` rule now wins over classed
    // template buttons for its own properties via `!important`
    // (R7 approved strong unification — visual only, the button
    // still works as designed), while meaning-bearing span colors
    // are never targeted.
    const template =
        '<html><head><style>.conj{color:#3366cc;}'
        '.wikt-btn{background:#f2f2f2;color:#111;border:1px solid #999;}'
        '</style></head><body class="card">'
        '<span class="conj">je parle</span>'
        '<button class="wikt-btn">wikt</button></body></html>';
    final out = Harmonization.applyTokens(template);
    expect(
      'data-memojourney-harmonization'.allMatches(out).length,
      1,
      reason: 'still exactly one injected block',
    );
    expect(out, contains('.conj{color:#3366cc;}'));
    expect(
      out,
      contains('.wikt-btn{background:#f2f2f2;color:#111;border:1px solid #999;}'),
    );
    expect(out, contains('<span class="conj">je parle</span>'));
    expect(out, contains('<button class="wikt-btn">wikt</button>'));
    // The injected block comes after the template's own <style>, so
    // it wins by cascade order at the body.card/.card layer.
    expect(
      out.indexOf('data-memojourney-harmonization'),
      greaterThan(out.indexOf('.conj{color:#3366cc;}')),
    );
  });

  test('guard: chrome rules use the new tokens (R7 re-token)', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('background:#e7ebf0'));
    expect(block, contains('background:#eaeff4'));
    expect(block, contains('color:#181a20'));
    expect(block, contains('border-radius:26px'));
    expect(block, contains('button{background:#1b1e24!important;'));
    expect(block, contains('box-shadow:$_raisedLg'));
    expect(block.contains('linear-gradient'), isFalse);
  });

  test('E7: sound button is a round neumorphic button', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    final sound = _rule(block, '.memo-sound{');
    expect(sound, contains('background:#eaeff4!important'));
    expect(sound, contains('color:#22252c!important'));
    expect(sound, contains('box-shadow:$_raisedSm!important'));
    expect(sound, contains('border:1px solid rgba(255,255,255,0.72)!important'));
    expect(sound, contains('border-radius:50%'));
    expect(sound, contains('display:inline-flex'));
    expect(sound.contains('display:inline-flex!important'), isFalse);
  });

  test('E7: type input border is ink-series, cloze and correct answers are ink-900', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(_rule(block, '.memo-type{'), contains('border:1.5px solid #aeb4c0!important'));
    expect(_rule(block, '.cloze{'), contains('color:#181a20!important'));
    expect(_rule(block, '.memo-type-correct{'), contains('color:#181a20!important'));
    expect(block.contains('#1b6e66'), isFalse);
    expect(block.contains('#c8ddd2'), isFalse);
  });

  test('translation tokens use Draft E palette without gradients or !important display', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    final btn = _rule(block, '.memo-translate-btn{');
    expect(btn, contains('background:#eaeff4!important'));
    expect(btn, contains('color:#353942!important'));
    expect(btn, contains('border-radius:999px!important'));
    expect(btn.contains('display:'), isFalse);

    final activeBtn = _rule(block, '.memo-translate-btn[data-state="active"]{');
    expect(activeBtn, contains('background:#1b1e24!important'));
    expect(activeBtn, contains('color:#f7f9fc!important'));

    final box = _rule(block, '.memo-translation{');
    expect(box, contains('background:#e7ebf0!important'));
    expect(box, contains('color:#181a20!important'));
    expect(box, contains('border-radius:14px!important'));
    expect(box.contains('display:'), isFalse);
  });

  test('translationInjectionScript is idempotent, sibling-only, excludes controls, and uses textContent', () {
    final script = Harmonization.translationInjectionScript(
      token: 'tok-abc',
      localeHint: 'en',
    );
    expect(script, contains('window.__mjTranslate'));
    expect(script, contains('tok-abc'));
    expect(script, contains('Intl.Segmenter'));
    expect(script, contains('MutationObserver'));
    expect(script, contains('data-mj-translate-owned'));
    expect(script, contains('memo-translate-btn'));
    expect(script, contains('memo-translation'));
    expect(script, contains('memo-sound'));
    expect(script, contains('memo-type'));
    expect(script, contains('textContent'));
    expect(script, contains("st==='cancelled'"));
    expect(script.contains('innerHTML'), isFalse);
    expect(script.contains('eval('), isFalse);
  });

  test('cleanupTranslationScript invokes __mjTranslate.cleanup safely', () {
    expect(
      Harmonization.cleanupTranslationScript(),
      'window.__mjTranslate&&window.__mjTranslate.cleanup();',
    );
  });

  test('applyTranslationPayloadScript safely serializes payload for __mjTranslate.apply', () {
    final js = Harmonization.applyTranslationPayloadScript({
      'token': 'tok-1',
      'status': 'translated',
      'sid': 's0',
      'translatedText': '你好 <script>alert(1)</script>',
    });
    expect(js, startsWith('window.__mjTranslate&&window.__mjTranslate.apply('));
    expect(js, contains('"sid":"s0"'));
    expect(js, isNot(contains('innerHTML')));
  });
}
