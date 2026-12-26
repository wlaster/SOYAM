import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/notification_provider.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/widgets/app_context_menu.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/download_menu.dart';
import 'package:yayma/src/features/core/views/widgets/horizontal_scroll_fade.dart';
import 'package:yayma/src/features/core/views/widgets/media_card.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/core/views/widgets/search_field_icon.dart';
import 'package:yayma/src/features/core/views/widgets/smooth_scroll.dart';
import 'package:yayma/src/features/core/views/widgets/tab_visibility.dart';
import 'package:yayma/src/features/core/views/widgets/track_list.dart';
import 'package:yayma/src/features/core/views/widgets/track_tile.dart';
import 'package:yayma/src/features/library/providers/library_provider.dart';
import 'package:yayma/src/features/library/views/local_music_tab.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/models.dart';

class LibraryView extends StatefulWidget {
  const LibraryView({super.key});

  @override
  State<LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends State<LibraryView>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final bool _desktop =
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  int get _dislikesIndex => _desktop ? 5 : 4;
  final _localKey = GlobalKey<LocalMusicTabState>();
  final TextEditingController _searchController = TextEditingController();
  late AppSection _root;
  bool _refreshBusy = false;
  EffectCleanup? _refreshSub;
  EffectCleanup? _dislikeSub;
  var _lastRefreshSeen = 0;

  Future<void> _refreshCurrentTab() async {
    if (_refreshBusy) return;
    _refreshBusy = true;
    try {
      switch (_tabController.index) {
        case 0:
          final query = librarySearchQuerySignal.value;
          await refreshLikedTracks(
            query: query.isEmpty ? null : query,
            force: true,
          );
          // refreshLikedTracks only subscribes to the stream, so wait for
          // the actual load to finish (huge libraries stream for a while).
          for (var i = 0; i < 300; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            if (!isLibraryLoadingSignal.value) break;
          }
        case 1:
          await refreshPlaylists();
        case 2:
          await refreshLikedAlbums();
        case 3:
          await refreshLikedArtists();
        case 4 when _desktop:
          await _localKey.currentState?.reload();
        case 4 || 5:
          await refreshDislikedTracks();
      }
    } finally {
      _refreshBusy = false;
    }
  }

  @override
  void initState() {
    super.initState();
    final currentSection = navStackSignal.value.last.section;
    final initialIndex = currentSection == AppSection.playlists ? 1 : 0;
    _root = currentRootSignal.value;
    _tabController = TabController(
      length: _dislikesIndex + 1,
      vsync: this,
      initialIndex: initialIndex,
    );
    _searchController.text = librarySearchQuerySignal.value;
    _tabController.addListener(() {
      if (_tabController.index == _dislikesIndex &&
          !_tabController.indexIsChanging) {
        unawaited(refreshDislikedTracks());
      }
      if (mounted) setState(() {});
    });
    _searchController.addListener(() {
      if (mounted) setState(() {});
    });
    unawaited(
      refreshLikedTracks(
        query: _searchController.text.isEmpty ? null : _searchController.text,
      ),
    );
    unawaited(refreshPlaylists());
    unawaited(refreshLikedAlbums());
    unawaited(refreshLikedArtists());
    var lastTrack = playerStateSignal.peek()?.currentTrack;
    _dislikeSub = playerStateSignal.subscribe((state) {
      final track = state?.currentTrack;
      final changed =
          track?.id != lastTrack?.id ||
          track?.isDisliked != lastTrack?.isDisliked;
      lastTrack = track;
      if (changed && _tabController.index == _dislikesIndex) {
        unawaited(refreshDislikedTracks());
      }
    });
    _lastRefreshSeen = refreshRequestSignal.peek();
    _refreshSub = refreshRequestSignal.subscribe((count) {
      if (count == _lastRefreshSeen) return;
      _lastRefreshSeen = count;
      if (currentRootSignal.peek() != _root) return;
      final nav = currentNavStateSignal.peek();
      if (nav.section == AppSection.liked ||
          nav.section == AppSection.playlists) {
        unawaited(_refreshCurrentTab());
      }
    });
  }

  @override
  void dispose() {
    _refreshSub?.call();
    _dislikeSub?.call();
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _showCreatePlaylistDialog(BuildContext context) {
    final controller = TextEditingController();
    var isPublic = false;

    unawaited(
      showDialog<void>(
        useRootNavigator: false,
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setState) {
            final cs = Theme.of(context).colorScheme;
            return AppDialog(
              title: 'Новый плейлист',
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: controller,
                    style: TextStyle(color: cs.onSurface),
                    decoration: InputDecoration(
                      hintText: 'Название',
                      hintStyle: TextStyle(
                        color: cs.onSurface.withValues(alpha: 0.24),
                      ),
                      filled: true,
                      fillColor: cs.onSurface.withValues(alpha: 0.05),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SwitchListTile(
                    title: Text(
                      'Публичный',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                    value: isPublic,
                    onChanged: (val) => setState(() => isPublic = val),
                  ),
                ],
              ),
              actions: [
                AppDialog.cancelButton(context),
                ElevatedButton(
                  onPressed: () async {
                    if (controller.text.isNotEmpty) {
                      final success = await createPlaylistAction(
                        controller.text,
                        isPublic: isPublic,
                      );
                      if (!context.mounted) return;
                      Navigator.pop(context);
                      if (!success) {
                        showAppError('Ошибка при создании плейлиста');
                      } else {
                        showAppSuccess('Плейлист "${controller.text}" создан');
                      }
                    }
                  },
                  child: const Text('Создать'),
                ),
              ],
            );
          },
        ),
      ).whenComplete(controller.dispose),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 600;

    return ScrollHeader(
      header: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: Platform.isAndroid
                ? const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    8,
                    AppSpacing.md - 4,
                    8,
                  )
                : EdgeInsets.fromLTRB(
                    isNarrow ? 20 : 40,
                    isNarrow ? 16 : 40,
                    isNarrow ? 20 : 40,
                    isNarrow ? 8 : 24,
                  ),
            child: Row(
              children: [
                const Expanded(child: CommonPageTitle(title: 'Библиотека')),
                if (Platform.isAndroid) const MobileSettingsButton(),
              ],
            ),
          ),
          HorizontalScrollFade(
            child: TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              padding: EdgeInsets.symmetric(
                horizontal: Platform.isAndroid
                    ? AppSpacing.md
                    : isNarrow
                    ? 20
                    : 40,
              ),
              indicatorSize: Platform.isAndroid
                  ? TabBarIndicatorSize.tab
                  : null,
              indicator: Platform.isAndroid
                  ? BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: BorderRadius.circular(28),
                    )
                  : UnderlineTabIndicator(
                      borderRadius: BorderRadius.circular(4),
                      borderSide: BorderSide(
                        width: 3,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
              splashBorderRadius: BorderRadius.circular(12),
              labelStyle: Theme.of(context).textTheme.titleSmall,
              unselectedLabelStyle: Theme.of(context).textTheme.titleSmall,
              labelColor: Platform.isAndroid
                  ? Theme.of(context).colorScheme.onPrimary
                  : Theme.of(context).colorScheme.onSurface,
              unselectedLabelColor: Theme.of(
                context,
              ).colorScheme.onSurfaceVariant,
              dividerColor: Colors.transparent,
              tabs: [
                Tab(text: Platform.isAndroid ? 'Треки' : 'Любимые треки'),
                const Tab(text: 'Плейлисты'),
                Tab(text: Platform.isAndroid ? 'Альбомы' : 'Любимые альбомы'),
                Tab(
                  text: Platform.isAndroid
                      ? 'Исполнители'
                      : 'Любимые исполнители',
                ),
                if (_desktop) const Tab(text: 'Локальные файлы'),
                const Tab(text: 'Дизлайки'),
              ],
            ),
          ),
        ],
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _LikedTracksTab(searchController: _searchController),
          _PlaylistsTab(onCreate: () => _showCreatePlaylistDialog(context)),
          const _LikedAlbumsTab(),
          const _LikedArtistsTab(),
          if (_desktop) LocalMusicTab(key: _localKey),
          const _DislikedTracksTab(),
        ],
      ),
    );
  }
}

class _LikedTracksTab extends StatefulWidget {
  final TextEditingController searchController;
  const _LikedTracksTab({required this.searchController});

  @override
  State<_LikedTracksTab> createState() => _LikedTracksTabState();
}

class _LikedTracksTabState extends State<_LikedTracksTab> {
  static const _bulkDownloadConfirmThreshold = 20;
  static String _estimateDownloadSize(List<SimpleTrackDto> tracks) {
    var totalMs = 0;
    for (final t in tracks) {
      totalMs += t.durationMs;
    }
    final bytes = totalMs ~/ 1000 * 20000;
    if (bytes >= 1073741824) {
      return '${(bytes / 1073741824).toStringAsFixed(1)} ГБ';
    }
    return '${(bytes / 1048576).toStringAsFixed(0)} МБ';
  }

  Future<bool> _confirmBulkDownload(
    BuildContext context,
    List<SimpleTrackDto> tracks,
  ) async {
    final result = await showDialog<bool>(
      useRootNavigator: false,
      context: context,
      builder: (context) {
        final cs = Theme.of(context).colorScheme;
        return AppDialog(
          title: 'Скачать ${tracks.length} треков?',
          content: Text(
            'Примерный размер — ${_estimateDownloadSize(tracks)}.',
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
          actions: [
            AppDialog.cancelButton(context),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Скачать'),
            ),
          ],
        );
      },
    );
    return result ?? false;
  }

  Future<void> _downloadLikedTracks(
    BuildContext context,
    List<SimpleTrackDto> tracks,
    DownloadMode mode,
  ) async {
    if (tracks.length > _bulkDownloadConfirmThreshold) {
      final confirmed = await _confirmBulkDownload(context, tracks);
      if (!mounted || !confirmed) return;
    }
    showAppSuccess('Скачивание ${tracks.length} треков началось...');
    try {
      final paths = await downloadLikedTracksAction(
        tracks,
        toCache: mode == DownloadMode.cache,
      );
      if (!mounted) return;
      showAppSuccess(
        mode == DownloadMode.cache
            ? '\u041b\u044e\u0431\u0438\u043c\u044b\u0435 \u0442\u0440\u0435\u043a\u0438 \u0441\u043e\u0445\u0440\u0430\u043d\u0435\u043d\u044b \u0432 \u043a\u044d\u0448'
            : '\u0421\u043e\u0445\u0440\u0430\u043d\u0435\u043d\u043e \u0444\u0430\u0439\u043b\u043e\u0432: ${paths.length}',
      );
    } on Object catch (e) {
      if (!mounted) return;
      showAppError('Ошибка при скачивании: $e');
    }
  }

  Future<void> _deleteAllLikedTracks(List<SimpleTrackDto> tracks) async {
    try {
      final deleted = await deleteAllLikedTracksAction(tracks);
      if (!mounted) return;
      if (deleted > 0) {
        showAppSuccess('Удалено треков: $deleted');
      }
    } on Object catch (e) {
      if (!mounted) return;
      showAppError('Ошибка при удалении: $e');
    }
  }

  void _showDeleteAllConfirmation(
    BuildContext context,
    List<SimpleTrackDto> tracks,
  ) {
    unawaited(
      showDialog<void>(
        useRootNavigator: false,
        context: context,
        builder: (context) {
          final cs = Theme.of(context).colorScheme;
          return AppDialog(
            title: 'Удалить всё?',
            content: Text(
              'Вы действительно хотите удалить все скачанные любимые треки?',
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
            actions: [
              AppDialog.cancelButton(context),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: cs.error,
                  foregroundColor: cs.onError,
                ),
                onPressed: () {
                  Navigator.pop(context);
                  unawaited(_deleteAllLikedTracks(tracks));
                },
                child: const Text('Удалить'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _handleRefresh() async {
    final query = librarySearchQuerySignal.value;
    await refreshLikedTracks(query: query.isEmpty ? null : query, force: true);
    // refreshLikedTracks only subscribes to the stream, so wait for
    // the actual load to finish to keep the spinner visible (huge
    // libraries stream for a while).
    for (var i = 0; i < 300; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!isLibraryLoadingSignal.value) break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 600;

    final body = SignalBuilder(
      builder: (context) {
        final cs = Theme.of(context).colorScheme;
        // No subscriptions while the tab is hidden.
        final tracks = visibleSignal(context, likedTracksSignal);
        final query = visibleSignal(context, librarySearchQuerySignal);
        final isLoading = visibleSignal(context, isLibraryLoadingSignal);
        final loaded = visibleSignal(context, likedTracksLoadedSignal);
        final expected = visibleSignal(context, likedTracksExpectedSignal);
        final downloadedTracks = visibleSignal(context, downloadedTracksSignal);
        final allDownloaded =
            tracks.isNotEmpty &&
            tracks.every((track) => downloadedTracks.contains(track.id));
        final downloadActionsWidth = allDownloaded ? 112.0 : 48.0;
        const trackContentPadding = EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 8,
        );

        return ScrollHeader(
          fadeBodyOnScroll: true,
          header: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  Platform.isAndroid
                      ? AppSpacing.md
                      : isNarrow
                      ? 20
                      : 40,
                  8,
                  Platform.isAndroid
                      ? AppSpacing.md
                      : isNarrow
                      ? 20
                      : 40,
                  16,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: widget.searchController,
                        onChanged: setLibrarySearchQuery,
                        style: TextStyle(color: cs.onSurface, fontSize: 16),
                        decoration: InputDecoration(
                          constraints: const BoxConstraints(
                            minHeight: 48,
                            maxHeight: 48,
                          ),
                          hintText: 'Поиск в треках',
                          hintStyle: TextStyle(
                            color: cs.onSurface.withValues(alpha: 0.24),
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 56,
                          ),
                          suffixIconConstraints: const BoxConstraints(
                            minWidth: 56,
                          ),
                          prefixIcon: context.isDesktop
                              ? SearchFieldIcon(
                                  coverInset:
                                      trackContentPadding.left +
                                      DesktopTrackLayout.leadingInset,
                                  size: 20,
                                  color: cs.onSurface.withValues(alpha: 0.38),
                                )
                              : Icon(
                                  Icons.search,
                                  color: cs.onSurface.withValues(alpha: 0.38),
                                  size: 20,
                                ),
                          suffixIcon: widget.searchController.text.isNotEmpty
                              ? IconButton(
                                  icon: Icon(
                                    Icons.clear,
                                    color: cs.onSurface.withValues(alpha: 0.38),
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    widget.searchController.clear();
                                    setLibrarySearchQuery('');
                                  },
                                )
                              : null,
                          filled: true,
                          fillColor: cs.onSurface.withValues(alpha: 0.05),
                          isDense: false,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(999),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: downloadActionsWidth,
                      height: 48,
                      child: SignalBuilder(
                        builder: (context) {
                          // No subscriptions while the tab is hidden.
                          final isDownloading = visibleSignal(
                            context,
                            isDownloadingAllLikedTracksSignal,
                          );
                          final downloadedTracks = visibleSignal(
                            context,
                            downloadedTracksSignal,
                          );
                          final allDownloaded =
                              tracks.isNotEmpty &&
                              tracks.every(
                                (t) => downloadedTracks.contains(t.id),
                              );

                          if (allDownloaded) {
                            return _LikedTracksCompletedActions(
                              onSelected: (mode) => unawaited(
                                _downloadLikedTracks(context, tracks, mode),
                              ),
                              onPressed: () =>
                                  _showDeleteAllConfirmation(context, tracks),
                              icon: const Icon(Icons.delete_sweep_rounded),
                              tooltip: 'Удалить всё из кэша',
                              style: IconButton.styleFrom(
                                fixedSize: const Size(48, 48),
                                padding: EdgeInsets.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                backgroundColor: cs.onSurface.withValues(
                                  alpha: 0.05,
                                ),
                                foregroundColor: cs.error,
                              ),
                            );
                          }

                          return _LikedTracksDownloadButton(
                            onSelected: (mode) => unawaited(
                              _downloadLikedTracks(context, tracks, mode),
                            ),
                            onPressed: isDownloading || tracks.isEmpty
                                ? null
                                : () {},
                            icon: isDownloading
                                ? const M3ECircularWavyProgressIndicator(
                                    strokeWidth: 2,
                                    size: 20,
                                  )
                                : const Icon(Icons.download_rounded),
                            tooltip: 'Скачать всё',
                            style: IconButton.styleFrom(
                              fixedSize: const Size(48, 48),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                              backgroundColor: cs.onSurface.withValues(
                                alpha: 0.05,
                              ),
                              foregroundColor: Theme.of(
                                context,
                              ).colorScheme.primary,
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),

              if (isLoading && tracks.isNotEmpty)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    Platform.isAndroid
                        ? AppSpacing.md
                        : isNarrow
                        ? 20
                        : 40,
                    0,
                    Platform.isAndroid
                        ? AppSpacing.md
                        : isNarrow
                        ? 20
                        : 40,
                    8,
                  ),
                  child: Text(
                    'Загрузка… $loaded${expected > 0 ? ' / $expected' : ''}',
                    style: TextStyle(
                      color: cs.onSurface.withValues(alpha: 0.38),
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
          body: Builder(
            builder: (context) => AppRefreshIndicator(
              onRefresh: _handleRefresh,
              child: tracks.isEmpty
                  ? CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Text(
                              isLoading
                                  ? 'Загрузка… $loaded${expected > 0 ? ' / $expected' : ''}'
                                  : query.isEmpty
                                  ? 'Нет любимых треков'
                                  : 'Ничего не найдено',
                              style: TextStyle(
                                color: cs.onSurface.withValues(alpha: 0.38),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : AppTrackList.builder(
                      mobileInset: AppSpacing.md,
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: tracks.length,
                      addAutomaticKeepAlives: false,
                      cacheExtent: 500,
                      listPadding: EdgeInsets.only(
                        top: context.headerInset,
                        bottom: Platform.isAndroid
                            ? context.playerInset + 8
                            : 140,
                      ),
                      margin: EdgeInsets.symmetric(
                        horizontal: isNarrow ? 20 : 40,
                      ),
                      padding: EdgeInsets.only(
                        top: 3,
                        bottom: 3,
                        right: Platform.isAndroid
                            ? 0
                            : downloadActionsWidth + 12,
                      ),
                      itemBuilder: (context, index) {
                        final track = tracks[index];
                        return CommonTrackTile(
                          trackId: track.id,
                          isDisliked: track.isDisliked,
                          isExplicit: track.isExplicit,
                          title: track.title,
                          version: track.version,
                          artists: track.artists,
                          albumId: track.albumId,
                          contentPadding: trackContentPadding,
                          artistFontSize: isNarrow ? 14 : 16,
                          leading: AppCover(
                            coverUrl: track.coverUrl,
                            size: isNarrow ? 52 : 72,
                          ),
                          durationMs: track.durationMs,
                          isLiked: track.isLiked,
                          onTap: () => unawaited(
                            PlaybackController.playTrackList(
                              tracks,
                              track.id,
                              collectionKey: 'liked',
                            ),
                          ),
                          onTitleTap: () {
                            if (track.albumId != null) {
                              openTrackAlbum(track.albumId, track.id);
                            }
                          },
                        );
                      },
                    ),
            ),
          ),
        );
      },
    );
    return SmoothScroll(child: body);
  }
}

class _LikedTracksCompletedActions extends StatelessWidget {
  final VoidCallback? onPressed;
  final Widget icon;
  final String tooltip;
  final ButtonStyle? style;
  final void Function(DownloadMode mode) onSelected;

  const _LikedTracksCompletedActions({
    required this.onPressed,
    required this.icon,
    required this.tooltip,
    required this.style,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed: onPressed,
          icon: icon,
          tooltip: tooltip,
          style: style,
        ),
        DownloadTargetMenu(
          compact: true,
          isLoading: false,
          onSelected: onSelected,
        ),
      ],
    );
  }
}

class _LikedTracksDownloadButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final Widget icon;
  final String tooltip;
  final ButtonStyle? style;
  final void Function(DownloadMode mode) onSelected;

  const _LikedTracksDownloadButton({
    required this.onPressed,
    required this.icon,
    required this.tooltip,
    required this.style,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final isEnabled = onPressed != null;
    return IgnorePointer(
      ignoring: !isEnabled,
      child: AppContextMenu<DownloadMode>(
        sheetTitle: 'Скачать всё',
        sheetDescription: 'Выберите, куда сохранить треки из библиотеки.',
        items: const [
          AppContextMenuItem(
            value: DownloadMode.cache,
            label: 'В кэш приложения',
            icon: Icons.offline_bolt_rounded,
          ),
          AppContextMenuItem(
            value: DownloadMode.files,
            label: 'В отдельные файлы',
            icon: Icons.file_download_rounded,
          ),
          /*
          AppContextMenuItem(
            value: DownloadMode.cache,
            label: 'Р’ РєСЌС€ РїСЂРёР»РѕР¶РµРЅРёСЏ',
            icon: Icons.offline_bolt_rounded,
          ),
          AppContextMenuItem(
            value: DownloadMode.files,
            label: 'Р’ РѕС‚РґРµР»СЊРЅС‹Рµ С„Р°Р№Р»С‹',
            icon: Icons.file_download_rounded,
          ),
          */
        ],
        onSelected: onSelected,
        triggerBuilder: (toggle) => IconButton(
          onPressed: isEnabled ? toggle : null,
          icon: icon,
          tooltip: tooltip,
          style: style?.copyWith(
            overlayColor: WidgetStateProperty.resolveWith(
              (states) =>
                  states.contains(WidgetState.hovered) ||
                      states.contains(WidgetState.pressed)
                  ? Theme.of(
                      context,
                    ).colorScheme.primary.withValues(alpha: 0.16)
                  : Colors.transparent,
            ),
          ),
        ),
        child: IgnorePointer(
          child: IconButton(
            onPressed: onPressed,
            icon: icon,
            tooltip: tooltip,
            style: style,
          ),
        ),
      ),
    );
  }
}

class _PlaylistsTab extends StatelessWidget {
  final VoidCallback onCreate;
  const _PlaylistsTab({required this.onCreate});

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 600;

    final body = SignalBuilder(
      builder: (context) {
        // No subscription while the tab is hidden.
        final playlists = visibleSignal(context, playlistsSignal);

        return AppRefreshIndicator(
          onRefresh: refreshPlaylists,
          child: GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            addAutomaticKeepAlives: false,
            scrollCacheExtent: const ScrollCacheExtent.pixels(500),
            padding: EdgeInsets.fromLTRB(
              Platform.isAndroid
                  ? AppSpacing.md
                  : isNarrow
                  ? 20
                  : 40,
              Platform.isAndroid
                  ? context.headerInset + AppSpacing.md
                  : isNarrow
                  ? 20
                  : 40,
              Platform.isAndroid
                  ? AppSpacing.md
                  : isNarrow
                  ? 20
                  : 40,
              Platform.isAndroid ? context.playerInset + 8 : 140,
            ),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: isNarrow ? 180 : 200,
              mainAxisSpacing: isNarrow ? 16 : 24,
              crossAxisSpacing: isNarrow ? 16 : 24,
              childAspectRatio: isNarrow ? 0.7 : 0.75,
            ),
            itemCount: playlists.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                final tileRadius = BorderRadius.circular(AppRadius.md);
                return Column(
                  children: [
                    AspectRatio(
                      aspectRatio: 1,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: tileRadius,
                          boxShadow: context.isDesktop ? appCoverShadows : null,
                        ),
                        child: Material(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHigh
                              .withValues(alpha: 0.6),
                          borderRadius: tileRadius,
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: onCreate,
                            child: Center(
                              child: Icon(
                                Icons.add_rounded,
                                size: 48,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Создать плейлист',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ],
                );
              }
              final playlist = playlists[index - 1];
              return _PlaylistCard(playlist: playlist);
            },
          ),
        );
      },
    );
    return SmoothScroll(child: body);
  }
}

class _LikedAlbumsTab extends StatelessWidget {
  const _LikedAlbumsTab();

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 600;

    final body = SignalBuilder(
      builder: (context) {
        // No subscription while the tab is hidden.
        final albums = visibleSignal(context, likedAlbumsSignal);

        if (albums.isEmpty) {
          return AppRefreshIndicator(
            onRefresh: refreshLikedAlbums,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Text(
                      'Нет любимых альбомов',
                      style: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.38),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        if (Platform.isAndroid) {
          return AppRefreshIndicator(
            onRefresh: refreshLikedAlbums,
            child: _CollectionGrid(
              artists: false,
              count: albums.length,
              item: (i) {
                final a = albums[i];
                return (
                  name: a.title,
                  cover: a.coverUrl,
                  detail: a.artists.map((x) => x.name).join(', '),
                  onTap: () => navigateTo(AppSection.album, a.id),
                  remove: null,
                );
              },
            ),
          );
        }
        return AppRefreshIndicator(
          onRefresh: refreshLikedAlbums,
          child: GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            addAutomaticKeepAlives: false,
            scrollCacheExtent: const ScrollCacheExtent.pixels(500),
            padding: EdgeInsets.fromLTRB(
              isNarrow ? 12 : 32,
              isNarrow ? 12 : 24,
              isNarrow ? 12 : 32,
              Platform.isAndroid ? context.playerInset + 8 : 140,
            ),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: isNarrow ? 160 : 200,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 0.75,
            ),
            itemCount: albums.length,
            itemBuilder: (context, index) {
              final album = albums[index];
              return CommonMediaCard(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                title: album.title,
                artists: album.artists,
                coverUrl: album.coverUrl,
                onTap: () => navigateTo(AppSection.album, album.id),
              );
            },
          ),
        );
      },
    );
    return SmoothScroll(child: body);
  }
}

class _LikedArtistsTab extends StatelessWidget {
  const _LikedArtistsTab();

  static Future<void> _removeLikedArtist(
    BuildContext context,
    String artistId,
  ) async {
    final success = await removeLikedArtistAction(artistId);
    if (!context.mounted) return;
    if (success) {
      likedArtistsSignal.value = likedArtistsSignal.value
          .where((a) => a.id != artistId)
          .toList();
      showAppSuccess('Исполнитель удалён из любимых');
    } else {
      showAppError('Ошибка при обновлении любимых исполнителей');
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 600;

    final body = SignalBuilder(
      builder: (context) {
        // No subscription while the tab is hidden.
        final artists = visibleSignal(context, likedArtistsSignal);

        if (artists.isEmpty) {
          return AppRefreshIndicator(
            onRefresh: refreshLikedArtists,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Text(
                      'Нет любимых исполнителей',
                      style: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.38),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        if (Platform.isAndroid) {
          return AppRefreshIndicator(
            onRefresh: refreshLikedArtists,
            child: _CollectionGrid(
              artists: true,
              count: artists.length,
              item: (i) {
                final a = artists[i];
                return (
                  name: a.name,
                  cover: a.coverUrl,
                  detail: null,
                  onTap: () => navigateTo(AppSection.artist, a.id),
                  remove: () => unawaited(_removeLikedArtist(context, a.id)),
                );
              },
            ),
          );
        }
        var titleHeight = 0.0;
        for (final artist in artists) {
          final painter = TextPainter(
            text: TextSpan(
              text: artist.name,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontFamily: 'Google Sans',
                fontSize: 15,
                fontWeight: FontWeight.bold,
              ),
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout(maxWidth: 124);
          if (painter.height > titleHeight) titleHeight = painter.height;
          painter.dispose();
        }
        return AppRefreshIndicator(
          onRefresh: refreshLikedArtists,
          child: GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            addAutomaticKeepAlives: false,
            scrollCacheExtent: const ScrollCacheExtent.pixels(500),
            padding: EdgeInsets.fromLTRB(
              isNarrow ? 12 : 32,
              isNarrow ? 12 : 24,
              isNarrow ? 12 : 32,
              Platform.isAndroid ? context.playerInset + 8 : 140,
            ),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: isNarrow ? 160 : 180,
              mainAxisSpacing: 16,
              crossAxisSpacing: 8,
              mainAxisExtent: 192 + titleHeight,
            ),
            itemCount: artists.length,
            itemBuilder: (context, index) {
              final artist = artists[index];
              return Stack(
                children: [
                  CommonMediaCard(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                    title: artist.name,
                    titleMaxLines: null,
                    subtitle: formatArtistCardSubtitle(
                      monthlyListeners: artist.monthlyListeners,
                      likesCount: artist.likesCount,
                    ),
                    coverUrl: artist.coverUrl,
                    isCircle: true,
                    size: 140,
                    onTap: () => navigateTo(AppSection.artist, artist.id),
                  ),
                  Positioned(
                    top: 4,
                    right: 4,
                    child: IconButton(
                      onPressed: () =>
                          unawaited(_removeLikedArtist(context, artist.id)),
                      tooltip: 'Убрать из любимых',
                      icon: const Icon(Icons.favorite_rounded, size: 18),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(36, 36),
                        iconSize: 18,
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.surface.withValues(alpha: 0.85),
                        foregroundColor: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
    return SmoothScroll(child: body);
  }
}

class _PlaylistCard extends StatefulWidget {
  final SimplePlaylistDto playlist;
  const _PlaylistCard({required this.playlist});

  @override
  State<_PlaylistCard> createState() => _PlaylistCardState();
}

class _PlaylistCardState extends State<_PlaylistCard> {
  final ValueNotifier<bool> _isHovered = ValueNotifier(false);

  @override
  void dispose() {
    _isHovered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playlist = widget.playlist;

    return MouseRegion(
      onEnter: (_) => _isHovered.value = true,
      onExit: (_) => _isHovered.value = false,
      child: ValueListenableBuilder<bool>(
        valueListenable: _isHovered,
        builder: (context, hovered, _) {
          return GestureDetector(
            onTap: () => navigateTo(
              AppSection.playlist,
              '${playlist.uid}:${playlist.kind}',
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    children: [
                      AppCover(
                        coverUrl: playlist.coverUrl,
                        size: 200,
                        borderRadius: AppRadius.md,
                      ),
                      if (hovered)
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black45,
                              borderRadius: BorderRadius.circular(AppRadius.md),
                            ),
                            child: Center(
                              child: IconButton(
                                iconSize: 48,
                                icon: Icon(
                                  Icons.play_circle_filled_rounded,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                                onPressed: () => unawaited(
                                  PlaybackController.playPlaylist(
                                    playlist.uid.toString(),
                                    playlist.kind,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  playlist.title,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (!context.isDesktop) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${playlist.trackCount} треков',
                    style: TextStyle(
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.38),
                      fontSize: 13,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _DislikedTracksTab extends StatelessWidget {
  const _DislikedTracksTab();

  @override
  Widget build(BuildContext context) => SignalBuilder(
    builder: (context) {
      final tracks = dislikedTracksSignal.value;
      if (dislikedTracksLoadingSignal.value && tracks.isEmpty) {
        return const Center(child: CircularProgressIndicator());
      }
      if (dislikedTracksErrorSignal.value && tracks.isEmpty) {
        return const Center(
          child: TextButton(
            onPressed: refreshDislikedTracks,
            child: Text('Не удалось загрузить дизлайки. Повторить'),
          ),
        );
      }
      if (tracks.isEmpty) {
        return const Center(child: Text('Нет треков с дизлайком'));
      }
      return ListView.separated(
        separatorBuilder: (_, _) =>
            SizedBox(height: Platform.isAndroid ? MobileTrackLayout.gap : 0),
        padding: Platform.isAndroid
            ? EdgeInsets.fromLTRB(
                AppSpacing.md,
                context.headerInset + 12,
                AppSpacing.md,
                context.playerInset + 8,
              )
            : EdgeInsets.fromLTRB(
                context.horizontalPadding,
                16,
                context.horizontalPadding,
                140,
              ),
        itemCount: tracks.length,
        itemBuilder: (context, index) {
          final track = tracks[index];
          return CommonTrackTile(
            trackId: track.id,
            isDisliked: track.isDisliked,
            isExplicit: track.isExplicit,
            title: track.title,
            version: track.version,
            artists: track.artists,
            albumId: track.albumId,
            leading: AppCover(coverUrl: track.coverUrl),
            durationMs: track.durationMs,
            isLiked: track.isLiked,
            onTitleTap: track.albumId == null
                ? null
                : () => openTrackAlbum(track.albumId, track.id),
            trailing: IconButton(
              tooltip: 'Снять дизлайк',
              icon: const Icon(Icons.heart_broken_rounded),
              onPressed: () async {
                await PlaybackController.toggleDislike(trackId: track.id);
              },
            ),
            onTap: () =>
                unawaited(PlaybackController.playTrackList(tracks, track.id)),
          );
        },
      );
    },
  );
}

class _CollectionGrid extends StatelessWidget {
  final bool artists;
  final int count;
  final ({
    String name,
    String? cover,
    String? detail,
    VoidCallback onTap,
    VoidCallback? remove,
  })
  Function(int)
  item;
  const _CollectionGrid({
    required this.artists,
    required this.count,
    required this.item,
  });
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final columns = (bounds.maxWidth / (artists ? 122 : 176)).floor().clamp(
        2,
        6,
      );
      final side =
          (bounds.maxWidth - 2 * AppSpacing.md - (columns - 1) * 16) / columns;
      final scale = MediaQuery.textScalerOf(context);
      return GridView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppSpacing.md,
          context.headerInset + 16,
          AppSpacing.md,
          context.playerInset + 12,
        ),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 16,
          mainAxisSpacing: 14,
          mainAxisExtent:
              side +
              14 +
              scale.scale(15) * 2.6 +
              (artists ? 0 : scale.scale(13) * 1.5),
        ),
        itemCount: count,
        itemBuilder: (context, index) {
          final entry = item(index);
          return InkWell(
            onTap: entry.onTap,
            borderRadius: BorderRadius.circular(16),
            child: Column(
              crossAxisAlignment: artists
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                SizedBox.square(
                  dimension: side,
                  child: Stack(
                    children: [
                      AppCover(
                        coverUrl: entry.cover,
                        size: side,
                        circle: artists,
                        radius: artists ? side / 2 : 16,
                      ),
                      if (entry.remove != null)
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: IconButton.filledTonal(
                            tooltip: 'Убрать из любимых',
                            onPressed: entry.remove,
                            icon: const Icon(Icons.favorite_rounded, size: 18),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  entry.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: artists ? TextAlign.center : TextAlign.start,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    height: 1.2,
                  ),
                ),
                if (entry.detail != null)
                  Text(
                    entry.detail!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.3,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          );
        },
      );
    },
  );
}
