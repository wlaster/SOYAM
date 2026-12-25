import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/visual_effects_provider.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/widgets/app_context_menu.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/core/views/widgets/playback_feedback.dart';
import 'package:yayma/src/features/core/views/widgets/progress_appearance_slider.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/core/views/widgets/smooth_scroll.dart';
import 'package:yayma/src/features/core/views/widgets/tab_visibility.dart';
import 'package:yayma/src/features/core/views/widgets/track_elements.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/models.dart';

String formatDuration(int ms) {
  final d = Duration(milliseconds: ms);
  return "${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}";
}

/// Groups thousands with spaces: 1234567 -> "1 234 567".
String formatCount(int value, {String separator = ' '}) {
  final digits = value.toString();
  final buffer = StringBuffer();
  final offset = digits.length % 3;
  if (offset > 0) buffer.write(digits.substring(0, offset));
  for (var i = offset; i < digits.length; i += 3) {
    if (buffer.isNotEmpty) buffer.write(separator);
    buffer.write(digits.substring(i, i + 3));
  }
  return buffer.toString();
}

/// Spotify-style audience precision, localized for the Russian interface.
String formatCompactAudience(int value) {
  final (divisor, suffix) = switch (value) {
    >= 999950000 => (1000000000, 'млрд'),
    >= 999950 => (1000000, 'млн'),
    >= 1000 => (1000, 'тыс.'),
    _ => (1, ''),
  };
  if (divisor == 1) return value.toString();
  final amount = (value / divisor)
      .toStringAsFixed(1)
      .replaceFirst(RegExp(r'\.0$'), '')
      .replaceAll('.', ',');
  return '$amount\u00a0$suffix';
}

/// Compact audience per month, or null when there is no data.
String? formatMonthlyListeners(int? value) {
  if (value == null) return null;
  return '${formatCompactAudience(value)} в месяц';
}

/// Compact subtitle for artist cards: monthly listeners, falling back to likes.
String? formatArtistCardSubtitle({int? monthlyListeners, int? likesCount}) {
  final monthly = formatMonthlyListeners(monthlyListeners);
  if (monthly != null) return monthly;
  if (likesCount != null) {
    return '${formatCompactAudience(likesCount)} в любимых';
  }
  return null;
}

class CommonLoadingWidget extends StatelessWidget {
  const CommonLoadingWidget({super.key});
  @override
  Widget build(BuildContext context) {
    return Center(
      child: M3ECircularWavyProgressIndicator(
        size: 56,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }
}

class CommonErrorWidget extends StatelessWidget {
  final String error;
  const CommonErrorWidget({required this.error, super.key});
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        'Ошибка: $error',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}

/// Page-level title shown at the top of a root tab (Library, Search,
/// Settings …). Single source of truth so every tab header renders at the
/// same size.
class MobileSettingsButton extends StatelessWidget {
  const MobileSettingsButton({super.key});
  @override
  Widget build(BuildContext context) => const IconButton.filledTonal(
    tooltip: 'Настройки',
    onPressed: openMobileSettings,
    icon: Icon(Icons.settings_outlined),
  );
}

class CommonPageTitle extends StatelessWidget {
  final String title;

  const CommonPageTitle({required this.title, super.key});

  @override
  Widget build(BuildContext context) {
    final isNarrow = context.isNarrow;

    return Text(
      title,
      style: Theme.of(context).textTheme.displayMedium?.copyWith(
        fontSize: isNarrow ? 24 : 48,
        fontWeight: FontWeight.w900,
        color: Platform.isAndroid
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.onSurface,
        letterSpacing: Platform.isAndroid ? -.5 : -1.5,
        height: 1.05,
      ),
    );
  }
}

class CommonSectionTitle extends StatelessWidget {
  final String title;
  final EdgeInsets? padding;

  const CommonSectionTitle({required this.title, super.key, this.padding});

  @override
  Widget build(BuildContext context) {
    final isNarrow = context.isNarrow;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    final effectivePadding =
        padding ??
        EdgeInsets.symmetric(
          vertical: 24,
          horizontal: context.horizontalPadding,
        );

    return Padding(
      padding: effectivePadding,
      child: Text(
        title,
        style: Theme.of(context).textTheme.headlineMedium?.copyWith(
          fontSize: isNarrow ? 22 : 28,
          fontWeight: FontWeight.w800,
          color: onSurface,
          letterSpacing: -0.5,
          height: 1.1,
        ),
      ),
    );
  }
}

class CommonDetailHeader extends StatelessWidget {
  final String? type;
  final String title;
  final List<TrackArtistDto>? artists;
  final String? subtitle;
  final String? secondarySubtitle;
  final Widget? subtitleWidget;
  final String? coverUrl;
  final double coverSize;
  final bool isCircle;
  final List<Widget>? actions;
  final Widget? titleTrailing;
  final bool compactSpacing;
  final double titleOffsetY;
  final double actionsSpacing;

  const CommonDetailHeader({
    required this.title,
    this.type,
    super.key,
    this.artists,
    this.subtitle,
    this.secondarySubtitle,
    this.subtitleWidget,
    this.coverUrl,
    this.coverSize = 250,
    this.isCircle = false,
    this.actions,
    this.titleTrailing,
    this.compactSpacing = false,
    this.titleOffsetY = 0,
    this.actionsSpacing = 12,
  });

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 900;
    final scheme = Theme.of(context).colorScheme;
    final onSurface = scheme.onSurface;
    final onSurfaceVariant = scheme.onSurfaceVariant;

    final actualCoverSize = isNarrow
        ? (screenWidth - 80).clamp(150.0, 200.0)
        : (isCircle ? 250.0 : coverSize);

    final titleWidget = Transform.translate(
      offset: Offset(0, titleOffsetY),
      child: Text(
        title,
        textAlign: isNarrow ? TextAlign.center : TextAlign.start,
        style: Theme.of(context).textTheme.displayMedium?.copyWith(
          fontSize: screenWidth < 600 ? 28 : (isNarrow ? 34 : 48),
          fontWeight: FontWeight.w900,
          color: onSurface,
          height: 1.05,
          letterSpacing: -1.5,
        ),
      ),
    );

    final content = Column(
      crossAxisAlignment: isNarrow
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (type != null && type!.isNotEmpty) ...[
          Text(
            Platform.isAndroid ? type! : type!.toUpperCase(),
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: onSurface.withValues(alpha: 0.55),
              letterSpacing: Platform.isAndroid ? 0 : 2,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (titleTrailing != null) ...[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: titleWidget),
              const SizedBox(width: 6),
              Transform.translate(
                offset: const Offset(0, 2),
                child: titleTrailing,
              ),
            ],
          ),
        ] else ...[
          titleWidget,
        ],
        if (subtitleWidget != null) ...[
          SizedBox(height: compactSpacing ? 8 : 12),
          subtitleWidget!,
        ] else if (artists != null) ...[
          SizedBox(height: compactSpacing ? 8 : 12),
          ArtistNamesWidget(
            artists: artists!,
            fontSize: isNarrow ? 18 : 24,
            color: onSurfaceVariant,
            alignment: isNarrow ? WrapAlignment.center : WrapAlignment.start,
          ),
        ] else if (subtitle != null) ...[
          SizedBox(height: compactSpacing ? 8 : 12),
          Text(
            subtitle!,
            textAlign: isNarrow ? TextAlign.center : TextAlign.start,
            style: TextStyle(
              fontSize: isNarrow ? 18 : 24,
              color: onSurfaceVariant,
            ),
          ),
        ],
        if (secondarySubtitle != null) ...[
          SizedBox(height: compactSpacing ? 4 : 8),
          Text(
            secondarySubtitle!,
            textAlign: isNarrow ? TextAlign.center : TextAlign.start,
            style: TextStyle(color: onSurfaceVariant.withValues(alpha: 0.6)),
          ),
        ],
        if (actions != null) ...[
          SizedBox(height: compactSpacing ? 16 : 24),
          Wrap(
            spacing: actionsSpacing,
            runSpacing: actionsSpacing,
            alignment: isNarrow ? WrapAlignment.center : WrapAlignment.start,
            children: actions!,
          ),
        ],
      ],
    );

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.horizontalPadding,
        vertical: isNarrow ? 20 : 40,
      ),
      child: isNarrow
          ? Column(
              children: [
                AppCover(
                  coverUrl: coverUrl,
                  size: actualCoverSize,
                  borderRadius: 16,
                  circle: isCircle,
                  canExpand: true,
                  heroTag: coverUrl,
                ),
                const SizedBox(height: 24),
                content,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                SizedBox(
                  width: actualCoverSize,
                  height: actualCoverSize,
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    maxWidth: isCircle ? 250 : actualCoverSize,
                    maxHeight: isCircle ? 250 : actualCoverSize,
                    child: AppCover(
                      coverUrl: coverUrl,
                      size: isCircle ? 250 : actualCoverSize,
                      borderRadius: 16,
                      circle: isCircle,
                      canExpand: true,
                      heroTag: coverUrl,
                    ),
                  ),
                ),
                const SizedBox(width: 40),
                Expanded(child: content),
              ],
            ),
    );
  }
}

class CollectionPlayButton extends StatelessWidget {
  const CollectionPlayButton({
    required this.collectionKey,
    required this.onPlay,
    super.key,
  });
  final String collectionKey;
  final Future<void> Function() onPlay;

  @override
  Widget build(BuildContext context) => SignalBuilder(
    builder: (context) {
      final cs = Theme.of(context).colorScheme;
      final active =
          activeCollectionSignal.value == collectionKey &&
          currentTrackIdSignal.value != null &&
          currentWaveSeedsSignal.value.isEmpty;
      final playing = active && isPlayingSignal.value;
      return IconButton(
        tooltip: playing ? 'Пауза' : 'Слушать',
        onPressed: () =>
            unawaited(active ? PlaybackController.togglePlay() : onPlay()),
        icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        style: IconButton.styleFrom(
          minimumSize: const Size(56, 56),
          iconSize: 26,
          backgroundColor: playing
              ? cs.primary
              : cs.onSurface.withValues(alpha: 0.1),
          foregroundColor: playing ? cs.onPrimary : cs.onSurface,
          side: playing ? null : BorderSide(color: cs.outlineVariant),
        ),
      );
    },
  );
}

class VolumeScrollRegion extends StatefulWidget {
  const VolumeScrollRegion({required this.child, this.onChanged, super.key});
  final Widget child;
  final ValueChanged<int>? onChanged;

  @override
  State<VolumeScrollRegion> createState() => _VolumeScrollRegionState();
}

class _VolumeScrollRegionState extends State<VolumeScrollRegion> {
  double _target = 0;
  DateTime? _lastScroll;
  final ValueNotifier<double?> _wheelVolume = ValueNotifier(null);
  Timer? _wheelLabelTimer;

  @override
  void dispose() {
    _wheelLabelTimer?.cancel();
    _wheelVolume.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerSignal: (event) {
      if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        final now = DateTime.now();
        if (_lastScroll == null ||
            now.difference(_lastScroll!).inMilliseconds > 500) {
          _target = playerVolumeSignal.value.toDouble();
        }
        _lastScroll = now;
        _target = (_target - event.scrollDelta.dy / 40).clamp(0.0, 100.0);
        _wheelVolume.value = _target.roundToDouble();
        _wheelLabelTimer?.cancel();
        _wheelLabelTimer = Timer(const Duration(milliseconds: 650), () {
          _wheelVolume.value = null;
        });
        if (widget.onChanged != null) {
          widget.onChanged!(_target.round());
        } else {
          unawaited(PlaybackController.changeVolume(_target.round()));
        }
      });
    },
    child: _VolumeScrollScope(volume: _wheelVolume, child: widget.child),
  );
}

class _VolumeScrollScope extends InheritedNotifier<ValueNotifier<double?>> {
  const _VolumeScrollScope({
    required ValueNotifier<double?> volume,
    required super.child,
  }) : super(notifier: volume);

  static double? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_VolumeScrollScope>()
      ?.notifier
      ?.value;

  static void clear(BuildContext context) {
    context
            .getInheritedWidgetOfExactType<_VolumeScrollScope>()
            ?.notifier
            ?.value =
        null;
  }
}

class VolumeStateIcon extends StatelessWidget {
  final Color? color;
  final double size;
  final bool compact;
  const VolumeStateIcon({
    super.key,
    this.color,
    this.size = 18,
    this.compact = true,
  });
  @override
  Widget build(BuildContext context) => SignalBuilder(
    builder: (context) {
      final volume = playerVolumeSignal.value;
      return IconButton(
        onPressed: PlaybackController.toggleMute,
        tooltip: volume <= 0 ? 'Включить звук' : 'Выключить звук',
        padding: compact ? EdgeInsets.zero : null,
        constraints: compact
            ? BoxConstraints.tightFor(width: size + 8, height: size + 8)
            : null,
        style: compact
            ? const ButtonStyle(
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(8)),
                  ),
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              )
            : null,
        icon: Icon(
          volume <= 0
              ? Icons.volume_off_rounded
              : volume < 50
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded,
          size: size,
          color: color,
        ),
      );
    },
  );
}

class CommonVolumeSlider extends StatefulWidget {
  final double width;
  final Color? activeColor;
  const CommonVolumeSlider({super.key, this.width = 120, this.activeColor});

  @override
  State<CommonVolumeSlider> createState() => _CommonVolumeSliderState();
}

class _CommonVolumeSliderState extends State<CommonVolumeSlider> {
  double? _dragVolume;
  Timer? _labelTimer;
  bool _showLabel = false;

  void _showVolume(double value) {
    _labelTimer?.cancel();
    setState(() {
      _dragVolume = value;
      _showLabel = true;
    });
    _labelTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _showLabel = false);
    });
  }

  void _finishDrag() {
    _labelTimer?.cancel();
    setState(() {
      _dragVolume = null;
      _showLabel = false;
    });
  }

  @override
  void dispose() {
    _labelTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeColor =
        widget.activeColor ?? Theme.of(context).colorScheme.primary;
    final wheelVolume = _VolumeScrollScope.of(context);
    return SignalBuilder(
      builder: (context) {
        final volume = playerVolumeSignal().toDouble();
        final displayVolume = _dragVolume ?? wheelVolume ?? volume;

        return SizedBox(
          width: widget.width,
          child: Listener(
            onPointerCancel: (_) => _finishDrag(),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                VolumeTransition(
                  volume: displayVolume.clamp(0, 100),
                  interactive: _dragVolume != null || wheelVolume != null,
                  builder: (value) => M3ESlider(
                    value: value,
                    max: 100,
                    label: _showLabel ? '${displayVolume.round()}' : null,
                    decoration: expressSliderDecoration(
                      activeColor: activeColor,
                      inactiveColor: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.15),
                    ),
                    onChangeStart: (value) {
                      _VolumeScrollScope.clear(context);
                      _showVolume(value);
                    },
                    onChanged: (val) {
                      if (_dragVolume != val) _showVolume(val);
                      unawaited(PlaybackController.changeVolume(val.round()));
                    },
                    onChangeEnd: (_) => _finishDrag(),
                  ),
                ),
                if (wheelVolume != null && _dragVolume == null)
                  Positioned(
                    left:
                        M3ESliderDefaults.thumbRadius +
                        (widget.width - 2 * M3ESliderDefaults.thumbRadius) *
                            displayVolume /
                            100,
                    bottom: M3ESliderDefaults.thumbRippleRadius + 16,
                    child: FractionalTranslation(
                      translation: const Offset(-0.5, 0),
                      child: IgnorePointer(
                        child: Container(
                          key: const ValueKey('wheel-volume-label'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.inverseSurface,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text(
                            '${displayVolume.round()}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(
                                context,
                              ).colorScheme.onInverseSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class PlaybackVolumeControls extends StatelessWidget {
  final double sliderWidth;
  final Color activeColor;

  const PlaybackVolumeControls({
    required this.sliderWidth,
    required this.activeColor,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(width: 8);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        VolumeScrollRegion(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Material(
                color: Colors.transparent,
                child: VolumeStateIcon(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  size: 24,
                  compact: false,
                ),
              ),
              gap,
              CommonVolumeSlider(width: sliderWidth, activeColor: activeColor),
            ],
          ),
        ),
        gap,
        const AudioDeviceButton(),
      ],
    );
  }
}

class AudioDeviceButton extends StatefulWidget {
  final double iconSize;
  const AudioDeviceButton({super.key, this.iconSize = 18});

  @override
  State<AudioDeviceButton> createState() => _AudioDeviceButtonState();
}

class _AudioDeviceButtonState extends State<AudioDeviceButton> {
  bool _devicesLoaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDevices());
  }

  Future<void> _loadDevices() async {
    await refreshAudioDevices();
    if (mounted) {
      setState(() => _devicesLoaded = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final devices = audioDevicesSignal.value;
        final selectedDevice = selectedAudioDeviceSignal.value;
        // No accent subscription while the hosting tab is hidden.
        final accentColor = visibleSignal<Color>(context, accentColorSignal);

        final items = [
          AppContextMenuItem<String>(
            value: '',
            label: 'По умолчанию',
            icon: Icons.computer_rounded,
            isSelected: selectedDevice == null,
            color: selectedDevice == null ? accentColor : null,
          ),
          ...devices.map(
            (device) => AppContextMenuItem<String>(
              value: device,
              label: device,
              icon: Icons.speaker_rounded,
              isSelected: device == selectedDevice,
              color: device == selectedDevice ? accentColor : null,
            ),
          ),
        ];

        return AppContextMenu<String>(
          sheetTitle: 'Устройство вывода',
          sheetDescription: 'Выберите устройство для воспроизведения звука.',
          borderRadius: BorderRadius.circular(14),
          hoverColor: Theme.of(
            context,
          ).colorScheme.onSurface.withValues(alpha: 0.08),
          onOpen: () {
            if (!_devicesLoaded) {
              unawaited(_loadDevices());
            }
          },
          onSelected: (value) {
            unawaited(setAudioDevice(value));
          },
          items: items,
          child: IconButton(
            icon: Icon(
              Icons.speaker_group_rounded,
              size: widget.iconSize,
              color: selectedDevice != null
                  ? accentColor
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            tooltip: selectedDevice ?? 'Устройство вывода',
            onPressed: null, // AppContextMenu handles clicks
          ),
        );
      },
    );
  }
}

typedef DataBuilder<T> = Widget Function(BuildContext context, T data);

class CommonAsyncView<T> extends StatelessWidget {
  final AsyncState<T> state;
  final DataBuilder<T> builder;
  final Widget? loading;
  final Widget Function(String error)? error;
  final Widget? empty;
  final bool Function(T data)? isEmpty;

  const CommonAsyncView({
    required this.state,
    required this.builder,
    super.key,
    this.loading,
    this.error,
    this.empty,
    this.isEmpty,
  });

  @override
  Widget build(BuildContext context) {
    return state.map(
      data: (data) {
        if (isEmpty != null && isEmpty!(data)) {
          return empty ?? const Center(child: Text('Пусто'));
        }
        return builder(context, data);
      },
      loading: () => loading ?? const CommonLoadingWidget(),
      error: (Object e, _) => error != null
          ? error!(e.toString())
          : CommonErrorWidget(error: e.toString()),
    );
  }
}

class CommonDetailSliverLayout extends StatelessWidget {
  final Widget header;
  final List<Widget> slivers;
  final ScrollController? controller;
  final Future<void> Function()? onRefresh;

  const CommonDetailSliverLayout({
    required this.header,
    required this.slivers,
    super.key,
    this.controller,
    this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final scrollView = SmoothScroll(
      child: CustomScrollView(
        controller: controller,
        physics: onRefresh != null
            ? const AlwaysScrollableScrollPhysics()
            : null,
        slivers: [
          if (Platform.isAndroid)
            const SliverToBoxAdapter(child: SizedBox(height: 64)),
          SliverToBoxAdapter(child: header),
          ...slivers,
          SliverToBoxAdapter(
            child: SizedBox(
              height: Platform.isAndroid ? context.playerInset + 8 : 140,
            ),
          ),
        ],
      ),
    );
    final refresh = onRefresh;
    if (refresh == null) return scrollView;
    return AppRefreshIndicator(onRefresh: refresh, child: scrollView);
  }
}

/// Shared pull-to-refresh for the whole app: branded colors,
/// triggers on the top edge only.
class AppRefreshIndicator extends StatelessWidget {
  final Future<void> Function() onRefresh;
  final Widget child;
  final double displacement;

  const AppRefreshIndicator({
    required this.onRefresh,
    required this.child,
    super.key,
    this.displacement = 40,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return RefreshIndicator(
      onRefresh: onRefresh,
      color: cs.primary,
      backgroundColor: cs.surfaceContainerHighest,
      displacement: displacement,
      child: child,
    );
  }
}

class CommonProgressSlider extends StatefulWidget {
  final Color? accentColor;
  final double maxWidth;
  final bool compact;
  final bool alignTimeToTrack;
  const CommonProgressSlider({
    this.accentColor,
    super.key,
    this.maxWidth = double.infinity,
    this.compact = false,
    this.alignTimeToTrack = false,
  });

  @override
  State<CommonProgressSlider> createState() => _CommonProgressSliderState();
}

class _CommonProgressSliderState extends State<CommonProgressSlider> {
  double? _dragValue;
  String? _dragTrackId;
  bool _isDragging = false;
  int _holdSeq = 0;
  Timer? _confirmTimer;

  @override
  void dispose() {
    _confirmTimer?.cancel();
    super.dispose();
  }

  /// Drops the held drag value. Never runs while the user is actively
  /// dragging, so a late seek completion or fallback timer can't yank the
  /// thumb out from under the finger.
  void _clearDrag() {
    _confirmTimer?.cancel();
    _confirmTimer = null;
    if (mounted && !_isDragging && _dragValue != null) {
      setState(() {
        _dragValue = null;
        _dragTrackId = null;
      });
    }
  }

  void _onDragStart(double val) {
    _holdSeq++; // invalidate pending seek-completion callbacks
    // Also aborts a pending deferred commit (see _onDragEnd): if a new
    // drag took over the gesture, the thumb jump must not seek.
    _confirmTimer?.cancel();
    _isDragging = true;
    setState(() {
      _dragValue = val;
      _dragTrackId = currentTrackIdSignal.peek();
    });
  }

  void _onDragUpdate(double val) {
    // Keyboard adjustments can report a value without onChangeStart.
    _dragTrackId ??= currentTrackIdSignal.peek();
    setState(() => _dragValue = val);
  }

  void _onDragEnd(double val) {
    _isDragging = false;
    // M3ESlider reports widget.value here, which can be one frame stale: a
    // fast press+release can complete within a single frame, so no rebuild
    // happens between onTapDown and onTapUp and widget.value is still the
    // pre-tap position — committing it makes the thumb snap back to where
    // it was and the seek looks lost. onChanged already ran with the fresh
    // tapped value and it is held in _dragValue, so prefer our own state;
    // never overwrite it with val.
    final commitValue = _dragValue ?? val;
    // The slider can report onChangeEnd when a drag cancels a tap.
    // Wait for the drag to take over and coalesce rapid clicks.
    _confirmTimer?.cancel();
    _confirmTimer = Timer(const Duration(milliseconds: 100), () {
      _commitSeek(commitValue);
    });
  }

  void _commitSeek(double val) {
    if (!mounted || _isDragging) return;
    if (_dragTrackId == null || _dragTrackId != currentTrackIdSignal.peek()) {
      _clearDrag();
      return;
    }
    // Fallback: don't stick forever if the seek never completes at all
    // (e.g. a hung backend). The hold is normally dropped right after the
    // seek call below returns: on success the new position has been
    // applied, on failure the backend resets the position and publishes a
    // correction — so no positional heuristic is needed here.
    _confirmTimer = Timer(const Duration(seconds: 2), _clearDrag);
    final seq = ++_holdSeq;
    unawaited(
      PlaybackController.seekTo(
        Duration(milliseconds: val.toInt()),
      ).whenComplete(() {
        if (_holdSeq == seq) _clearDrag();
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.maxWidth),
      child: SignalBuilder(
        builder: (context) {
          final progress = trackProgressSignal();
          final trackId = currentTrackIdSignal();
          // A seek hold that is no longer anchored to the current track
          // (the track changed after the drag ended) is stale — drop it so
          // the live position of the new track takes over.
          if (_dragValue != null && !_isDragging && trackId != _dragTrackId) {
            final staleTrackId = _dragTrackId;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_dragTrackId == staleTrackId) _clearDrag();
            });
          }
          // Guard against a zero/unknown duration (e.g. streams). The
          // non-compact branch used to pass a raw 0 max while the compact
          // branch clamped to 1.0 — use the same guard for both.
          final maxDur = progress.durationMs > 0 ? progress.durationMs : 1.0;
          final dur = progress.durationMs;
          final displayPosition = _dragValue ?? progress.positionMs;
          final trackHeight = widget.compact ? 4.0 : 6.0;
          final thumbRadius = widget.compact ? 4.0 : 6.0;
          final fontSize = widget.compact ? 11.0 : 12.0;
          // No accent subscription while the hosting tab is hidden.
          final accentColor =
              widget.accentColor ??
              visibleSignal<Color>(context, accentColorSignal);
          final onSurfaceVariant = Theme.of(
            context,
          ).colorScheme.onSurfaceVariant;

          final appearance = visibleSignal(context, progressAppearanceSignal);
          final trackInset = appearance == ProgressAppearance.standard
              ? M3ESliderDefaults.thumbRadius
              : ProgressAppearanceSlider.trackInset;
          final timeInset = appearance == ProgressAppearance.android
              ? trackInset - ProgressAppearanceSlider.waveStrokeWidth / 2
              : trackInset;
          Widget slider(Widget standard) =>
              appearance == ProgressAppearance.standard
              ? standard
              : ProgressAppearanceSlider(
                  appearance: appearance,
                  value: displayPosition.clamp(0, maxDur),
                  max: maxDur,
                  color: accentColor,
                  inactiveColor: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.15),
                  onStart: _onDragStart,
                  onChanged: _onDragUpdate,
                  onEnd: _onDragEnd,
                );
          Widget fullWidthTrack(Widget child) {
            if (!Platform.isAndroid) return child;
            // Each slider reserves space for the thumb beyond the track ends.
            return LayoutBuilder(
              builder: (context, bounds) {
                final width = bounds.maxWidth + 2 * (trackInset - 2);
                return OverflowBox(
                  fit: OverflowBoxFit.deferToChild,
                  minWidth: width,
                  maxWidth: width,
                  child: child,
                );
              },
            );
          }

          return widget.compact
              ? Row(
                  children: [
                    SizedBox(
                      width: 40,
                      child: Text(
                        formatDuration(displayPosition.toInt()),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: onSurfaceVariant,
                          fontSize: fontSize,
                          fontWeight: FontWeight.bold,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Expanded(
                      child: ClipRect(
                        child: SizedBox(
                          height: 28,
                          child: slider(
                            M3ESlider(
                              value: displayPosition.clamp(0, maxDur),
                              max: maxDur,
                              decoration: expressSliderDecoration(
                                activeColor: accentColor,
                                trackHeight: trackHeight,
                                thumbWidth: thumbRadius,
                                thumbHeight: thumbRadius * 3.5,
                                inactiveColor: Theme.of(
                                  context,
                                ).colorScheme.onSurface.withValues(alpha: 0.15),
                              ),
                              onChangeStart: _onDragStart,
                              onChanged: _onDragUpdate,
                              onChangeEnd: _onDragEnd,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 40,
                      child: Text(
                        formatDuration(dur.toInt()),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: onSurfaceVariant,
                          fontSize: fontSize,
                          fontWeight: FontWeight.bold,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                )
              : Column(
                  children: [
                    fullWidthTrack(
                      slider(
                        M3ESlider(
                          value: displayPosition.clamp(0.0, maxDur),
                          max: maxDur,
                          decoration: expressSliderDecoration(
                            activeColor: accentColor,
                            trackHeight: trackHeight,
                            thumbWidth: thumbRadius * 1.4,
                            thumbHeight: thumbRadius * 4,
                            inactiveColor: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: 0.15),
                          ),
                          onChangeStart: _onDragStart,
                          onChanged: _onDragUpdate,
                          onChangeEnd: _onDragEnd,
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: widget.alignTimeToTrack ? timeInset : 0,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: widget.alignTimeToTrack
                            ? CrossAxisAlignment.baseline
                            : CrossAxisAlignment.center,
                        textBaseline: widget.alignTimeToTrack
                            ? TextBaseline.alphabetic
                            : null,
                        children: [
                          Text(
                            formatDuration(displayPosition.toInt()),
                            style: TextStyle(
                              color: onSurfaceVariant,
                              fontSize: fontSize,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          Text(
                            formatDuration(dur.toInt()),
                            style: TextStyle(
                              color: onSurfaceVariant,
                              fontSize: fontSize,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
        },
      ),
    );
  }
}

M3ESliderDecoration expressSliderDecoration({
  required Color activeColor,
  required Color inactiveColor,
  double trackHeight = 4,
  double thumbWidth = 5,
  double thumbHeight = 20,
}) {
  return M3ESliderDecoration(
    haptic: M3EHapticFeedback.light,
    hapticConfig: const M3EHapticConfig(
      deltaProgressForDragThreshold: 0.04,
      progressBasedDragMinScale: 0.05,
      progressBasedDragMaxScale: 0.45,
      additionalVelocityMaxBump: 0.05,
      minimumDragInterval: Duration(milliseconds: 45),
    ),
    trackHeight: trackHeight,
    trackCornerRadius: trackHeight / 2,
    thumbWidth: thumbWidth,
    thumbHeight: thumbHeight,
    colors: M3ESliderColors(
      thumbColor: activeColor,
      disabledThumbColor: activeColor,
      activeTrackColor: activeColor,
      inactiveTrackColor: inactiveColor,
      disabledActiveTrackColor: activeColor,
      disabledInactiveTrackColor: inactiveColor,
      activeTickColor: activeColor,
      inactiveTickColor: inactiveColor,
      disabledActiveTickColor: activeColor,
      disabledInactiveTickColor: inactiveColor,
    ),
  );
}

/// A like/heart toggle with a springy pop and an expanding "burst" ring.
/// Feels alive: a quick ring whoosh + pop of the heart when it's turned on.
class AnimatedLikeButton extends StatefulWidget {
  final bool isLiked;
  final double size;
  final Color? likedColor;
  final bool showBackground;
  final VoidCallback? onTap;

  const AnimatedLikeButton({
    required this.isLiked,
    super.key,
    this.size = 22,
    this.likedColor,
    this.showBackground = true,
    this.onTap,
  });

  @override
  State<AnimatedLikeButton> createState() => _AnimatedLikeButtonState();
}

class _AnimatedLikeButtonState extends State<AnimatedLikeButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _burst = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  );
  late final Animation<double> _ringGrowth = CurvedAnimation(
    parent: _burst,
    curve: const Interval(0, 0.55, curve: Curves.easeOutCubic),
  );
  late final Animation<double> _ringFade = Tween<double>(
    begin: 0.5,
    end: 0,
  ).animate(CurvedAnimation(parent: _burst, curve: Curves.easeOut));

  @override
  void didUpdateWidget(covariant AnimatedLikeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isLiked && widget.isLiked) {
      _burst.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _burst.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hexSize = widget.size;
    final color = widget.isLiked
        ? (widget.likedColor ?? Colors.redAccent)
        : cs.onSurfaceVariant;

    return Tooltip(
      message: widget.isLiked ? 'Убрать из любимых' : 'В любимые',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        // Local Material: ink paints here, not on a Material buried under the
        // player backdrop, where the hover layer would be invisible.
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            // Matches the global iconButtonTheme corner radius so the hover
            // backdrop looks identical to neighbouring player buttons.
            borderRadius: BorderRadius.circular(14),
            // Match the M3 IconButton state layer, otherwise hover is invisible.
            hoverColor: widget.showBackground
                ? cs.onSurfaceVariant.withValues(alpha: 0.1)
                : Colors.transparent,
            highlightColor: widget.showBackground
                ? cs.onSurfaceVariant.withValues(alpha: 0.1)
                : Colors.transparent,
            splashColor: widget.showBackground ? null : Colors.transparent,
            focusColor: widget.showBackground ? null : Colors.transparent,
            child: SizedBox(
              width: math.max<double>(hexSize + 12, 40),
              height: math.max<double>(hexSize + 12, 40),
              child: AnimatedBuilder(
                animation: _burst,
                builder: (context, child) {
                  return Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.none,
                    children: [
                      if (_burst.isAnimating || _burst.value > 0)
                        CustomPaint(
                          size: Size(hexSize * 2.4, hexSize * 2.4),
                          painter: _BurstPainter(
                            progress: _ringGrowth.value,
                            opacity: _ringFade.value,
                            color: color,
                          ),
                        ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 320),
                        switchInCurve: Curves.easeOutBack,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: ScaleTransition(
                              scale: animation,
                              child: child,
                            ),
                          );
                        },
                        child: _HeartGlyph(
                          key: ValueKey<bool>(widget.isLiked),
                          filled: widget.isLiked,
                          size: hexSize,
                          color: color,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BurstPainter extends CustomPainter {
  final double progress;
  final double opacity;
  final Color color;

  _BurstPainter({
    required this.progress,
    required this.opacity,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || opacity <= 0) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..color = color.withValues(alpha: opacity);
    final center = size.center(Offset.zero);
    canvas.drawCircle(center, (size.shortestSide / 2) * progress, paint);
  }

  @override
  bool shouldRepaint(covariant _BurstPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.opacity != opacity ||
        oldDelegate.color != color;
  }
}

/// Shared application dialog shell: one shape, one title style and standard
/// dismiss buttons for every standard AlertDialog-based dialog.
///
/// Anything non-standard (custom positioning, bare Dialog hosts like login or
/// the account menu) stays on raw Dialog/AlertDialog deliberately.
class AppDialog extends StatelessWidget {
  /// Fully custom title (e.g. a row with a close button or tabs). Takes
  /// precedence over [title]/[titleIcon].
  final Widget? titleWidget;

  /// Plain-text title, rendered bold in [titleStyle] unless overridden.
  final String? title;

  /// Optional leading icon for the plain-text title row.
  final IconData? titleIcon;

  /// Style for the plain-text title. Defaults to bold onSurface.
  final TextStyle? titleStyle;

  final Widget? content;

  /// Constrains content width (replaces `SizedBox(width: ...)` wrappers).
  final double? contentWidth;

  final List<Widget>? actions;

  final EdgeInsetsGeometry? titlePadding;
  final EdgeInsetsGeometry? contentPadding;
  final EdgeInsetsGeometry? actionsPadding;
  final ShapeBorder? shape;
  final Color? surfaceTintColor;
  final bool scrollable;

  const AppDialog({
    super.key,
    this.titleWidget,
    this.title,
    this.titleIcon,
    this.titleStyle,
    this.content,
    this.contentWidth,
    this.actions,
    this.titlePadding,
    this.contentPadding,
    this.actionsPadding,
    this.shape,
    this.surfaceTintColor,
    this.scrollable = false,
  });

  /// The app-wide dialog shape. Used automatically; exposed for the rare
  /// dialog that needs the shape without the full shell.
  static ShapeBorder shapeOf(BuildContext context) {
    return RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.xxl),
      side: BorderSide(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.1),
      ),
    );
  }

  /// Standard dismiss action with default button color.
  static Widget cancelButton(BuildContext context, [String label = 'Отмена']) {
    return TextButton(
      onPressed: () => Navigator.pop(context),
      child: Text(label),
    );
  }

  /// Standard dismiss action in muted color.
  static Widget closeButton(BuildContext context, [String label = 'Закрыть']) {
    final cs = Theme.of(context).colorScheme;
    return TextButton(
      onPressed: () => Navigator.pop(context),
      child: Text(label, style: TextStyle(color: cs.onSurfaceVariant)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final titleText = title;

    var effectiveTitle = titleWidget;
    effectiveTitle ??= titleText != null
        ? Row(
            children: [
              if (titleIcon != null) ...[
                Icon(titleIcon, color: cs.onSurface),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(
                  titleText,
                  style:
                      titleStyle ??
                      TextStyle(
                        color: cs.onSurface,
                        fontWeight: FontWeight.bold,
                      ),
                ),
              ),
            ],
          )
        : null;

    var body = content;
    if (body != null && contentWidth != null) {
      body = SizedBox(width: contentWidth, child: body);
    }

    return AlertDialog(
      shape: shape ?? shapeOf(context),
      surfaceTintColor: surfaceTintColor,
      titlePadding: titlePadding,
      contentPadding: contentPadding,
      actionsPadding: actionsPadding,
      scrollable: scrollable,
      title: effectiveTitle,
      content: body,
      actions: actions,
    );
  }
}

class CrossedHeartIcon extends StatelessWidget {
  const CrossedHeartIcon({
    super.key,
    this.filled = false,
    this.size,
    this.color,
  });
  final bool filled;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final extent = size ?? IconTheme.of(context).size ?? 24;
    final tint =
        color ??
        IconTheme.of(context).color ??
        Theme.of(context).colorScheme.onSurface;
    return SizedBox.square(
      dimension: extent,
      child: Stack(
        children: [
          ClipPath(
            clipper: const _HeartSlashGap(),
            child: _HeartGlyph(filled: filled, size: extent, color: tint),
          ),
          Positioned.fill(
            child: Center(
              child: Transform.translate(
                offset: Offset(-extent * 0.04, -extent * 0.04),
                child: OverflowBox(
                  maxWidth: extent * 1.21,
                  child: Transform.rotate(
                    angle: 0.785398,
                    child: Container(
                      width: extent * 1.21,
                      height: extent / 12,
                      color: tint,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HeartSlashGap extends CustomClipper<Path> {
  const _HeartSlashGap();

  @override
  Path getClip(Size size) {
    final gap = size.width * 0.14;
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..moveTo(-gap, 0)
      ..lineTo(0, -gap)
      ..lineTo(size.width + gap, size.height)
      ..lineTo(size.width, size.height + gap)
      ..close();
  }

  @override
  bool shouldReclip(_HeartSlashGap oldClipper) => false;
}

// Shared by like and dislike so the heart outline and size stay identical.
class _HeartGlyph extends StatelessWidget {
  const _HeartGlyph({
    required this.filled,
    required this.size,
    required this.color,
    super.key,
  });
  final bool filled;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Icon(
    filled ? Icons.favorite : Icons.favorite_border,
    size: size,
    color: color,
  );
}

class MobileBackButton extends StatelessWidget {
  const MobileBackButton({required this.onPressed, super.key});
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 48,
    child: Center(
      child: IconButton.filledTonal(
        tooltip: 'Назад',
        onPressed: onPressed,
        icon: const Icon(Icons.arrow_back_rounded),
      ),
    ),
  );
}
