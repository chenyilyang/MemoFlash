import 'package:flutter/material.dart';

/// Flat editorial-greeting chrome tokens (redesign Task R1).
/// These tokens style the native chrome only; card bodies stay
/// template-rendered, with these same visual tokens applied to WebView
/// cards by the harmonization step. The accent is for data only, and
/// there is no gradient anywhere: primary actions are flat fills.
class AppTheme {
  AppTheme._();

  /// Page ground: white.
  static const Color ground = Color(0xFFFFFFFF);

  /// Tonal panel: near-white tinted one step toward sage.
  static const Color tonalPanel = Color(0xFFF3F7F4);

  /// Primary text ink.
  static const Color ink = Color(0xFF1F201D);

  /// Secondary text grey.
  static const Color muted = Color(0xFF636361);

  /// Data accent: deep teal, used on data only.
  static const Color accent = Color(0xFF1B6E66);

  /// Positive signal green.
  static const Color positive = Color(0xFF2E7D32);

  /// Negative signal red.
  static const Color negative = Color(0xFFB42318);

  /// Card/panel border.
  static const Color border = Color(0xFFEAEAEA);

  /// Large card corner radius.
  static const double cardRadius = 22.0;

  /// Control corner radius: full pill.
  static const double controlRadius = 999.0;

  /// Standard gap between blocks.
  static const double gap = 16.0;

  /// Standard card padding.
  static const double cardPadding = 20.0;

  /// Shared tabular-figure style (R1-M3): regular-weight figures
  /// with tabular figures, so number columns align. Size stays
  /// per-screen; only weight + figure style are shared.
  static TextStyle tabularFigure({double? fontSize}) => TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w400,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
}
