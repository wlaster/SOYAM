import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:window_manager/window_manager.dart';
import 'package:yayma/src/features/album/views/album_view.dart';
import 'package:yayma/src/features/artist/views/artist_view.dart';
import 'package:yayma/src/features/auth/views/yandex_id_view.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/visual_effects_provider.dart';
import 'package:yayma/src/features/core/views/layout/background.dart';
import 'package:yayma/src/features/core/views/layout/mobile_full_player.dart';
import 'package:yayma/src/features/core/views/layout/navigation_bar.dart';
import 'package:yayma/src/features/core/views/layout/player_bar.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/core/views/widgets/tab_visibility.dart';
import 'package:yayma/src/features/home/views/home_view.dart';
import 'package:yayma/src/features/library/views/library_view.dart';
import 'package:yayma/src/features/library/views/playlist_view.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/features/search/providers/search_provider.dart';
import 'package:yayma/src/features/search/views/search_view.dart';
import 'package:yayma/src/features/settings/views/settings_view.dart';
import 'package:yayma/src/rust/api/content.dart' show isTrackLink;

class AppLayout extends StatefulWidget {
  const AppLayout({super.key});

  @override
  State<AppLayout> createState() => _AppLayoutState();
}

class _AppLayoutState extends State<AppLayout> {
  bool _menuOpen = false;
  final _menus = GlobalKey<NavigatorState>();
  Widget _pages() => Stack(
    children: [
      for (final root in rootSections) _RootBucket(root: root),
      if (Platform.isAndroid) _FloatingBackButton(),
    ],
  );
  final PageStorageBucket _bucket = PageStorageBucket();

  bool get _canPasteLink {
    final focus = FocusManager.instance.primaryFocus?.context;
    return mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        currentNavStateSignal.peek().section != AppSection.yandexId &&
        focus?.widget is! EditableText &&
        focus?.findAncestorWidgetOfExactType<EditableText>() == null;
  }

  KeyEventResult _pasteShortcut(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        event.physicalKey != PhysicalKeyboardKey.keyV ||
        !keys.isControlPressed ||
        keys.isAltPressed ||
        keys.isShiftPressed ||
        keys.isMetaPressed ||
        !_canPasteLink) {
      return KeyEventResult.ignored;
    }
    unawaited(_pasteLink());
    return KeyEventResult.handled;
  }

  Future<void> _pasteLink() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (text == null ||
        text.isEmpty ||
        !await isTrackLink(query: text) ||
        !_canPasteLink) {
      return;
    }
    setSearchQuery(text, immediate: true);
    pastedLinkSignal.value++;
    if (currentNavStateSignal.peek().section != AppSection.search) {
      navigateTo(AppSection.search);
    }
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addLateKeyEventHandler(_pasteShortcut);
  }

  @override
  void dispose() {
    FocusManager.instance.removeLateKeyEventHandler(_pasteShortcut);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        currentRootSignal();
        final navState = currentNavStateSignal();
        final isHome = navState.section == AppSection.home;

        final isDesktop =
            Platform.isWindows || Platform.isLinux || Platform.isMacOS;
        final isCustomTitlebar = isDesktop && customTitlebarSignal.value;

        final screenWidth = MediaQuery.sizeOf(context).width;
        // Use the touch layout for all Android form factors, including
        // tablets. A large Android screen must not select the desktop navbar.
        final isNarrow = Platform.isAndroid || screenWidth < 600;
        // Edge-to-edge: Flutter draws behind the Android system navigation
        // bar, so floating UI must sit above it manually. viewPadding (not
        // padding) stays stable when the keyboard opens.
        final systemBottom = MediaQuery.viewPaddingOf(context).bottom;

        final showNavigation =
            !Platform.isAndroid ||
            (!_menuOpen &&
                !showLyricsSignal.value &&
                !canGoBackSignal.value &&
                const {
                  AppSection.home,
                  AppSection.search,
                  AppSection.liked,
                  AppSection.playlists,
                }.contains(navState.section));
        final navOffset = !isNarrow || !showNavigation
            ? 0.0
            : Platform.isAndroid
            ? mobileNavigationHeight(compact: compactNavigationSignal.value) +
                  12
            : 80.0;
        final inSettings =
            Platform.isAndroid && navState.section == AppSection.account;
        final inLyrics =
            Platform.isAndroid &&
            isHome &&
            showLyricsSignal.value &&
            !mobileFullPlayerOpenSignal.value;
        return PopScope(
          canPop: !canGoBackSignal.value && !inSettings && !inLyrics,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop || (_menus.currentState?.canPop() ?? false)) return;
            if (inLyrics) {
              showLyricsSignal.value = false;
            } else if (inSettings) {
              closeMobileSettings();
            } else if (canGoBackSignal.value) {
              goBack();
            }
          },
          child: Scaffold(
            backgroundColor: Colors.transparent,
            resizeToAvoidBottomInset: false,
            body: PageStorage(
              bucket: _bucket,
              child: Stack(
                children: [
                  // 1. Background (shader + blur)
                  if (!Platform.isAndroid || vibeVisibleSignal.value)
                    const Positioned.fill(child: BlurredCoverBackground())
                  else
                    Positioned.fill(
                      child: ColoredBox(
                        color: Theme.of(context).colorScheme.surface,
                      ),
                    ),
                  const Positioned.fill(child: WaveBackground()),

                  // Keep the cover equally dim with lyrics open or closed.
                  Positioned.fill(
                    child: ColoredBox(
                      color: Platform.isAndroid
                          ? Theme.of(context).colorScheme.surface.withValues(
                              alpha: showLyricsSignal.value ? .62 : .9,
                            )
                          : isHome
                          ? Colors.black54
                          : Colors.black.withValues(alpha: 0.6),
                    ),
                  ),

                  Positioned.fill(
                    child: SafeArea(
                      top: !isCustomTitlebar,
                      bottom: false,
                      child: Stack(
                        children: [
                          // 3. Content (set of independent stacks for each tab)
                          Positioned.fill(
                            child: Padding(
                              padding: EdgeInsets.only(
                                top: isCustomTitlebar ? 32.0 : 0,
                              ),
                              child: Stack(
                                children: [
                                  Positioned.fill(
                                    bottom:
                                        Platform.isAndroid && !showNavigation
                                        ? systemBottom
                                        : 0,
                                    child: Platform.isAndroid
                                        ? PlayerInset(
                                            height:
                                                (showNavigation
                                                    ? systemBottom +
                                                          navOffset +
                                                          4
                                                    : 0) +
                                                (trackMetadataSignal().id ==
                                                        null
                                                    ? 0
                                                    : 80),
                                            child: MediaQuery.removePadding(
                                              context: context,
                                              removeBottom: true,
                                              child: NavigatorPopHandler<Object?>(
                                                enabled:
                                                    !mobileFullPlayerOpenSignal
                                                        .value,
                                                onPopWithResult: (result) {
                                                  if (_menus.currentState
                                                          ?.canPop() ??
                                                      false) {
                                                    _menus.currentState!.pop(
                                                      result,
                                                    );
                                                  }
                                                },
                                                child:
                                                    NotificationListener<
                                                      NavigationNotification
                                                    >(
                                                      onNotification: (_) {
                                                        final open =
                                                            _menus.currentState
                                                                ?.canPop() ??
                                                            false;
                                                        if (open != _menuOpen) {
                                                          setState(
                                                            () => _menuOpen =
                                                                open,
                                                          );
                                                        }
                                                        return false;
                                                      },
                                                      child: Navigator(
                                                        key: _menus,
                                                        onGenerateRoute: (_) =>
                                                            PageRouteBuilder<
                                                              void
                                                            >(
                                                              pageBuilder:
                                                                  (_, _, _) =>
                                                                      _pages(),
                                                            ),
                                                      ),
                                                    ),
                                              ),
                                            ),
                                          )
                                        : _pages(),
                                  ),
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    // Floating player sits above the floating
                                    // navbar on narrow layouts, plus the
                                    // Android system navigation inset.
                                    bottom: navOffset + systemBottom,
                                    child: _AnimatedPlayerBar(isHome: isHome),
                                  ),
                                ],
                              ),
                            ),
                          ),

                          // 4. Navigation
                          if (showNavigation)
                            Align(
                              alignment: isNarrow
                                  ? Alignment.bottomCenter
                                  : Alignment.centerLeft,
                              child: ValueListenableBuilder<double>(
                                valueListenable: mobileFullPlayerProgress,
                                builder: (context, progress, child) {
                                  final hiddenAt = progress.clamp(0.0, 1.0);
                                  return IgnorePointer(
                                    ignoring: hiddenAt > 0,
                                    child: Opacity(
                                      opacity: 1 - hiddenAt,
                                      child: Transform.translate(
                                        offset: Offset(0, 120 * hiddenAt),
                                        child: child,
                                      ),
                                    ),
                                  );
                                },
                                child: const FloatingNavBar(),
                              ),
                            ),
                          if (!Platform.isAndroid) _FloatingBackButton(),

                          // 5b. Refresh button (desktop: pull-to-refresh
                          // is not reachable with a mouse, hence a dedicated
                          // button below the back button)
                          const _FloatingRefreshButton(),

                          // 6. Custom Titlebar
                          if (isCustomTitlebar)
                            const Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: SizedBox(
                                height: 32,
                                child: WindowCaption(
                                  brightness: Brightness.dark,
                                  backgroundColor: Colors.transparent,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),

                  Positioned.fill(
                    child: SignalBuilder(
                      builder: (context) {
                        if (!mobileFullPlayerOpenSignal.value) {
                          return const SizedBox.shrink();
                        }
                        final origin = mobileFullPlayerOrigin.value;
                        if (origin == null) return const SizedBox.shrink();
                        return MobileFullPlayer(
                          plateRect: origin.plateRect,
                          coverRect: origin.coverRect,
                          controller: mobileFullPlayerController,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RootBucket extends StatelessWidget {
  final AppSection root;

  const _RootBucket({required this.root});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final activeRoot = currentRootSignal.value;
        final stack = rootStacksSignal.value[root] ?? [NavState(root)];
        final isVisible = activeRoot == root;

        if (root == AppSection.account && !isVisible) {
          return const SizedBox.shrink();
        }

        return TabVisibility(
          isVisible: isVisible,
          child: Offstage(
            offstage: !isVisible,
            child: TickerMode(
              enabled: isVisible,
              child: Platform.isWindows
                  ? _PageReveal(
                      visible: isVisible,
                      child: Stack(children: _buildWindowStack(stack)),
                    )
                  : Stack(children: _buildWindowStack(stack)),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildWindowStack(List<NavState> stack) {
    return stack.asMap().entries.map((entry) {
      final index = entry.key;
      final state = entry.value;
      final isLast = index == stack.length - 1;
      final isHome = state.section == AppSection.home;

      // Keep only the current and previous screens in the tab stack
      final isDeeplyHidden = index < stack.length - 2;

      if (Platform.isWindows) {
        return Offstage(
          key: ValueKey('win_${state.section}_${state.id}_$index'),
          offstage: !isLast,
          child: TickerMode(
            enabled: isLast,
            child: _PageReveal(
              visible: isLast,
              child: IgnorePointer(
                ignoring: !isLast,
                child: _WindowContent(state: state, index: index),
              ),
            ),
          ),
        );
      }

      return Offstage(
        key: ValueKey('win_${state.section}_${state.id}_$index'),
        offstage: isDeeplyHidden,
        child: TickerMode(
          enabled: !isDeeplyHidden,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 500),
            opacity: isLast ? 1.0 : 0.0,
            curve: Curves.easeInOutCubic,
            child: AnimatedSlide(
              duration: const Duration(milliseconds: 500),
              offset: isLast
                  ? Offset.zero
                  : (isHome ? const Offset(0, -0.05) : const Offset(0.03, 0)),
              curve: Curves.easeOutCubic,
              child: AnimatedScale(
                duration: const Duration(milliseconds: 500),
                scale: isLast ? 1.0 : 0.98,
                curve: Curves.easeOutCubic,
                child: IgnorePointer(
                  ignoring: !isLast,
                  child: _WindowContent(state: state, index: index),
                ),
              ),
            ),
          ),
        ),
      );
    }).toList();
  }
}

class _PageReveal extends StatefulWidget {
  final bool visible;
  final Widget child;

  const _PageReveal({required this.visible, required this.child});

  @override
  State<_PageReveal> createState() => _PageRevealState();
}

class _PageRevealState extends State<_PageReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    if (widget.visible) _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) _controller.value = widget.visible ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant _PageReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    if (widget.visible && !_reduceMotion) {
      _controller.forward(from: 0);
    } else {
      _controller.value = widget.visible ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    child: widget.child,
    builder: (context, child) {
      final progress = Curves.easeOutCubic.transform(_controller.value);
      return Opacity(
        opacity: progress,
        child: Transform.translate(
          offset: Offset(0, 18 * (1 - progress)),
          child: child,
        ),
      );
    },
  );
}

class _AnimatedPlayerBar extends StatelessWidget {
  final bool isHome;

  const _AnimatedPlayerBar({required this.isHome});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final showLyrics = showLyricsSignal.value;
        final shouldShowBar = Platform.isAndroid
            ? trackMetadataSignal().id != null
            : !isHome || showLyrics;

        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 600),
          reverseDuration: const Duration(milliseconds: 500),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            final offsetAnimation = Tween<Offset>(
              begin: const Offset(0, 1),
              end: Offset.zero,
            ).animate(animation);
            final opacityAnimation = Platform.isAndroid
                ? Tween<double>(begin: 0, end: 1).animate(
                    CurvedAnimation(
                      parent: animation,
                      curve: const Interval(0, 0.6, curve: Curves.easeIn),
                    ),
                  )
                : animation;
            return SlideTransition(
              position: offsetAnimation,
              child: FadeTransition(opacity: opacityAnimation, child: child),
            );
          },
          child: shouldShowBar
              ? const PlayerBar(key: ValueKey('player_bar_visible'))
              : const SizedBox.shrink(key: ValueKey('player_bar_hidden')),
        );
      },
    );
  }
}

class _WindowContent extends StatelessWidget {
  final NavState state;
  final int index;

  const _WindowContent({required this.state, required this.index});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final isHome = state.section == AppSection.home;
        final showLyrics = showLyricsSignal.value;
        final screenWidth = MediaQuery.sizeOf(context).width;
        final isNarrow = Platform.isAndroid || screenWidth < 600;

        final hasPlayerBar = !isHome || showLyrics;

        double bottomPadding = 0;
        if (!Platform.isAndroid) {
          if (state.section == AppSection.yandexId ||
              state.section == AppSection.account) {
            if (isNarrow) {
              bottomPadding = hasPlayerBar ? 180 : 96;
            } else {
              bottomPadding = hasPlayerBar ? 116 : 0;
            }
            // Keep webview/settings content above the Android system buttons.
            bottomPadding += MediaQuery.viewPaddingOf(context).bottom;
          } else if (isHome && screenWidth < 600) {
            // Home is centered non-scrollable content: its bottom row
            // (wave settings, repeat, quality) must stay above the floating
            // navbar. Navbar top sits at 64 (height) + 12 (gap) +
            // systemBottom above the screen bottom, plus a small gap.
            final navbarVisible = !(Platform.isAndroid && showLyrics);
            if (navbarVisible) {
              bottomPadding = 88 + MediaQuery.viewPaddingOf(context).bottom;
            }
          }
        }
        final key = state.section == AppSection.account
            ? ValueKey('account_$index')
            : PageStorageKey('scroll_${state.section}_${state.id}_$index');

        final child = KeyedSubtree(
          key: key,
          child: _mapSectionToWidget(context, state),
        );

        final symmetricMargins = switch (state.section) {
          AppSection.playlist ||
          AppSection.album ||
          AppSection.artist ||
          AppSection.liked ||
          AppSection.playlists ||
          AppSection.search ||
          AppSection.account ||
          AppSection.yandexId => true,
          _ => false,
        };
        return Padding(
          padding: EdgeInsets.only(
            top:
                Platform.isAndroid &&
                    index > 0 &&
                    !{
                      AppSection.album,
                      AppSection.artist,
                      AppSection.playlist,
                    }.contains(state.section)
                ? 64
                : 0,
            left: (isHome || isNarrow) ? 0 : 96,
            right: !isNarrow && symmetricMargins ? 96 : 0,
            bottom: bottomPadding,
          ),
          child: child,
        );
      },
    );
  }

  Widget _mapSectionToWidget(BuildContext context, NavState state) {
    switch (state.section) {
      case AppSection.home:
        return const HomeView();
      case AppSection.search:
        return const SearchView();
      case AppSection.liked:
      case AppSection.playlists:
        return const LibraryView();
      case AppSection.album:
        return AlbumView(albumId: state.id);
      case AppSection.artist:
        return ArtistView(artistId: state.id);
      case AppSection.playlist:
        final parts = state.id?.split(':') ?? [];
        return PlaylistView(
          uid: parts.isNotEmpty ? parts[0] : null,
          kind: parts.length > 1 ? parts[1] : null,
        );
      case AppSection.wave:
        return Center(
          child: Text(
            'Волна',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        );
      case AppSection.account:
        return const SettingsView();
      case AppSection.yandexId:
        return Padding(
          padding: EdgeInsets.only(bottom: context.playerInset),
          child: const YandexIdView(),
        );
    }
  }
}

class _FloatingBackButton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        if (!canGoBackSignal.value) return const SizedBox.shrink();
        if (Platform.isAndroid) {
          return const Positioned(
            top: 8,
            left: 16,
            child: MobileBackButton(onPressed: goBack),
          );
        }

        final windowSize = MediaQuery.sizeOf(context);
        final compact = windowSize.width <= 900 || windowSize.height <= 700;
        return Positioned(
          top: Platform.isAndroid
              ? 0
              : compact
              ? 76
              : 136,
          left: Platform.isAndroid
              ? 12
              : compact
              ? 84
              : 20,
          child: IconButton(
            onPressed: goBack,
            style: IconButton.styleFrom(
              fixedSize: Platform.isAndroid
                  ? const Size.square(48)
                  : const Size(56, 56),
              backgroundColor: Color.lerp(
                Theme.of(context).colorScheme.surfaceContainerHighest,
                Colors.black,
                0.4,
              )!.withValues(alpha: 0.88),
              hoverColor: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.1),
              padding: const EdgeInsets.all(12),
              side: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.1),
              ),
            ),
            icon: Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              size: 24,
            ),
          ),
        );
      },
    );
  }
}

class _FloatingRefreshButton extends StatefulWidget {
  const _FloatingRefreshButton();

  @override
  State<_FloatingRefreshButton> createState() => _FloatingRefreshButtonState();
}

class _FloatingRefreshButtonState extends State<_FloatingRefreshButton> {
  static const Set<AppSection> _refreshable = {
    AppSection.liked,
    AppSection.playlists,
    AppSection.album,
    AppSection.artist,
    AppSection.playlist,
    AppSection.search,
  };

  bool _spinning = false;

  Future<void> _onRefresh() async {
    if (_spinning) return;
    setState(() => _spinning = true);
    try {
      requestGlobalRefresh();
      // Minimum spinner time: the views themselves show
      // their own loading indicators.
      await Future<void>.delayed(const Duration(milliseconds: 1000));
    } finally {
      if (mounted) setState(() => _spinning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Mobile has pull-to-refresh, so the button is not needed there.
    if (Platform.isAndroid) return const SizedBox.shrink();
    return SignalBuilder(
      builder: (context) {
        if (!_refreshable.contains(currentNavStateSignal.value.section)) {
          return const SizedBox.shrink();
        }
        // Align with the top of page content.
        const top = 72.0;
        return Positioned(
          top: top,
          left: 20,
          child: IconButton(
            onPressed: _spinning ? null : _onRefresh,
            tooltip: 'Обновить',
            style: IconButton.styleFrom(
              fixedSize: const Size(56, 56),
              backgroundColor: Color.lerp(
                Theme.of(context).colorScheme.surfaceContainerHighest,
                Colors.black,
                0.4,
              )!.withValues(alpha: 0.88),
              hoverColor: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.1),
              padding: const EdgeInsets.all(12),
              side: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.1),
              ),
            ),
            icon: _spinning
                ? M3ECircularWavyProgressIndicator(
                    size: 24,
                    strokeWidth: 2.5,
                    color: Theme.of(context).colorScheme.primary,
                  )
                : Icon(
                    Icons.refresh_rounded,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    size: 24,
                  ),
          ),
        );
      },
    );
  }
}
