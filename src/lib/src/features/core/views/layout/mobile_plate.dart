import 'dart:io';

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/views/widgets/playback_feedback.dart';
import 'package:yayma/src/features/core/views/widgets/track_elements.dart';
import 'package:yayma/src/features/core/views/widgets/track_title.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';

/// Geometry of the mini player plate.
///
/// The mini player renders the plate and the full player renders a collapsed
/// copy of it, so both take their numbers from here: a difference of a pixel
/// or two shows up when the copy is replaced by the real plate.
class MiniPlateLayout {
  /// Side inset of the plate content: the cover and the progress bar.
  static const double sideInset = 16;

  /// Left inset of the title / artist block.
  static const double titleInset = 80;

  static const radius = 24.0;

  static const double coverSize = 48;

  /// Offset of the cover centre from the plate's left edge.
  static const double coverCenterOffset = sideInset + coverSize / 2;

  /// Width of the title block inside the plate.
  static double titleWidth(double plateWidth) =>
      (plateWidth - titleInset - 108).clamp(0, double.infinity);
}

/// Surface of the mini plate: background colour, opacity, blur and border.
///
/// The plate and its collapsed copy have to look identical, so they share
/// this: a difference here shows up as the copy turning into a slightly
/// different pill at the end of the collapse.
class MiniPlateSurface {
  /// Whether the lyrics style is active.
  final bool lyricsStyle;

  final ColorScheme colorScheme;

  const MiniPlateSurface({
    required this.lyricsStyle,
    required this.colorScheme,
  });

  /// Background colour of the plate.
  Color get color => Color.alphaBlend(
    colorScheme.primary.withValues(alpha: .20),
    colorScheme.surfaceContainer,
  );

  /// Opacity of the plate background.
  double get alpha => lyricsStyle ? (Platform.isAndroid ? 0.82 : 0.86) : 1.0;

  /// Blur sigma of the plate backdrop.
  double get blur => lyricsStyle ? 0.0 : 2.0;
}

/// Title and artist block of the mini plate.
class MiniTrackTextInfo extends StatelessWidget {
  final bool copyOnLongPress;

  const MiniTrackTextInfo({super.key, this.copyOnLongPress = false});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final meta = trackMetadataSignal();
        if (meta.id == null) return const SizedBox.shrink();

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: HoldHighlight(
                    key: ValueKey(meta.title),
                    onTap: meta.albumId == null
                        ? null
                        : () => openTrackAlbum(meta.albumId, meta.id),
                    onLongPress: copyOnLongPress
                        ? () => copyTrackText(meta.title)
                        : null,
                    child: Text(
                      meta.version?.isNotEmpty == true
                          ? '${meta.title} (${meta.version})'
                          : meta.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: trackTitleStyle(context, weight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
            ArtistNamesWidget(
              artists: meta.artists,
              maxLines: 1,
              onArtistLongPress: copyOnLongPress ? copyTrackText : null,
            ),
          ],
        );
      },
    );
  }
}

class MiniTransport extends StatelessWidget {
  const MiniTransport({super.key});
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SignalBuilder(
        builder: (context) {
          final id = trackMetadataSignal().id;
          final liked = isLikedSignal();
          return IconButton(
            tooltip: liked ? 'Убрать из любимых' : 'В любимые',
            icon: Icon(
              liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: liked ? Theme.of(context).colorScheme.primary : null,
            ),
            onPressed: id == null
                ? null
                : () => PlaybackController.toggleLike(trackId: id),
          );
        },
      ),
      const MiniPlayPauseButton(),
    ],
  );
}

/// Play / pause button of the mini plate.
class MiniPlayPauseButton extends StatelessWidget {
  const MiniPlayPauseButton({super.key});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final isPlaying = isPlayingSignal();
        final showBuffering = showBufferingIndicatorSignal.value;
        return IconButton(
          tooltip: isPlaying ? 'Пауза' : 'Воспроизвести',
          padding: EdgeInsets.zero,
          color: Theme.of(context).colorScheme.primary,
          iconSize: 40,
          icon: showBuffering
              ? M3ECircularWavyProgressIndicator(
                  strokeWidth: 3,
                  size: 40,
                  color: accentColorSignal.value,
                )
              : AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  switchInCurve: Curves.easeOutBack,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, animation) {
                    return FadeTransition(
                      opacity: animation,
                      child: ScaleTransition(scale: animation, child: child),
                    );
                  },
                  child: Icon(
                    isPlaying
                        ? Icons.pause_circle_filled_rounded
                        : Icons.play_circle_filled_rounded,
                    key: ValueKey<bool>(isPlaying),
                  ),
                ),
          onPressed: PlaybackController.togglePlay,
        );
      },
    );
  }
}

/// Read-only playback progress painted behind the mini-player content.
class MiniProgressFill extends StatelessWidget {
  const MiniProgressFill({super.key});
  @override
  Widget build(BuildContext context) => SignalBuilder(
    builder: (context) {
      final progress = trackProgressSignal();
      final fraction = progress.durationMs > 0
          ? (progress.positionMs / progress.durationMs).clamp(0.0, 1.0)
          : 0.0;
      return IgnorePointer(
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: fraction,
            heightFactor: 1,
            child: ColoredBox(
              color: Theme.of(
                context,
              ).colorScheme.primary.withValues(alpha: .16),
            ),
          ),
        ),
      );
    },
  );
}
