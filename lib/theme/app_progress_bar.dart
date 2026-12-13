import 'package:flutter/material.dart';

import 'app_theme.dart';

/// Capsule progress bar that guarantees tiny positive fractions remain visible
/// with a minimum pill fill width while preserving rounded caps.
class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    super.key,
    required this.value,
    this.height = 6.0,
    this.minFillWidth = 8.0,
  });

  final double value;
  final double height;
  final double minFillWidth;

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        var fillWidth = 0.0;
        if (clamped > 0.0 && maxWidth > 0.0) {
          final effectiveMin =
              minFillWidth < maxWidth ? minFillWidth : maxWidth;
          fillWidth = (maxWidth * clamped).clamp(effectiveMin, maxWidth);
        }
        return Container(
          height: height,
          width: double.infinity,
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: AppTheme.borderSubtle,
            borderRadius: BorderRadius.circular(AppTheme.controlRadius),
          ),
          child: fillWidth > 0.0
              ? Container(
                  width: fillWidth,
                  height: height,
                  decoration: BoxDecoration(
                    color: AppTheme.ink800,
                    borderRadius:
                        BorderRadius.circular(AppTheme.controlRadius),
                  ),
                )
              : null,
        );
      },
    );
  }
}
