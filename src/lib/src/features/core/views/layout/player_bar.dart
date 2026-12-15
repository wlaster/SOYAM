import 'dart:io';
import 'dart:ui' as ui;

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/visual_effects_provider.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/layout/mobile_mini_player.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/hover_scale.dart';
import 'package:yayma/src/features/core/views/widgets/playback_feedback.dart';
import 'package:yayma/src/features/core/views/widgets/quality_selector.dart';
import 'package:yayma/src/features/core/views/widgets/track_actions_button.dart';
import 'package:yayma/src/features/core/views/widgets/track_context_actions.dart';
import 'package:yayma/src/features/core/views/widgets/track_elements.dart';
import 'package:yayma/src/features/core/views/widgets/track_title.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/models.dart';

class PlayerBar extends StatelessWidget {
  const PlayerBar({super.key});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final navState = currentNavStateSignal.value;
        final showLyrics = showLyricsSignal.value;
        final isHome = navState.section == AppSection.home;

        final useLyricsStyle = isHome && showLyrics;
        final blurEnabled = blurEffectsEnabledSignal.value;
        final alpha = blurEnabled ? (useLyricsStyle ? 0.61 : 0.67) : 0.88;
        const blur = 12.0;

        // Dynamic background color based on theme
        final barColor =
            Color.lerp(
              colorScheme.surfaceContainerHighest,
              Colors.black,
              0.4,
            ) ??
            colorScheme.surface;

        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            if (width < 600) {
              return const MobileMiniPlayer();
            }

            final accentColor = colorScheme.primary;
            double coverSize = 72;
            double volumeWidth = 120;

            if (width < 1100) {
              coverSize = 64;
              volumeWidth = 100;
            }
            if (width < 900) {
              coverSize = 56;
              volumeWidth = 80;
            }
            if (width < 750) {
              coverSize = 48;
              volumeWidth = 60;
            }

            return AnimatedContainer(
              duration: const Duration(milliseconds: 600),
              height: 100,
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.xl),
                child: BackdropFilter(
                  enabled: blurEnabled,
                  filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 600),
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    decoration: BoxDecoration(
                      color: barColor.withValues(alpha: alpha),
                      borderRadius: BorderRadius.circular(AppRadius.xl),
                      border: Border.all(
                        color: colorScheme.onSurface.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: _TrackInfo(coverSize: coverSize),
                        ),
                        Expanded(
                          flex: 4,
                          child: _PlayerControls(accentColor: accentColor),
                        ),
                        Expanded(
                          flex: 3,
                          child: _VolumeAndQuality(
                            accentColor: accentColor,
                            volumeWidth: volumeWidth,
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
      },
    );
  }
}

class _TrackInfo extends StatefulWidget {
  final double coverSize;
  const _TrackInfo({required this.coverSize});

  @override
  State<_TrackInfo> createState() => _TrackInfoState();
}

class _TrackInfoState extends State<_TrackInfo> {
  final ValueNotifier<bool> _isTitleHovered = ValueNotifier(false);
  final ValueNotifier<bool> _isCoverHovered = ValueNotifier(false);

  @override
  void dispose() {
    _isTitleHovered.dispose();
    _isCoverHovered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final meta = trackMetadataSignal();
        final isPlaying = isPlayingSignal();
        final trackId = meta.id;
        if (trackId == null) return const SizedBox();
        final cs = Theme.of(context).colorScheme;

        return Row(
          children: [
            HoverScale(
              cursor: SystemMouseCursors.click,
              hoverScale: 1,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              onTap: () => setSection(AppSection.home),
              onHoverChanged: (h) => _isCoverHovered.value = h,
              child: AnimatedScale(
                scale: isPlaying ? 1.0 : AppCoverMotion.smallPausedScale,
                duration: AppCoverMotion.duration,
                curve: AppCoverMotion.curve,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 400),
                  child: Stack(
                    key: ValueKey(meta.coverUrl),
                    children: [
                      AppCover(
                        coverUrl: meta.coverUrl,
                        size: widget.coverSize,
                        radius: AppRadius.sm,
                      ),
                      Positioned.fill(
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _isCoverHovered,
                          builder: (context, hovered, _) {
                            return AnimatedOpacity(
                              duration: const Duration(milliseconds: 150),
                              opacity: hovered ? 1 : 0,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.home_rounded,
                                  color: cs.onSurface,
                                  size: 24,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: TrackTitleWithBadge(
                                isExplicit: meta.isExplicit,
                                title: MouseRegion(
                                  onEnter: (_) => _isTitleHovered.value = true,
                                  onExit: (_) => _isTitleHovered.value = false,
                                  cursor: meta.albumId != null
                                      ? SystemMouseCursors.click
                                      : SystemMouseCursors.basic,
                                  child: ValueListenableBuilder<bool>(
                                    valueListenable: _isTitleHovered,
                                    builder: (context, hovered, _) {
                                      return HoldHighlight(
                                        key: ValueKey(meta.title),
                                        onLongPress: () =>
                                            copyTrackText(meta.title),
                                        onTap: () {
                                          if (meta.albumId != null) {
                                            navigateTo(
                                              AppSection.album,
                                              meta.albumId,
                                            );
                                          }
                                        },
                                        child: Text(
                                          meta.title,
                                          style: trackTitleStyle(
                                            context,
                                            decoration:
                                                hovered && meta.albumId != null
                                                ? TextDecoration.underline
                                                : null,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),
                            if (meta.version != null)
                              Flexible(
                                child: TrackVersionWidget(
                                  version: meta.version,
                                  fontSize: 12,
                                ),
                              ),
                          ],
                        ),
                        ArtistNamesWidget(
                          artists: meta.artists,
                          fontSize: 16,
                          maxLines: 1,
                          onArtistLongPress: copyTrackText,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: TrackActionsButton.nowPlayingGap),
                  TrackActionsButton.nowPlaying(
                    key: ValueKey(trackId),
                    actions: TrackContextActions(
                      trackId: trackId,
                      title: meta.title,
                      version: meta.version,
                      artists: meta.artists,
                      albumId: meta.albumId,
                      coverUrl: meta.coverUrl,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PlayerControls extends StatelessWidget {
  final Color accentColor;
  const _PlayerControls({required this.accentColor});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final trackId = trackMetadataSignal().id;
        final isPlaying = isPlayingSignal();
        final isLiked = isLikedSignal();
        final isDisliked = isDislikedSignal();
        final isShuffled = isShuffledSignal();
        final repeatMode = repeatModeSignal();
        final showBuffering = showBufferingIndicatorSignal.value;
        final onSurfaceVariant = Theme.of(context).colorScheme.onSurfaceVariant;

        var repeatIcon = Icons.repeat;
        if (repeatMode == RepeatModeDto.single) {
          repeatIcon = Icons.repeat_one;
        }

        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children:
                        [
                              IconButton(
                                tooltip:
                                    currentNavStateSignal().section ==
                                            AppSection.home &&
                                        showLyricsSignal.value
                                    ? 'Скрыть текст'
                                    : 'Показать текст',
                                icon: Icon(
                                  Icons.lyrics_rounded,
                                  size: 20,
                                  color: showLyricsSignal.value
                                      ? accentColor
                                      : onSurfaceVariant,
                                ),
                                onPressed: togglePlayerLyrics,
                              ),
                              IconButton(
                                tooltip: 'Перемешивание',
                                icon: Icon(
                                  Icons.shuffle,
                                  size: 20,
                                  color: isShuffled
                                      ? accentColor
                                      : onSurfaceVariant,
                                ),
                                onPressed: PlaybackController.toggleShuffle,
                              ),
                              IconButton(
                                tooltip: isDisliked
                                    ? 'Снять дизлайк'
                                    : 'Дизлайк',
                                icon: CrossedHeartIcon(
                                  filled: isDisliked,
                                  size: 20,
                                  color: isDisliked
                                      ? Colors.blueGrey
                                      : onSurfaceVariant,
                                ),
                                onPressed: () => trackId != null
                                    ? PlaybackController.toggleDislike(
                                        trackId: trackId,
                                      )
                                    : null,
                              ),
                              const IconButton(
                                tooltip: 'Предыдущий трек',
                                icon: Icon(
                                  Icons.skip_previous_rounded,
                                  size: 28,
                                ),
                                onPressed: PlaybackController.prev,
                              ),
                              IconButton(
                                tooltip: isPlaying ? 'Пауза' : 'Воспроизвести',
                                iconSize: 48,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                                icon: showBuffering
                                    ? M3ECircularWavyProgressIndicator(
                                        strokeWidth: 3,
                                        size: 40,
                                        color: accentColorSignal.value,
                                      )
                                    : AnimatedSwitcher(
                                        duration: const Duration(
                                          milliseconds: 250,
                                        ),
                                        switchInCurve: Curves.easeOutBack,
                                        switchOutCurve: Curves.easeIn,
                                        transitionBuilder: (child, animation) {
                                          return FadeTransition(
                                            opacity: animation,
                                            child: ScaleTransition(
                                              scale: animation,
                                              child: child,
                                            ),
                                          );
                                        },
                                        child: Icon(
                                          isPlaying
                                              ? Icons
                                                    .pause_circle_filled_rounded
                                              : Icons
                                                    .play_circle_filled_rounded,
                                          key: ValueKey<bool>(isPlaying),
                                        ),
                                      ),
                                onPressed: PlaybackController.togglePlay,
                              ),
                              const IconButton(
                                tooltip: 'Следующий трек',
                                icon: Icon(Icons.skip_next_rounded, size: 28),
                                onPressed: PlaybackController.next,
                              ),
                              AnimatedLikeButton(
                                isLiked: isLiked,
                                size: 20,
                                onTap: trackId != null
                                    ? () => PlaybackController.toggleLike(
                                        trackId: trackId,
                                      )
                                    : null,
                              ),
                              IconButton(
                                tooltip: 'Режим повтора',
                                icon: Icon(
                                  repeatIcon,
                                  size: 20,
                                  color: repeatMode != RepeatModeDto.none
                                      ? accentColor
                                      : onSurfaceVariant,
                                ),
                                onPressed: PlaybackController.toggleRepeat,
                              ),
                              CommonQualitySelector(accentColor: accentColor),
                            ]
                            .map(
                              (control) => SizedBox(
                                width: 48,
                                height: 48,
                                child: Center(child: control),
                              ),
                            )
                            .toList(),
                  ),
                ),
              ),
            ),
            CommonProgressSlider(accentColor: accentColor, compact: true),
            const SizedBox(height: 6),
          ],
        );
      },
    );
  }
}

class _VolumeAndQuality extends StatelessWidget {
  final Color accentColor;
  final double volumeWidth;
  const _VolumeAndQuality({
    required this.accentColor,
    required this.volumeWidth,
  });

  @override
  Widget build(BuildContext context) {
    if (Platform.isAndroid) return const SizedBox.shrink();

    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: PlaybackVolumeControls(
        sliderWidth: volumeWidth,
        activeColor: accentColor,
      ),
    );
  }
}
