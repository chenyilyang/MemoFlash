import 'package:flutter/material.dart';

/// Draft E neumorphic cool-grey chrome tokens.
/// Source of truth: draft-e/styles.css :root.
class AppTheme {
  AppTheme._();

  // Surface hierarchy
  static const Color canvas = Color(0xFFDFE3EA);
  static const Color surface = Color(0xFFE7EBF0);
  static const Color card = Color(0xFFEAEFF4);
  static const Color elevated = Color(0xFFEFF3F7);

  // Ink scale
  static const Color ink900 = Color(0xFF181A20);
  static const Color ink800 = Color(0xFF22252C);
  static const Color ink700 = Color(0xFF353942);
  static const Color ink500 = Color(0xFF666C78);
  static const Color ink400 = Color(0xFF8B929E);
  static const Color ink300 = Color(0xFFAEB4C0);

  // Button colors
  static const Color primaryButtonTop = Color(0xFF2A2E37);
  static const Color primaryButtonBottom = Color(0xFF1B1E24);
  static const Color primaryButtonBorder = Color(0xFF16181E);
  static const Color primaryButtonText = Color(0xFFF7F9FC);
  static const Color outlineButtonBorder = Color(0xFF2C3039);

  // Borders
  static const Color hairline = Color(0xB8FFFFFF);
  static const Color borderSubtle = Color(0x14181A20);

  /// Streak-ring track grey (Draft E stats page): the unfilled
  /// part of the black progress ring, between surface and ink300.
  static const Color ringTrack = Color(0xFFD6DCE5);

  // Neumorphic shadow groups
  static const List<BoxShadow> raisedLg = <BoxShadow>[
    BoxShadow(
      offset: Offset(10, 12),
      blurRadius: 24,
      color: Color(0x94A6AEBD),
    ),
    BoxShadow(
      offset: Offset(-9, -9),
      blurRadius: 22,
      color: Color(0xEBFFFFFF),
    ),
  ];

  static const List<BoxShadow> raisedMd = <BoxShadow>[
    BoxShadow(
      offset: Offset(6, 7),
      blurRadius: 15,
      color: Color(0x85A6AEBD),
    ),
    BoxShadow(
      offset: Offset(-6, -6),
      blurRadius: 14,
      color: Color(0xEBFFFFFF),
    ),
  ];

  static const List<BoxShadow> raisedSm = <BoxShadow>[
    BoxShadow(
      offset: Offset(4, 4),
      blurRadius: 9,
      color: Color(0x7AA6AEBD),
    ),
    BoxShadow(
      offset: Offset(-4, -4),
      blurRadius: 9,
      color: Color(0xE6FFFFFF),
    ),
  ];

  static const List<BoxShadow> insetMd = <BoxShadow>[
    BoxShadow(
      offset: Offset(4, 4),
      blurRadius: 9,
      color: Color(0x94A7AFBE),
      blurStyle: BlurStyle.inner,
    ),
    BoxShadow(
      offset: Offset(-4, -4),
      blurRadius: 9,
      color: Color(0xEBFFFFFF),
      blurStyle: BlurStyle.inner,
    ),
  ];

  static const List<BoxShadow> insetSm = <BoxShadow>[
    BoxShadow(
      offset: Offset(2.5, 2.5),
      blurRadius: 6,
      color: Color(0x85A7AFBE),
      blurStyle: BlurStyle.inner,
    ),
    BoxShadow(
      offset: Offset(-2.5, -2.5),
      blurRadius: 6,
      color: Color(0xE6FFFFFF),
      blurStyle: BlurStyle.inner,
    ),
  ];

  // Radii & spacing
  static const double cardRadius = 26.0;
  static const double panelRadius = 22.0;
  static const double controlRadius = 999.0;
  static const double gap = 18.0;
  static const double cardPadding = 18.0;

  /// Regular-weight tabular figures so numeric columns align.
  static TextStyle tabularFigure({double? fontSize}) => TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w400,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// Draft E page title style (28px, w900, -0.02em).
  static const TextStyle pageTitle = TextStyle(
    fontSize: 28,
    fontWeight: FontWeight.w900,
    letterSpacing: -0.56,
    color: ink900,
  );

  /// Draft E hero title style (36px, w900, -0.025em).
  static const TextStyle heroTitle = TextStyle(
    fontSize: 36,
    height: 1.14,
    fontWeight: FontWeight.w900,
    letterSpacing: -0.9,
    color: ink900,
  );

  /// Vertical gradient for primary dark pill buttons.
  static const LinearGradient primaryButtonGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[primaryButtonTop, primaryButtonBottom],
  );

  /// Draft E `.btn-pill-primary:active` shadow:
  /// `2px 3px 8px rgba(132, 140, 156, 0.45)` — the reduced shadow
  /// a dark primary pill shows while pressed (paired with a 0.98
  /// scale; the 1px translateY is sub-pixel and omitted).
  static const List<BoxShadow> primaryPressedShadow = <BoxShadow>[
    BoxShadow(
      offset: Offset(2, 3),
      blurRadius: 8,
      color: Color(0x73848C9C),
    ),
  ];

  /// Clean drop shadow for dark primary pill buttons (BlurStyle.normal, no white halo).
  static const List<BoxShadow> primaryButtonShadow = <BoxShadow>[
    BoxShadow(
      offset: Offset(0, 4),
      blurRadius: 12,
      color: Color(0x52181A20),
    ),
  ];

  /// Clean drop shadow for small capsule pills inside cards (BlurStyle.normal, no white halo).
  static const List<BoxShadow> pillShadow = <BoxShadow>[
    BoxShadow(
      offset: Offset(0, 2),
      blurRadius: 6,
      color: Color(0x47A6AEBD),
    ),
  ];

  /// Clean reduced shadow for pressed raised controls (BlurStyle.normal, no BlurStyle.inner).
  static const List<BoxShadow> pressedShadow = <BoxShadow>[
    BoxShadow(
      offset: Offset(0, 1),
      blurRadius: 3,
      color: Color(0x52A6AEBD),
    ),
  ];
}
