import 'package:flutter/material.dart';
import 'package:memojourney/theme/app_theme.dart';

/// Visual-token harmonization for WebView card pages (adopted
/// 2026-10-29: structure/interaction stay template-led, visual
/// tokens are harmonized to the chrome style when they clash;
/// amended 2026-11-02 by Task 14: the user chose layout-level
/// beautification, so the block ALSO carries visible layout rules
/// — centered narrow column, padding, line-height, image
/// presentation, type-input, round sound buttons, cloze emphasis,
/// answer-comparison spacing. The amendment is CSS ONLY: no
/// element, attribute, text, or script in the input HTML is
/// modified, moved, removed, reordered, or hidden, and no JS is
/// injected, so template interactions keep working as designed.
///
/// [applyTokens] injects exactly one `<style>` block and touches
/// nothing else. The block sets only chrome visual/layout rules —
/// page/card background, text color, font, card radius, button
/// style, column layout, image/input/sound/cloze/answer
/// presentation — so it wins over conflicting template rules by
/// cascade order (it is injected after the template's own `<style>`
/// when a `<head>` exists), while every template interaction keeps
/// working as designed. Generic-control rules (`button`) and
/// app-owned class rules (`.memo-*`, `.cloze`) carry `!important`
/// (Task R7, approved strong unification), so they win over
/// template rules for those controls' visual properties — template
/// buttons render chrome-styled but keep working as designed.
/// Meaning-bearing template styles are never targeted: no rule
/// targets a template-specific class, and no rule sets a color on
/// `span` or any template span class, so e.g. a French template's
/// conjugation colors survive byte-identical.
///
/// Tokens (Task R7 re-token, amended 2026-11-03): the study card
/// alone is a rounded shadow wrap — page background
/// [AppTheme.tonalPanel], card background [AppTheme.ground],
/// card radius [AppTheme.cardRadius], shadow
/// `0 8px 24px rgba(0,0,0,0.16)` (never `!important`); text
/// [AppTheme.ink], accent [AppTheme.accent]; no gradient anywhere.
/// Native Flutter chrome stays flat except the top bars
/// (AppBar elevation exception) and this WebView card. The font has no chrome token, so
/// the documented default is used (system + CJK font stack); the
/// button rule is a flat accent pill; the sound button reuses the
/// same flat accent in a round icon shape.
class Harmonization {
  Harmonization._();

  /// Returns [html] with the chrome visual-token style block
  /// injected. The input HTML is otherwise byte-identical apart
  /// from the insertion.
  static String applyTokens(String html) {
    final style = '<style data-memojourney-harmonization>'
        'html{background:${_hex(AppTheme.tonalPanel)};}'
        'body{background:${_hex(AppTheme.ground)};}'
        '.card{background:${_hex(AppTheme.ground)};'
        'color:${_hex(AppTheme.ink)};'
        "font-family:-apple-system,'PingFang SC','Noto Sans SC',"
        "'Helvetica Neue',sans-serif;"
        'border-radius:${_radius()};}'
        'button{background:${_hex(AppTheme.accent)}!important;'
        'color:#ffffff!important;border:none!important;'
        'border-radius:999px!important;'
        'padding:6px 16px!important;}'
        // Layout-level rules (Task 14, CSS only): centered narrow
        // column with breathing room, so plain templates stop
        // stacking fields edge-to-edge with no hierarchy.
        // Study-card wrap (2026-11-03 fix, user screenshot;
        // 2026-11-03 follow-up: explicit 16px inset on phones):
        // the whole body.card floats as one rounded card on the
        // tonal page. width:calc(100% - 32px) + margin:auto gives
        // a real 16px side inset even below the 640px cap (plain
        // margin:auto collapses to 0 there); box-sizing keeps
        // the 16px side padding inside that width instead of
        // re-filling the viewport. Shadow is plain (no
        // !important), matching the carve-out: never
        // display/visibility, never span.
        'body.card{max-width:640px;width:calc(100% - 32px);'
        'margin:16px auto;box-sizing:border-box;'
        'padding:20px 16px;line-height:1.7;font-size:17px;'
        'box-shadow:0 8px 24px rgba(0,0,0,0.16);}'
        'img{max-width:100%;height:auto;border-radius:12px;'
        'display:block;margin:12px auto;}'
        '.memo-type{width:100%!important;box-sizing:border-box!important;'
        'padding:10px 14px!important;border:1.5px solid #c8ddd2!important;'
        'border-radius:12px!important;font-size:17px!important;'
        'margin:8px 0!important;}'
        // Round icon button: the flat accent background flows
        // through from the generic button rule, so the sound button
        // stays chrome-styled; its own shape rules carry !important
        // (app-owned class) except display, which is never
        // strengthened (carve-out: never touch display/visibility).
        '.memo-sound{width:36px!important;height:36px!important;'
        'border-radius:50%!important;'
        'padding:0!important;display:inline-flex;'
        'align-items:center!important;'
        'justify-content:center!important;font-size:16px!important;}'
        '.cloze{font-weight:bold!important;'
        'color:${_hex(AppTheme.accent)}!important;}'
        '.memo-type-answer{display:block;margin:8px 0!important;}'
        '.memo-type-given{display:block;}'
        '.memo-type-correct{display:block;margin-top:4px!important;'
        'color:${_hex(AppTheme.accent)}!important;}'
        '</style>';
    final headClose = html.indexOf('</head>');
    if (headClose >= 0) {
      return html.substring(0, headClose) +
          style +
          html.substring(headClose);
    }
    final bodyMatch = RegExp(r'<body[^>]*>').firstMatch(html);
    if (bodyMatch != null) {
      return html.substring(0, bodyMatch.end) +
          style +
          html.substring(bodyMatch.end);
    }
    return style + html;
  }

  static String _hex(Color color) {
    final value = color.toARGB32().toRadixString(16).padLeft(8, '0');
    return '#${value.substring(2)}';
  }

  static String _radius() {
    final radius = AppTheme.cardRadius;
    final text = radius == radius.truncateToDouble()
        ? radius.toInt().toString()
        : radius.toString();
    return '${text}px';
  }
}
