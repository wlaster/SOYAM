import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

class HoldHighlight extends StatefulWidget {
  const HoldHighlight({
    required this.child,
    super.key,
    this.onTap,
    this.onLongPress,
  });
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<HoldHighlight> createState() => _HoldHighlightState();
}

class _HoldHighlightState extends State<HoldHighlight>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(
    vsync: this,
    duration: kLongPressTimeout,
    reverseDuration: const Duration(milliseconds: 160),
  );

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPressDown: enabled ? (_) => _progress.forward(from: 0) : null,
      onLongPressCancel: enabled ? () => _progress.reverse() : null,
      onLongPress: widget.onLongPress,
      onLongPressEnd: enabled ? (_) => _progress.reverse() : null,
      child: !enabled
          ? widget.child
          : AnimatedBuilder(
              animation: _progress,
              child: widget.child,
              builder: (context, child) {
                final amount = const Interval(
                  .3,
                  .9,
                  curve: Curves.easeInOut,
                ).transform(_progress.value);
                return DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(5),
                    color: Colors.white.withValues(alpha: .24 * amount),
                    boxShadow: [
                      if (amount > 0)
                        BoxShadow(
                          color: Colors.white.withValues(alpha: .08 * amount),
                          spreadRadius: 2,
                          blurRadius: 4,
                        ),
                    ],
                  ),
                  child: child,
                );
              },
            ),
    );
  }
}

class VolumeTransition extends StatefulWidget {
  const VolumeTransition({
    required this.volume,
    required this.interactive,
    required this.builder,
    super.key,
  });
  final double volume;
  final bool interactive;
  final Widget Function(double) builder;

  @override
  State<VolumeTransition> createState() => _VolumeTransitionState();
}

class _VolumeTransitionState extends State<VolumeTransition> {
  bool _animate = false;
  @override
  void didUpdateWidget(VolumeTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.interactive || oldWidget.volume != widget.volume) {
      _animate =
          !widget.interactive && (oldWidget.volume == 0 || widget.volume == 0);
    }
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: widget.volume),
    duration: _animate ? const Duration(milliseconds: 220) : Duration.zero,
    curve: Curves.easeOutCubic,
    builder: (_, value, _) =>
        widget.builder(widget.interactive ? widget.volume : value),
  );
}
