import 'package:flutter/material.dart';

/// Draft E pressed-state wrapper: rebuilds [builder] with `pressed`
/// true between tap-down and tap-up/cancel, so the child can swap
/// its neumorphic decoration to the `:active` style from
/// draft-e/styles.css (inset shadow for raised controls, reduced
/// shadow for the dark primary pill).
///
/// Instant swap only — no animation is added here: the press style
/// is a state change, and reduce-motion / overlay-platform instant
/// behaviour is unaffected. When [onTap] is null the control never
/// reports pressed (disabled state).
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.onTap,
    this.onLongPress,
    required this.builder,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  final Widget Function(BuildContext context, bool pressed) builder;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value) {
      setState(() => _pressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null ? null : (_) => _setPressed(true),
      onTapUp: widget.onTap == null ? null : (_) => _setPressed(false),
      onTapCancel: widget.onTap == null ? null : () => _setPressed(false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              _setPressed(false);
              widget.onLongPress!.call();
            },
      child: widget.builder(context, _pressed),
    );
  }
}
