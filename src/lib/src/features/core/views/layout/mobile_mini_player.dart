import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';

import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/visual_effects_provider.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/layout/mobile_full_player.dart';
import 'package:yayma/src/features/core/views/layout/mobile_plate.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';

class MobileMiniPlayer extends StatefulWidget {
  const MobileMiniPlayer({super.key});

  @override
  State<MobileMiniPlayer> createState() => _MobileMiniPlayerState();
}

class _MobileMiniPlayerState extends State<MobileMiniPlayer> {
  final GlobalKey _plateKey = GlobalKey();
  double _dragOffset = 0;
  bool _isNext = true;
  Duration _animationDuration = Duration.zero;
  bool _expandingFromDrag = false;
  MobileFullPlayerController? _expandController;
  Rect? _dragPlateRect;
  double _expandStartY = 0;

  bool _openFullPlayer() {
    if (trackMetadataSignal.peek().id == null) return false;

    final box = _plateKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;

    final plateRect = box.localToGlobal(Offset.zero) & box.size;
    _dragPlateRect = plateRect;
    final coverScale = Platform.isAndroid || isPlayingSignal.peek()
        ? 1.0
        : 0.96;
    final coverCenter = Offset(
      plateRect.left + MiniPlateLayout.coverCenterOffset,
      plateRect.center.dy,
    );
    final coverRect = Rect.fromCenter(
      center: coverCenter,
      width: MiniPlateLayout.coverSize * coverScale,
      height: MiniPlateLayout.coverSize * coverScale,
    );

    mobileFullPlayerController.reset();
    mobileFullPlayerOrigin.value = MobileFullPlayerOrigin(
      plateRect: plateRect,
      coverRect: coverRect,
    );
    mobileMiniPlayerPlateRect.value = plateRect;
    mobileFullPlayerOpenSignal.value = true;
    return true;
  }

  /// Publishes the plate rect for the full player to collapse into.
  void _syncPlateRect() {
    final box = _plateKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    if (rect != mobileMiniPlayerPlateRect.value) {
      mobileMiniPlayerPlateRect.value = rect;
    }
  }

  void _onExpandDragDown(DragDownDetails details) {
    _expandStartY = details.globalPosition.dy;
    _expandingFromDrag = false;
    _expandController = null;
    _dragPlateRect = null;
  }

  void _onExpandDragUpdate(DragUpdateDetails details) {
    final dy = details.globalPosition.dy - _expandStartY;
    if (!_expandingFromDrag) {
      if (dy > -12) return;
      if (!_openFullPlayer()) return;
      _expandingFromDrag = true;
      _expandController = mobileFullPlayerController;
    }
    _updateExpandDrag(details.globalPosition.dy);
  }

  void _updateExpandDrag(double globalY) {
    final dy = globalY - _expandStartY;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final travel = _dragPlateRect?.top;
    final progress =
        (-dy / (travel == null || travel <= 1 ? screenHeight * 0.5 : travel))
            .clamp(0.0, 1.0);
    _expandController!.updateDrag(progress);
  }

  void _onExpandDragEnd(DragEndDetails details) {
    if (!_expandingFromDrag) {
      _resetExpandDrag();
      return;
    }
    final progress = _expandController!.progress;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final travel = _dragPlateRect?.top;
    final distance = travel == null || travel <= 1
        ? screenHeight * 0.5
        : travel;
    final velocity = details.primaryVelocity ?? 0;
    final normalizedVelocity = -velocity / distance;
    final projected = (progress + normalizedVelocity * 0.1).clamp(0.0, 1.0);
    _expandController!.endDrag(
      expand: projected > 0.12,
      velocity: normalizedVelocity,
    );
    _resetExpandDrag();
  }

  void _onExpandDragCancel() {
    if (_expandingFromDrag) {
      _expandController!.endDrag(expand: _expandController!.progress > 0.12);
    }
    _resetExpandDrag();
  }

  void _resetExpandDrag() {
    _expandingFromDrag = false;
    _expandController = null;
    _dragPlateRect = null;
  }

  @override
  void dispose() {
    if (_expandingFromDrag) {
      _expandController?.endDrag(expand: false);
    }
    super.dispose();
  }

  void _onDragStart(DragStartDetails details) {
    setState(() {
      _animationDuration = Duration.zero;
    });
  }

  void _onDragUpdate(DragUpdateDetails details) {
    setState(() {
      _dragOffset += details.primaryDelta ?? 0;
    });
  }

  Future<void> _onDragEnd(DragEndDetails details) async {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final defaultWidth = screenWidth - 32;
    const minWidth = 80.0;

    final collapseLeftOffset = minWidth - defaultWidth;
    final collapseRightOffset = defaultWidth - minWidth;
    final velocity = details.primaryVelocity ?? 0;

    const transitionDuration = Duration(milliseconds: 300);

    if (_dragOffset > 100 || velocity > 300) {
      setState(() {
        _isNext = false;
        _animationDuration = transitionDuration;
        _dragOffset = collapseRightOffset;
      });
      await Future<void>.delayed(transitionDuration);
      await PlaybackController.prev();
      if (mounted) {
        setState(() {
          _animationDuration = transitionDuration;
          _dragOffset = 0;
        });
      }
    } else if (_dragOffset < -100 || velocity < -300) {
      setState(() {
        _isNext = true;
        _animationDuration = transitionDuration;
        _dragOffset = collapseLeftOffset;
      });
      await Future<void>.delayed(transitionDuration);
      await PlaybackController.next();
      if (mounted) {
        setState(() {
          _animationDuration = transitionDuration;
          _dragOffset = 0;
        });
      }
    } else {
      setState(() {
        _animationDuration = transitionDuration;
        _dragOffset = 0;
      });
    }
  }

  Widget _buildContentTransition(Widget child, Animation<double> animation) {
    final meta = trackMetadataSignal();
    final isIncoming = child.key == ValueKey(meta.id);

    final slideOffset = _isNext ? const Offset(1, 0) : const Offset(-1, 0);

    return SlideTransition(
      position: Tween<Offset>(
        begin: isIncoming ? slideOffset : -slideOffset,
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: FadeTransition(opacity: animation, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final navState = currentNavStateSignal.value;
        final showLyrics = showLyricsSignal.value;
        final isHome = navState.section == AppSection.home;

        final surface = MiniPlateSurface(
          lyricsStyle: isHome && showLyrics,
          colorScheme: colorScheme,
        );

        final screenWidth = MediaQuery.sizeOf(context).width;
        final defaultWidth = screenWidth - MiniPlateLayout.sideInset * 2;

        final slideTranslation = _dragOffset > 0 ? _dragOffset : 0.0;
        final slideWidth = (defaultWidth - _dragOffset.abs()).clamp(
          80.0,
          defaultWidth,
        );

        final contentOpacity = (1.0 - _dragOffset.abs() / 150).clamp(0.0, 1.0);
        final buttonOpacity = (1.0 - _dragOffset.abs() / 100).clamp(0.0, 1.0);

        final meta = trackMetadataSignal();
        final playerOpen = mobileFullPlayerOpenSignal();

        // Visual gap only: the Android system navigation inset is applied by
        // the app shell (Positioned bottom offset in layout.dart), so it
        // must not be added here a second time.
        const bottomPadding = 8.0;
        // Height of the plate.
        const barHeight = 72.0;

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncPlateRect();
        });

        return Opacity(
          // The full player draws a collapsed copy of the plate while it
          // collapses into it, so the two must never be visible at once.
          opacity: playerOpen ? 0 : 1,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              MiniPlateLayout.sideInset,
              0,
              MiniPlateLayout.sideInset,
              bottomPadding,
            ),
            child: SizedBox(
              height: barHeight,
              width: defaultWidth,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onTap: _openFullPlayer,
                onVerticalDragDown: _onExpandDragDown,
                onVerticalDragUpdate: _onExpandDragUpdate,
                onVerticalDragEnd: _onExpandDragEnd,
                onVerticalDragCancel: _onExpandDragCancel,
                onHorizontalDragStart: _onDragStart,
                onHorizontalDragUpdate: _onDragUpdate,
                onHorizontalDragEnd: _onDragEnd,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.centerLeft,
                  children: [
                    AnimatedPositioned(
                      duration: _animationDuration,
                      curve: Curves.easeOutCubic,
                      left: slideTranslation,
                      width: slideWidth,
                      height: barHeight,
                      child: ClipRRect(
                        key: _plateKey,
                        borderRadius: BorderRadius.circular(
                          MiniPlateLayout.radius,
                        ),
                        child: BackdropFilter(
                          enabled:
                              blurEffectsEnabledSignal.value &&
                              surface.blur > 0,
                          filter: ui.ImageFilter.blur(
                            sigmaX: surface.blur,
                            sigmaY: surface.blur,
                          ),
                          child: ColoredBox(
                            color: surface.color.withValues(
                              alpha: surface.alpha,
                            ),
                            child: Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                const Positioned.fill(
                                  child: MiniProgressFill(),
                                ),
                                Positioned.fill(
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 350),
                                    transitionBuilder: _buildContentTransition,
                                    child: _TrackContentPair(
                                      key: ValueKey(meta.id),
                                      opacity: contentOpacity,
                                      defaultWidth: defaultWidth,
                                      animationDuration: _animationDuration,
                                    ),
                                  ),
                                ),
                                Positioned(
                                  right: 8,
                                  child: AnimatedOpacity(
                                    duration: _animationDuration,
                                    curve: Curves.easeOutCubic,
                                    opacity: buttonOpacity,
                                    child: const MiniTransport(),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TrackContentPair extends StatelessWidget {
  final double opacity;
  final double defaultWidth;
  final Duration animationDuration;

  const _TrackContentPair({
    required this.opacity,
    required this.defaultWidth,
    required this.animationDuration,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        Positioned(
          left: MiniPlateLayout.sideInset,
          child: AnimatedOpacity(
            duration: animationDuration,
            curve: Curves.easeOutCubic,
            opacity: opacity,
            child: const _MobileCover(coverSize: MiniPlateLayout.coverSize),
          ),
        ),
        Positioned(
          left: MiniPlateLayout.titleInset,
          width: MiniPlateLayout.titleWidth(defaultWidth),
          child: AnimatedOpacity(
            duration: animationDuration,
            curve: Curves.easeOutCubic,
            opacity: opacity,
            child: const ClipRect(
              child: MiniTrackTextInfo(copyOnLongPress: true),
            ),
          ),
        ),
      ],
    );
  }
}

class _MobileCover extends StatelessWidget {
  final double coverSize;
  const _MobileCover({required this.coverSize});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final meta = trackMetadataSignal();
        final isPlaying = isPlayingSignal();
        final playerOpen = mobileFullPlayerOpenSignal();
        if (meta.id == null) return const SizedBox();

        final cover = AppCover(
          coverUrl: meta.coverUrl,
          size: coverSize,
          circle: true,
          placeholderIcon: Icons.music_note,
        );
        if (Platform.isAndroid) return cover;

        return AnimatedScale(
          scale: isPlaying ? 1.0 : AppCoverMotion.smallPausedScale,
          duration: playerOpen ? Duration.zero : AppCoverMotion.duration,
          curve: AppCoverMotion.curve,
          child: cover,
        );
      },
    );
  }
}
