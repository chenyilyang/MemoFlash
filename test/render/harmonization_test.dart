import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/render/harmonization.dart';

// Layout-level harmonization (Task 14): the single injected style
// block now also carries visible layout rules — centered narrow
// column, padding, line-height, image presentation, type-input,
// round sound buttons, cloze emphasis, answer-comparison spacing.
// Still exactly one injected block; template structure, field
// order, scripts and interactions are untouched.
// R7 re-token + strong unification: card white, text ink, no
// gradient; the study card alone carries a rounded shadow wrap
// (2026-11-03 fix); `!important` only on the generic `button`
// rule and app-owned classes (`.memo-*`, `.cloze`) — never on
// template classes, span colors, or display/visibility.
String _harmonizationBlock(String html) {
  final start = html.indexOf('<style data-memojourney-harmonization>');
  expect(start, isNot(-1), reason: 'harmonization block must be present');
  final end = html.indexOf('</style>', start);
  return html.substring(start, end);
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

  test('cloze deletions are bold and use the chrome accent color', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('.cloze{'));
    expect(block, contains('font-weight:bold'));
    // AppTheme.accent (#1B6E66) as the data accent.
    expect(block, contains('#1b6e66'));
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
    expect(block, contains('html{background:#f3f7f4'));
    expect(block, contains('background:#ffffff'));
    expect(block, contains('border-radius:22px'));
    expect(block, contains('box-shadow:0 8px 24px rgba(0,0,0,0.16)'));
    expect(block.contains('box-shadow:0 8px 24px rgba(0,0,0,0.16)!important'), isFalse);
  });

  test('R7: block uses new tokens and strong unification', () {
    final block = _harmonizationBlock(
      Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>'),
    );
    expect(block, contains('#1b6e66'));
    expect(block, contains('!important'));
    expect(block.contains('linear-gradient'), isFalse);
    expect(block, contains('box-shadow:0 8px 24px rgba(0,0,0,0.16)'));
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
    expect(block, contains('background:#ffffff'));
    expect(block, contains('color:#1f201d'));
    expect(block, contains('border-radius:22px'));
    expect(block, contains('box-shadow:0 8px 24px rgba(0,0,0,0.16)'));
    expect(block, contains('button{background:#1b6e66!important;'));
    expect(block.contains('linear-gradient'), isFalse);
  });
}
