import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/theme/app_theme.dart';

void main() {
  test('tokens match the dealt editorial-greeting sheet', () {
    expect(AppTheme.ground, const Color(0xFFFFFFFF));
    expect(AppTheme.tonalPanel, const Color(0xFFF3F7F4));
    expect(AppTheme.ink, const Color(0xFF1F201D));
    expect(AppTheme.muted, const Color(0xFF636361));
    expect(AppTheme.accent, const Color(0xFF1B6E66));
    expect(AppTheme.positive, const Color(0xFF2E7D32));
    expect(AppTheme.negative, const Color(0xFFB42318));
    expect(AppTheme.border, const Color(0xFFEAEAEA));
    expect(AppTheme.cardRadius, 22.0);
    expect(AppTheme.controlRadius, 999.0);
    expect(AppTheme.gap, 16.0);
    expect(AppTheme.cardPadding, 20.0);
  });
}
