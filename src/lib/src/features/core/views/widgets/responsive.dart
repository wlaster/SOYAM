import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Space to append to scrollable content beneath the floating Android player.
class PlayerInset extends InheritedWidget {
  const PlayerInset({required this.height, required super.child, super.key});
  final double height;
  @override
  bool updateShouldNotify(PlayerInset oldWidget) => height != oldWidget.height;
}

class _HeaderInset extends InheritedWidget {
  const _HeaderInset({required this.height, required super.child});
  final double height;
  @override
  bool updateShouldNotify(_HeaderInset oldWidget) => height != oldWidget.height;
}

/// Keep the controls pinned while the list scrolls beneath their translucent surface.
class ScrollHeader extends StatefulWidget {
  const ScrollHeader({
    required this.header,
    required this.body,
    this.fadeBodyOnScroll = false,
    super.key,
  });
  final Widget header;
  final Widget body;
  final bool fadeBodyOnScroll;
  @override
  State<ScrollHeader> createState() => _ScrollHeaderState();
}

class _ScrollHeaderState extends State<ScrollHeader> {
  final GlobalKey _key = GlobalKey();
  double _height = 0;
  void _measure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = _key.currentContext?.findRenderObject();
      if (mounted &&
          box is RenderBox &&
          box.hasSize &&
          box.size.height != _height) {
        setState(() => _height = box.size.height);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          widget.header,
          Expanded(
            child: context.isDesktop && widget.fadeBodyOnScroll
                ? _ScrollTopFade(child: widget.body)
                : widget.body,
          ),
        ],
      );
    }
    final top = context.headerInset;
    if (_height == 0) _measure();
    return Stack(
      fit: StackFit.expand,
      children: [
        _HeaderInset(height: top + _height, child: widget.body),
        Positioned(
          top: top,
          left: 0,
          right: 0,
          child: NotificationListener<SizeChangedLayoutNotification>(
            onNotification: (_) {
              _measure();
              return false;
            },
            child: SizeChangedLayoutNotifier(
              child: ColoredBox(
                key: _key,
                color: Theme.of(
                  context,
                ).colorScheme.surface.withValues(alpha: .90),
                child: widget.header,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ScrollTopFade extends StatefulWidget {
  const _ScrollTopFade({required this.child});

  final Widget child;

  @override
  State<_ScrollTopFade> createState() => _ScrollTopFadeState();
}

class _ScrollTopFadeState extends State<_ScrollTopFade> {
  static const _fadeHeight = 24.0;
  double _opacity = 1;

  void _update(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != Axis.vertical) return;
    final opacity = 1 - (metrics.extentBefore / _fadeHeight).clamp(0.0, 1.0);
    if (opacity != _opacity) setState(() => _opacity = opacity);
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        _update(notification.metrics, notification.depth);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          _update(notification.metrics, notification.depth);
          return false;
        },
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: _opacity),
              Colors.white,
            ],
            stops: [0, (_fadeHeight / bounds.height).clamp(0.0, 1.0)],
          ).createShader(bounds),
          child: widget.child,
        ),
      ),
    );
  }
}

extension ResponsiveContext on BuildContext {
  double get headerInset =>
      dependOnInheritedWidgetOfExactType<_HeaderInset>()?.height ?? 0;
  double get playerInset =>
      dependOnInheritedWidgetOfExactType<PlayerInset>()?.height ?? 0;
  double get screenWidth => MediaQuery.sizeOf(this).width;
  double get screenHeight => MediaQuery.sizeOf(this).height;

  bool get isNarrow => screenWidth < 600;
  bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  double get horizontalPadding => isNarrow ? 20.0 : 40.0;
  double get topPadding => isNarrow ? 40.0 : 60.0;

  EdgeInsets get viewPadding =>
      EdgeInsets.fromLTRB(horizontalPadding, topPadding, horizontalPadding, 20);
}
