import 'dart:async';
import 'dart:io';

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/core/views/widgets/tab_visibility.dart';
import 'package:yayma/src/features/core/views/widgets/track_actions_button.dart';
import 'package:yayma/src/features/core/views/widgets/track_context_actions.dart';
import 'package:yayma/src/features/core/views/widgets/track_elements.dart';
import 'package:yayma/src/features/core/views/widgets/track_list.dart';
import 'package:yayma/src/features/core/views/widgets/track_title.dart';
import 'package:yayma/src/features/library/providers/library_provider.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/models.dart';

class CommonTrackTile extends StatefulWidget {
  final String trackId;
  final int? durationMs;
  final bool isLiked;
  final bool isDisliked;
  final bool isExplicit;
  final bool linkHighlighted;
  final bool replaceLeadingWhenPlaying;
  final String title;
  final String? version;
  final List<TrackArtistDto> artists;
  final Widget? leading;
  final Widget? trailing;
  final List<Widget>? hoverActions;
  final VoidCallback? onTap;
  final VoidCallback? onTitleTap;
  final EdgeInsetsGeometry? contentPadding;
  final String? albumId;
  final double? artistFontSize;

  /// Cover for the sheet menu header on Android, when [leading] is
  /// not a cover (e.g. the track number in an album).
  final String? sheetCoverUrl;

  const CommonTrackTile({
    required this.trackId,
    required this.title,
    required this.artists,
    super.key,
    this.durationMs,
    this.isLiked = false,
    this.isDisliked = false,
    this.isExplicit = false,
    this.linkHighlighted = false,
    this.replaceLeadingWhenPlaying = false,
    this.version,
    this.leading,
    this.trailing,
    this.hoverActions,
    this.onTap,
    this.onTitleTap,
    this.contentPadding,
    this.albumId,
    this.artistFontSize,
    this.sheetCoverUrl,
  });

  @override
  State<CommonTrackTile> createState() => _CommonTrackTileState();
}

class _CommonTrackTileState extends State<CommonTrackTile> {
  final ValueNotifier<bool> _isHovered = ValueNotifier(false);
  final ValueNotifier<bool> _isPressed = ValueNotifier(false);
  final ValueNotifier<bool> _isTitleHovered = ValueNotifier(false);
  final ValueNotifier<bool> _isMenuOpen = ValueNotifier(false);

  @override
  void dispose() {
    _isHovered.dispose();
    _isPressed.dispose();
    _isMenuOpen.dispose();
    _isTitleHovered.dispose();
    super.dispose();
  }

  void _handleTap() {
    widget.onTap?.call();
  }

  Widget _adjustLeading(Widget leading, bool isNarrow) {
    if (leading is AppCover &&
        (Platform.isAndroid || (isNarrow && leading.size == 64))) {
      return AppCover(
        key: leading.key,
        coverUrl: leading.coverUrl ?? leading.url,
        url: leading.url,
        localUri: leading.localUri,
        size: Platform.isAndroid ? MobileTrackLayout.coverSize : 48,
        circle: leading.circle,
        heroTag: leading.heroTag,
        onTap: leading.onTap,
        borderRadius: leading.borderRadius,
        radius: Platform.isAndroid ? 8 : leading.radius,
        shape: leading.shape,
        canExpand: leading.canExpand,
        hoverEnabled: leading.hoverEnabled,
        hoverScale: leading.hoverScale,
        fit: leading.fit,
        placeholderIcon: leading.placeholderIcon,
      );
    }
    return leading;
  }

  /// Actions shared with the full player menu.
  TrackContextActions get _trackActions {
    final leading = widget.leading;
    final cover = leading is AppCover ? leading : null;
    return TrackContextActions(
      trackId: widget.trackId,
      title: widget.title,
      version: widget.version,
      artists: widget.artists,
      albumId: widget.albumId,
      coverUrl: cover?.coverUrl ?? cover?.url ?? widget.sheetCoverUrl,
      localCoverUri: cover?.localUri,
    );
  }

  /// Open the bottom menu (sheet) with actions on a track.
  Future<void> _showTrackBottomSheet() => _trackActions.showSheet(context);

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final isNarrow = context.isNarrow;

        final effectivePadding = Platform.isAndroid
            ? MobileTrackLayout.contentPadding
            : widget.contentPadding ??
                  EdgeInsets.symmetric(
                    horizontal: DesktopTrackLayout.horizontalPadding(
                      isNarrow: isNarrow,
                    ),
                    vertical: isNarrow ? 4 : 8,
                  );

        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: _handleTap,
            onHover: (value) => _isHovered.value = value,
            onHighlightChanged: (value) => _isPressed.value = value,
            hoverColor: Theme.of(
              context,
            ).colorScheme.onSurface.withValues(alpha: 0.06),
            focusColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Theme.of(
              context,
            ).colorScheme.primary.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: ValueListenableBuilder<bool>(
              valueListenable: _isHovered,
              builder: (context, isHovered, child) {
                return ValueListenableBuilder<bool>(
                  valueListenable: _isMenuOpen,
                  builder: (context, isMenuOpen, child) {
                    final showHighlighted = isHovered || isMenuOpen;
                    return ValueListenableBuilder<bool>(
                      valueListenable: _isPressed,
                      builder: (context, isPressed, child) {
                        return AnimatedScale(
                          scale: isPressed ? 0.98 : 1.0,
                          duration: Duration(
                            milliseconds: isPressed ? 80 : 180,
                          ),
                          curve: isPressed
                              ? Curves.easeOutCubic
                              : Curves.easeOutBack,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            padding: effectivePadding,
                            constraints: Platform.isAndroid
                                ? const BoxConstraints.tightFor(
                                    height: MobileTrackLayout.rowHeight,
                                  )
                                : BoxConstraints(minHeight: isNarrow ? 64 : 72),
                            decoration: BoxDecoration(
                              color: widget.linkHighlighted
                                  ? Color.alphaBlend(
                                      Theme.of(context).colorScheme.primary
                                          .withValues(alpha: .26),
                                      Theme.of(
                                        context,
                                      ).colorScheme.surfaceContainerHigh,
                                    )
                                  : isMenuOpen
                                  ? Theme.of(context).colorScheme.onSurface
                                        .withValues(alpha: 0.08)
                                  : Platform.isAndroid
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.surfaceContainerHigh
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(
                                Platform.isAndroid ? 22 : AppRadius.sm,
                              ),
                            ),
                            child: Row(
                              children: [
                                if (widget.leading != null) ...[
                                  Padding(
                                    padding: EdgeInsets.only(
                                      left:
                                          !Platform.isAndroid &&
                                              widget.leading is AppCover
                                          ? DesktopTrackLayout.leadingInset
                                          : 0,
                                    ),
                                    child: _LeadingPlayingBadge(
                                      trackId: widget.trackId,
                                      replace: widget.replaceLeadingWhenPlaying,
                                      child: _adjustLeading(
                                        widget.leading!,
                                        isNarrow,
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: Platform.isAndroid
                                        ? MobileTrackLayout.textGap
                                        : isNarrow
                                        ? 12
                                        : 16,
                                  ),
                                ],
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: MouseRegion(
                                              onEnter: (_) =>
                                                  _isTitleHovered.value = true,
                                              onExit: (_) =>
                                                  _isTitleHovered.value = false,
                                              cursor: widget.onTitleTap != null
                                                  ? SystemMouseCursors.click
                                                  : SystemMouseCursors.basic,
                                              child: GestureDetector(
                                                behavior:
                                                    HitTestBehavior.opaque,
                                                onTap: widget.onTitleTap,
                                                child: ValueListenableBuilder<bool>(
                                                  valueListenable:
                                                      _isTitleHovered,
                                                  builder: (context, hovered, _) {
                                                    if (Platform.isAndroid) {
                                                      final title =
                                                          widget
                                                                  .version
                                                                  ?.isNotEmpty ==
                                                              true
                                                          ? '${widget.title} (${widget.version})'
                                                          : widget.title;
                                                      return Text.rich(
                                                        TextSpan(
                                                          text: title,
                                                          children: [
                                                            if (widget
                                                                .isExplicit)
                                                              const WidgetSpan(
                                                                alignment:
                                                                    PlaceholderAlignment
                                                                        .middle,
                                                                child:
                                                                    ExplicitTrackBadge(),
                                                              ),
                                                          ],
                                                        ),
                                                        style: trackTitleStyle(
                                                          context,
                                                          weight:
                                                              FontWeight.bold,
                                                        ),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                      );
                                                    }
                                                    return Text(
                                                      widget.title,
                                                      style: trackTitleStyle(
                                                        context,
                                                        weight: FontWeight.bold,
                                                        decoration:
                                                            hovered &&
                                                                widget.onTitleTap !=
                                                                    null
                                                            ? TextDecoration
                                                                  .underline
                                                            : null,
                                                      ),
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    );
                                                  },
                                                ),
                                              ),
                                            ),
                                          ),
                                          SignalBuilder(
                                            builder: (context) {
                                              // No subscriptions while the hosting tab is hidden.
                                              final isDownloading =
                                                  visibleSignal(
                                                    context,
                                                    downloadingTracksSignal,
                                                  ).contains(widget.trackId);
                                              final isDownloaded =
                                                  visibleSignal(
                                                    context,
                                                    downloadedTracksSignal,
                                                  ).contains(widget.trackId);

                                              if (!isDownloading &&
                                                  !isDownloaded) {
                                                return const SizedBox.shrink();
                                              }

                                              return Padding(
                                                padding: const EdgeInsets.only(
                                                  left: 6,
                                                ),
                                                child: isDownloading
                                                    ? M3ECircularWavyProgressIndicator(
                                                        strokeWidth: 2,
                                                        size: isNarrow
                                                            ? 12
                                                            : 14,
                                                      )
                                                    : Icon(
                                                        Icons
                                                            .download_done_rounded,
                                                        size: isNarrow
                                                            ? 14
                                                            : 16,
                                                        color: Theme.of(
                                                          context,
                                                        ).colorScheme.primary,
                                                      ),
                                              );
                                            },
                                          ),
                                          if (!Platform.isAndroid &&
                                              widget.isExplicit)
                                            const ExplicitTrackBadge(),
                                          if (!Platform.isAndroid)
                                            TrackVersionWidget(
                                              version: widget.version,
                                              fontSize: isNarrow ? 12 : 14,
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      ArtistNamesWidget(
                                        artists: widget.artists,
                                        maxLines: Platform.isAndroid ? 1 : null,
                                        fontSize:
                                            widget.artistFontSize ??
                                            (isNarrow ? 13 : 15),
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: Platform.isAndroid
                                      ? MobileTrackLayout.textGap
                                      : isNarrow
                                      ? 12
                                      : 16,
                                ),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (!Platform.isAndroid &&
                                        widget.hoverActions != null)
                                      SizedBox(
                                        width:
                                            40.0 * widget.hoverActions!.length,
                                        child: showHighlighted
                                            ? Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: widget.hoverActions!
                                                    .map(
                                                      (action) => SizedBox(
                                                        width: 40,
                                                        height: 40,
                                                        child: action,
                                                      ),
                                                    )
                                                    .toList(),
                                              )
                                            : null,
                                      ),
                                    if (!Platform.isAndroid)
                                      SignalBuilder(
                                        builder: (context) {
                                          final id = widget.trackId
                                              .split(':')
                                              .first;
                                          final liked =
                                              visibleSignal(
                                                context,
                                                trackLikeOverridesSignal,
                                              )[id] ??
                                              widget.isLiked;
                                          final pending = visibleSignal(
                                            context,
                                            pendingTrackLikesSignal,
                                          ).contains(id);
                                          final disliked =
                                              widget.isDisliked ||
                                              visibleSignal(
                                                context,
                                                dislikedTracksSignal,
                                              ).any(
                                                (track) =>
                                                    track.id.split(':').first ==
                                                    id,
                                              );
                                          if (disliked &&
                                              !_isHovered.value &&
                                              !Platform.isAndroid) {
                                            return const SizedBox(
                                              width: 40,
                                              height: 40,
                                            );
                                          }
                                          return Tooltip(
                                            message: liked
                                                ? 'Убрать из любимых'
                                                : 'В любимые',
                                            child: AnimatedLikeButton(
                                              key: ValueKey('track-like-$id'),
                                              showBackground: false,
                                              isLiked: liked,
                                              size: 20,
                                              onTap: () {
                                                if (!pending) {
                                                  unawaited(
                                                    PlaybackController.toggleLike(
                                                      trackId: widget.trackId,
                                                      isLiked: liked,
                                                    ),
                                                  );
                                                }
                                              },
                                            ),
                                          );
                                        },
                                      ),
                                    if (!Platform.isAndroid)
                                      const SizedBox(width: 8),
                                    if (!Platform.isAndroid &&
                                        widget.durationMs != null)
                                      SizedBox(
                                        width: 48,
                                        child: Text(
                                          formatDuration(widget.durationMs!),
                                          textAlign: TextAlign.end,
                                          style: TextStyle(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSurface
                                                .withValues(alpha: 0.38),
                                          ),
                                        ),
                                      )
                                    else if (widget.trailing != null)
                                      widget.trailing!,
                                    if (!Platform.isAndroid)
                                      const SizedBox(width: 8),
                                    SizedBox(
                                      width: 40,
                                      child: Platform.isAndroid
                                          ? IconButton(
                                              icon: const Icon(
                                                Icons.more_vert_rounded,
                                              ),
                                              tooltip: 'Действия',
                                              onPressed: _showTrackBottomSheet,
                                            )
                                          : showHighlighted
                                          ? TrackActionsButton(
                                              actions: _trackActions,
                                              onOpen: () =>
                                                  _isMenuOpen.value = true,
                                              onClose: () =>
                                                  _isMenuOpen.value = false,
                                              onAction: () =>
                                                  _isHovered.value = false,
                                            )
                                          : null,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Badge over leading (usually the cover): visible only on the current track.
/// While playing — animated equalizer, while paused — static.
class _LeadingPlayingBadge extends StatelessWidget {
  final String trackId;
  final Widget child;
  final bool replace;

  const _LeadingPlayingBadge({
    required this.trackId,
    required this.child,
    this.replace = false,
  });

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        // No subscriptions while the hosting tab is hidden.
        final isCurrent =
            visibleSignal(context, currentTrackIdSignal) == trackId;
        if (!isCurrent) return child;
        final isPlaying = visibleSignal(context, isPlayingSignal);
        final scheme = Theme.of(context).colorScheme;
        if (replace) {
          return Stack(
            alignment: Alignment.center,
            children: [
              Visibility(
                visible: false,
                maintainSize: true,
                maintainState: true,
                maintainAnimation: true,
                child: child,
              ),
              TrackPlayingIndicator(
                isPlaying: isPlaying,
                color: scheme.primary,
              ),
            ],
          );
        }
        return Stack(
          clipBehavior: Clip.none,
          children: [
            child,
            Positioned(
              right: -6,
              bottom: -6,
              child: Tooltip(
                message: isPlaying ? 'Сейчас играет' : 'Текущий трек на паузе',
                child: Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: scheme.surface, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.3),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: TrackPlayingIndicator(
                    isPlaying: isPlaying,
                    height: 12,
                    color: scheme.onPrimary,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
