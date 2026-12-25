import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/library/providers/library_provider.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/features/playback/providers/wave_provider.dart';
import 'package:yayma/src/features/playback/views/wave_view.dart';

class MobileMix extends StatelessWidget {
  const MobileMix({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SignalBuilder(
      builder: (context) {
        final tracks = likedTracksSignal();
        final wave = currentWaveSeedsSignal().isNotEmpty;
        final playing = wave && isPlayingSignal();
        final seen = <String>{};
        final covers = tracks
            .where(
              (t) => t.coverUrl?.isNotEmpty == true && seen.add(t.coverUrl!),
            )
            .take(5)
            .toList();
        return LayoutBuilder(
          builder: (context, bounds) {
            final width = bounds.maxWidth - 2 * AppSpacing.md;
            return SingleChildScrollView(
              padding: EdgeInsets.only(bottom: context.playerInset),
              child: Center(
                child: SizedBox(
                  width: width,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 9,
                              ),
                              child: Text(
                                'SOYAM',
                                style: TextStyle(
                                  fontSize: 13,
                                  letterSpacing: 1.6,
                                  fontWeight: FontWeight.w900,
                                  color: cs.primary,
                                ),
                              ),
                            ),
                          ),
                          const Spacer(),
                          IconButton.filledTonal(
                            tooltip: 'Настройки волны',
                            onPressed: () =>
                                unawaited(showWaveSettingsSheet(context)),
                            icon: const Icon(Icons.waves_rounded),
                          ),
                          Transform.translate(
                            offset: const Offset(4, 0),
                            child: const MobileSettingsButton(),
                          ),
                        ],
                      ),
                      SizedBox(
                        height: ((bounds.maxHeight - context.playerInset) * .09)
                            .clamp(16, 72),
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: FittedBox(
                              alignment: Alignment.centerLeft,
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'Моя\nволна',
                                style: TextStyle(
                                  color: cs.onSurface,
                                  fontSize: 76,
                                  height: .94,
                                  letterSpacing: -3,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          IconButton.filled(
                            tooltip: playing ? 'Пауза' : 'Включить волну',
                            style: IconButton.styleFrom(
                              backgroundColor: cs.tertiaryContainer,
                              foregroundColor: cs.onTertiaryContainer,
                              minimumSize: Size.square(width < 300 ? 72 : 88),
                            ),
                            iconSize: 38,
                            icon: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : wave
                                  ? Icons.play_arrow_rounded
                                  : Icons.shuffle_rounded,
                            ),
                            onPressed: () => unawaited(
                              wave
                                  ? PlaybackController.togglePlay()
                                  : WaveController.startMyWave(),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        covers.isEmpty ? 'Музыка для вас' : 'Из любимых треков',
                        style: TextStyle(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: width * .86,
                        child: Stack(
                          children: [
                            for (final (index, (x, y, scale, angle)) in const [
                              (.28, .07, .45, -.65),
                              (0.0, .06, .20, .0),
                              (.79, .32, .21, .0),
                              (.065, .51, .28, -.34),
                              (.57, .56, .27, .25),
                            ].indexed)
                              Positioned(
                                left: width * x,
                                top: width * y,
                                child: Transform.rotate(
                                  angle: angle,
                                  child: index < covers.length
                                      ? Semantics(
                                          button: true,
                                          label: covers[index].title,
                                          child: AppCover(
                                            coverUrl: covers[index].coverUrl,
                                            size: width * scale,
                                            radius:
                                                width *
                                                scale *
                                                (index == 0
                                                    ? 0.33
                                                    : index < 3
                                                    ? 0.5
                                                    : .23),
                                            onTap: () => unawaited(
                                              PlaybackController.playTrackList(
                                                tracks,
                                                covers[index].id,
                                                collectionKey: 'liked',
                                              ),
                                            ),
                                          ),
                                        )
                                      : ExcludeSemantics(
                                          child: Container(
                                            width: width * scale,
                                            height: width * scale,
                                            decoration: BoxDecoration(
                                              color: [
                                                cs.primaryContainer,
                                                cs.secondaryContainer,
                                                cs.tertiaryContainer,
                                              ][index % 3],
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    width *
                                                        scale *
                                                        (index < 3 ? 0.5 : .25),
                                                  ),
                                            ),
                                            child: Icon(
                                              const [
                                                Icons.album_rounded,
                                                Icons.music_note_rounded,
                                                Icons.graphic_eq_rounded,
                                                Icons.headphones_rounded,
                                                Icons.favorite_rounded,
                                              ][index],
                                              size: width * scale * .65,
                                              color: [
                                                cs.onPrimaryContainer,
                                                cs.onSecondaryContainer,
                                                cs.onTertiaryContainer,
                                              ][index % 3],
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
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
