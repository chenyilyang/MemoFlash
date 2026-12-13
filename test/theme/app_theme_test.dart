import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/theme/app_theme.dart';

void main() {
  test('tokens match the Draft E neumorphic cool-grey sheet', () {
    expect(AppTheme.canvas, const Color(0xFFDFE3EA));
    expect(AppTheme.surface, const Color(0xFFE7EBF0));
    expect(AppTheme.card, const Color(0xFFEAEFF4));
    expect(AppTheme.elevated, const Color(0xFFEFF3F7));

    expect(AppTheme.ink900, const Color(0xFF181A20));
    expect(AppTheme.ink800, const Color(0xFF22252C));
    expect(AppTheme.ink700, const Color(0xFF353942));
    expect(AppTheme.ink500, const Color(0xFF666C78));
    expect(AppTheme.ink400, const Color(0xFF8B929E));
    expect(AppTheme.ink300, const Color(0xFFAEB4C0));

    expect(AppTheme.primaryButtonTop, const Color(0xFF2A2E37));
    expect(AppTheme.primaryButtonBottom, const Color(0xFF1B1E24));
    expect(AppTheme.primaryButtonBorder, const Color(0xFF16181E));
    expect(AppTheme.primaryButtonText, const Color(0xFFF7F9FC));
    expect(AppTheme.outlineButtonBorder, const Color(0xFF2C3039));

    expect(AppTheme.cardRadius, 26.0);
    expect(AppTheme.panelRadius, 22.0);
    expect(AppTheme.controlRadius, 999.0);
  });

  test('neumorphic shadow groups exist with expected offsets', () {
    expect(AppTheme.raisedLg, isA<List<BoxShadow>>());
    expect(AppTheme.raisedLg, isNotEmpty);
    expect(AppTheme.raisedMd, isA<List<BoxShadow>>());
    expect(AppTheme.raisedMd, isNotEmpty);
    expect(AppTheme.raisedSm, isA<List<BoxShadow>>());
    expect(AppTheme.raisedSm, isNotEmpty);
    expect(AppTheme.insetMd, isA<List<BoxShadow>>());
    expect(AppTheme.insetMd, isNotEmpty);
    expect(AppTheme.insetSm, isA<List<BoxShadow>>());
    expect(AppTheme.insetSm, isNotEmpty);

    expect(
      AppTheme.raisedLg.any((s) => s.offset == const Offset(10, 12)),
      isTrue,
    );
    expect(
      AppTheme.raisedLg.any((s) => s.offset == const Offset(-9, -9)),
      isTrue,
    );
  });

  test('shape-safe shadow groups have no BlurStyle.inner', () {
    for (final group in <List<BoxShadow>>[
      AppTheme.primaryButtonShadow,
      AppTheme.pillShadow,
      AppTheme.pressedShadow,
    ]) {
      expect(group, isNotEmpty);
      expect(
        group.any((s) => s.blurStyle == BlurStyle.inner),
        isFalse,
      );
    }
  });

  test('tabularFigure returns TextStyle with tabular figures', () {
    final defaultStyle = AppTheme.tabularFigure();
    expect(
      defaultStyle.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );

    final sizedStyle = AppTheme.tabularFigure(fontSize: 20);
    expect(sizedStyle.fontSize, 20);
    expect(
      sizedStyle.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
  });

  test('retired editorial tokens are removed from app_theme.dart', () {
    final source = File('lib/theme/app_theme.dart').readAsStringSync();
    final lower = source.toLowerCase();

    for (final name in const ['pos' 'itive', 'neg' 'ative']) {
      final decl = RegExp('\\bstatic\\s+const\\s+Color\\s+$name\\b');
      expect(decl.hasMatch(source), isFalse, reason: '$name must be removed');
    }

    for (final hex in const [
      'f3' 'f7f4',
      '1b' '6e66',
      '2e' '7d32',
      'b4' '2318',
    ]) {
      expect(lower.contains(hex), isFalse, reason: 'retired hex $hex found');
    }
  });
}
