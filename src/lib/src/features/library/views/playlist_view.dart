import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/app/session.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/notification_provider.dart';
import 'package:yayma/src/features/core/services/rust_bridge.dart';
import 'package:yayma/src/features/core/theme/app_tokens.dart';
import 'package:yayma/src/features/core/views/widgets/app_context_menu.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/download_menu.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/core/views/widgets/search_field_icon.dart';
import 'package:yayma/src/features/core/views/widgets/tab_visibility.dart';
import 'package:yayma/src/features/core/views/widgets/track_list.dart';
import 'package:yayma/src/features/core/views/widgets/track_tile.dart';
import 'package:yayma/src/features/library/providers/library_provider.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/content.dart' as rust;
import 'package:yayma/src/rust/api/models.dart';

class PlaylistView extends StatefulWidget {
  final String? uid;
  final String? kind;
  const PlaylistView({super.key, this.uid, this.kind});

  @override
  State<PlaylistView> createState() => _PlaylistViewState();
}

class _PlaylistViewState extends State<PlaylistView> {
  late final FutureSignal<PlaylistDetailsDto?> _playlistAsync;
  // Signal to store metadata (title), so it doesn't disappear during search
  final FlutterSignal<PlaylistDetailsDto?> _playlistMetadata =
      signal<PlaylistDetailsDto?>(null);
  final FlutterSignal<String> _searchQuery = signal('');
  final _searchController = TextEditingController();
  EffectCleanup? _refreshSub;
  var _lastRefreshSeen = 0;

  @override
  void initState() {
    super.initState();
    final uStr = widget.uid;
    final kStr = widget.kind;

    _playlistAsync = futureSignal(() async {
      if (uStr == null || kStr == null) return null;
      final u = int.tryParse(uStr);
      final k = int.tryParse(kStr);
      if (u == null || k == null) return null;
      final ctx = appContextSignal.value;
      if (ctx == null) return null;

      final query = _searchQuery.value;
      if (query.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }

      final result = await rust.getPlaylistDetails(
        ctx: ctx,
        uid: u,
        kind: k,
        query: query.isEmpty ? null : query,
      );

      // Store metadata if loading is successful
      if (result != null && query.isEmpty) {
        _playlistMetadata.value = result;
      }

      return result;
    });

    _searchController.addListener(() {
      _searchQuery.value = _searchController.text;
    });

    _lastRefreshSeen = refreshRequestSignal.peek();
    _refreshSub = refreshRequestSignal.subscribe((count) {
      if (count == _lastRefreshSeen) return;
      _lastRefreshSeen = count;
      final nav = currentNavStateSignal.peek();
      if (nav.section == AppSection.playlist &&
          nav.id == '${widget.uid}:${widget.kind}') {
        unawaited(_refreshPlaylist());
      }
    });
  }

  Future<void> _refreshPlaylist() async {
    final meta = _playlistMetadata.peek();
    final ctx = appContextSignal.peek();
    if (_searchQuery.peek().isEmpty || meta == null || ctx == null) {
      await _playlistAsync.refresh();
      return;
    }

    final fullPlaylist = runRustFetch(
      (ctx) =>
          rust.getPlaylistDetails(ctx: ctx, uid: meta.uid, kind: meta.kind),
      notifyErrors: false,
    );
    await _playlistAsync.refresh();
    final updated = await fullPlaylist;
    if (mounted && _searchQuery.peek().isNotEmpty && updated != null) {
      _playlistMetadata.value = updated;
    }
  }

  @override
  void dispose() {
    _refreshSub?.call();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.uid == null || widget.kind == null) {
      return const Center(child: Text('Плейлист не выбран'));
    }

    return SignalBuilder(
      builder: (context) {
        // No subscriptions while the screen is hidden (local signals keep
        // loading in the background, the UI just doesn't rebuild for it).
        final meta = visibleSignal(context, _playlistMetadata);
        final state = visibleSignal(context, _playlistAsync);

        // Show full loader only if we have NO data yet
        if (meta == null && state.isLoading) {
          return const Center(child: CommonLoadingWidget());
        }

        if (state.hasError && meta == null) {
          return Center(
            child: CommonErrorWidget(error: state.error.toString()),
          );
        }

        if (meta == null) {
          return const Center(child: Text('Плейлист не найден'));
        }

        return _PlaylistContent(
          playlist: meta,
          tracks: state.value?.tracks ?? [],
          isLoading: state.isLoading,
          refresh: _refreshPlaylist,
          searchController: _searchController,
        );
      },
    );
  }
}

class _PlaylistContent extends StatefulWidget {
  final PlaylistDetailsDto playlist;
  final List<SimpleTrackDto> tracks;
  final bool isLoading;
  final Future<void> Function() refresh;
  final TextEditingController searchController;

  const _PlaylistContent({
    required this.playlist,
    required this.tracks,
    required this.isLoading,
    required this.refresh,
    required this.searchController,
  });

  @override
  State<_PlaylistContent> createState() => _PlaylistContentState();
}

class _PlaylistContentState extends State<_PlaylistContent> {
  // List of tracks for local manipulations (reorder)
  late List<SimpleTrackDto> _localTracks;
  bool _isDownloading = false;

  String get _playlistSummary {
    final count = widget.playlist.trackCount;
    final noun = switch ((count % 100, count % 10)) {
      (>= 11 && <= 14, _) => 'треков',
      (_, 1) => 'трек',
      (_, >= 2 && <= 4) => 'трека',
      _ => 'треков',
    };
    final total = Duration(
      milliseconds: widget.playlist.tracks.fold(
        0,
        (sum, track) => sum + track.durationMs,
      ),
    );
    final duration = [
      if (total.inHours > 0) '${total.inHours} ч',
      if (total.inMinutes > 0) '${total.inMinutes % 60} мин',
      if (total.inHours == 0) '${total.inSeconds % 60} с',
    ].join(' ');
    return '${formatCount(count)} $noun · $duration';
  }

  @override
  void initState() {
    super.initState();
    _localTracks = List.from(widget.tracks);
  }

  @override
  void didUpdateWidget(_PlaylistContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Update local list only when new data arrives
    if (widget.tracks != oldWidget.tracks) {
      _localTracks = List.from(widget.tracks);
    }
  }

  Future<void> _handleUpload(BuildContext context) async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp3', 'flac'],
    );

    if (files.isEmpty || files.single.path == null) return;

    final filePath = files.single.path!;
    if (context.mounted) {
      showAppSuccess('Загрузка трека началась...');
    }

    final success = await uploadTrackAction(
      filePath,
      playlistKind: widget.playlist.kind,
    );

    if (context.mounted) {
      if (success) {
        showAppSuccess('Трек успешно загружен');
        unawaited(widget.refresh());
      } else {
        showAppError('Ошибка при загрузке трека');
      }
    }
  }

  Future<void> _downloadPlaylist(DownloadMode mode) async {
    if (_isDownloading || widget.playlist.tracks.isEmpty) return;

    setState(() => _isDownloading = true);
    showAppSuccess(
      mode == DownloadMode.cache
          ? 'Скачивание плейлиста в кэш началось...'
          : 'Скачивание плейлиста в файлы началось...',
    );

    try {
      if (mode == DownloadMode.cache) {
        final ctx = appContextSignal.value;
        if (ctx == null) return;
        final trackIds = widget.playlist.tracks
            .where((track) => !downloadedTracksSignal.value.contains(track.id))
            .map((track) => track.id)
            .toList();
        if (trackIds.isNotEmpty) {
          await rust.downloadTracks(
            ctx: ctx,
            trackIds: trackIds,
            toCache: true,
          );
          unawaited(refreshDownloadedTracks());
        }
        if (!mounted) return;
        showAppSuccess('Плейлист сохранён в кэш');
      } else {
        final paths = await downloadCollectionToFilesAction(
          widget.playlist.tracks,
          collectionName: 'Плейлист - ${widget.playlist.title}',
        );

        if (!mounted) return;
        showAppSuccess('Сохранено файлов: ${paths.length}');
      }
    } on Object catch (e) {
      if (!mounted) return;
      showAppError('Ошибка при скачивании плейлиста: $e');
    } finally {
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  Future<void> _removeTrack(SimpleTrackDto track) async {
    final success = await removeTrackFromPlaylistAction(
      widget.playlist.kind,
      track.id,
      track.albumId,
    );
    if (!mounted) return;
    if (success) {
      await widget.refresh();
    } else {
      showAppError('Не удалось удалить трек из плейлиста');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final searchActive = widget.searchController.text.isNotEmpty;
    final isAndroid = Platform.isAndroid;

    return CommonDetailSliverLayout(
      onRefresh: widget.refresh,
      header: CommonDetailHeader(
        type: Platform.isAndroid ? null : 'Плейлист',
        actionsSpacing: 6,
        title: widget.playlist.title,
        subtitleWidget: context.isDesktop
            ? Text(
                _playlistSummary,
                textAlign: context.isNarrow
                    ? TextAlign.center
                    : TextAlign.start,
                style: Theme.of(
                  context,
                ).textTheme.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
              )
            : null,
        coverUrl: widget.playlist.coverUrl,
        titleTrailing: AppContextMenu<String>(
          sheetTitle: 'Плейлист',
          sheetDescription:
              'Измените название или доступ к плейлисту либо удалите его.',
          borderRadius: BorderRadius.circular(12),
          onSelected: (value) async {
            switch (value) {
              case 'rename':
                await _showRenameDialog(context, widget.playlist);
              case 'visibility':
                await setPlaylistVisibilityAction(
                  widget.playlist.kind,
                  isPublic: !widget.playlist.isPublic,
                );
                unawaited(widget.refresh());
              case 'delete':
                await _showDeleteConfirm(context, widget.playlist);
            }
          },
          items: [
            const AppContextMenuItem(
              value: 'rename',
              label: 'Переименовать',
              icon: Icons.edit_rounded,
            ),
            AppContextMenuItem(
              value: 'visibility',
              label: widget.playlist.isPublic
                  ? 'Сделать приватным'
                  : 'Сделать публичным',
              icon: widget.playlist.isPublic
                  ? Icons.lock_outline_rounded
                  : Icons.public_rounded,
            ),
            AppContextMenuItem(
              value: 'delete',
              label: 'Удалить плейлист',
              icon: Icons.delete_forever_rounded,
              color: cs.error,
            ),
          ],
          child: IconButton(
            icon: Icon(
              Icons.more_vert_rounded,
              color: cs.onSurfaceVariant,
              size: 32,
            ),
            onPressed: null,
            tooltip: 'Опции плейлиста',
          ),
        ),
        actions: isAndroid
            ? [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CollectionPlayButton(
                      collectionKey:
                          'playlist:${widget.playlist.uid}:${widget.playlist.kind}',
                      onPlay: () => PlaybackController.playPlaylist(
                        widget.playlist.uid.toString(),
                        widget.playlist.kind,
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      onPressed: () => _handleUpload(context),
                      tooltip: 'Загрузить трек',
                      icon: const Icon(Icons.upload_rounded),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(64, 56),
                        iconSize: 26,
                        backgroundColor: cs.onSurface.withValues(alpha: 0.1),
                        foregroundColor: cs.onSurface,
                        side: BorderSide(color: cs.outlineVariant),
                      ),
                    ),
                    const SizedBox(width: 4),
                    DownloadTargetMenu(
                      compact: true,
                      isLoading: _isDownloading,
                      onSelected: (mode) => unawaited(_downloadPlaylist(mode)),
                    ),
                  ],
                ),
              ]
            : [
                CollectionPlayButton(
                  collectionKey:
                      'playlist:${widget.playlist.uid}:${widget.playlist.kind}',
                  onPlay: () => PlaybackController.playPlaylist(
                    widget.playlist.uid.toString(),
                    widget.playlist.kind,
                  ),
                ),
                const SizedBox(width: 6),
                M3EButton.icon(
                  onPressed: () => _handleUpload(context),
                  icon: const Icon(Icons.upload_rounded),
                  label: const Text('Загрузить трек'),
                  style: M3EButtonStyle.outlined,
                  size: M3EButtonSize.md,
                  decoration: M3EButtonDecoration.styleFrom(
                    backgroundColor: cs.onSurface.withValues(alpha: 0.1),
                    foregroundColor: cs.onSurface,
                  ),
                ),
                const SizedBox(width: 6),
                DownloadTargetMenu(
                  compact: false,
                  isLoading: _isDownloading,
                  onSelected: (mode) => unawaited(_downloadPlaylist(mode)),
                ),
              ],
      ),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              context.horizontalPadding,
              0,
              context.horizontalPadding,
              16,
            ),
            child: TextField(
              controller: widget.searchController,
              style: TextStyle(color: cs.onSurface),
              decoration: InputDecoration(
                constraints: const BoxConstraints(minHeight: 56, maxHeight: 56),
                hintText: 'Поиск в плейлисте...',
                hintStyle: TextStyle(
                  color: cs.onSurface.withValues(alpha: 0.24),
                ),
                prefixIcon: context.isDesktop
                    ? SearchFieldIcon(
                        coverInset: DesktopTrackLayout.coverInset(
                          isNarrow: context.isNarrow,
                        ),
                        size: 24,
                        color: cs.onSurface.withValues(alpha: 0.38),
                      )
                    : Icon(
                        Icons.search,
                        color: cs.onSurface.withValues(alpha: 0.38),
                      ),
                suffixIcon: widget.searchController.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.clear,
                          color: cs.onSurface.withValues(alpha: 0.38),
                        ),
                        onPressed: () {
                          widget.searchController.clear();
                        },
                      )
                    : null,
                filled: true,
                fillColor: cs.onSurface.withValues(alpha: 0.05),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
              ),
            ),
          ),
        ),
        if (widget.isLoading)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CommonLoadingWidget()),
          )
        else if (_localTracks.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                'Ничего не найдено',
                style: TextStyle(color: cs.onSurface.withValues(alpha: 0.38)),
              ),
            ),
          )
        else if (searchActive)
          AppSliverTrackList(
            itemCount: _localTracks.length,
            addAutomaticKeepAlives: false,
            padding: EdgeInsets.symmetric(
              horizontal: context.horizontalPadding,
              vertical: 4,
            ),
            itemBuilder: (context, index) {
              final track = _localTracks[index];
              return _TrackTile(
                track: track,
                queue: _localTracks,
                index: index,
                playlist: widget.playlist,
                onRemove: () => _removeTrack(track),
              );
            },
          )
        else
          SliverPadding(
            padding: EdgeInsets.symmetric(
              horizontal: Platform.isAndroid ? 0 : context.horizontalPadding,
            ),
            sliver: SliverReorderableList(
              itemBuilder: (context, index) {
                final track = _localTracks[index];
                return Padding(
                  padding: Platform.isAndroid
                      ? MobileTrackLayout.rowPadding(index, _localTracks.length)
                      : EdgeInsets.zero,
                  key: ValueKey('${track.id}_$index'),
                  child: _TrackTile(
                    track: track,
                    queue: _localTracks,
                    index: index,
                    playlist: widget.playlist,
                    dragEnabled: true,
                    onRemove: () => _removeTrack(track),
                  ),
                );
              },
              itemCount: _localTracks.length,
              onReorderItem: (oldIndex, originalNewIndex) async {
                var newIndex = originalNewIndex;
                setState(() {
                  if (newIndex > oldIndex) newIndex -= 1;
                  final item = _localTracks.removeAt(oldIndex);
                  _localTracks.insert(newIndex, item);
                });

                final track = _localTracks[newIndex];
                final success = await moveTrackInPlaylistAction(
                  widget.playlist.kind,
                  oldIndex,
                  newIndex,
                  track.id,
                  track.albumId,
                );

                if (!success) {
                  unawaited(widget.refresh());
                }
              },
            ),
          ),
      ],
    );
  }

  Future<void> _showRenameDialog(
    BuildContext context,
    PlaylistDetailsDto playlist,
  ) async {
    final controller = TextEditingController(text: playlist.title);
    try {
      await showDialog<void>(
        useRootNavigator: false,
        context: context,
        builder: (context) {
          final cs = Theme.of(context).colorScheme;
          return AppDialog(
            title: 'Переименовать плейлист',
            content: TextField(
              controller: controller,
              autofocus: true,
              style: TextStyle(color: cs.onSurface),
              decoration: InputDecoration(
                filled: true,
                fillColor: cs.onSurface.withValues(alpha: 0.05),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            actions: [
              AppDialog.cancelButton(context),
              ElevatedButton(
                onPressed: () async {
                  if (controller.text.isNotEmpty) {
                    await renamePlaylistAction(playlist.kind, controller.text);
                    unawaited(widget.refresh());
                    if (context.mounted) Navigator.pop(context);
                  }
                },
                child: const Text('Сохранить'),
              ),
            ],
          );
        },
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _showDeleteConfirm(
    BuildContext context,
    PlaylistDetailsDto playlist,
  ) async {
    await showDialog<void>(
      useRootNavigator: false,
      context: context,
      builder: (context) {
        final cs = Theme.of(context).colorScheme;
        return AppDialog(
          title: 'Удалить плейлист?',
          content: Text(
            "Вы уверены, что хотите удалить '${playlist.title}'? Это действие нельзя отменить.",
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
          actions: [
            AppDialog.cancelButton(context),
            ElevatedButton(
              onPressed: () async {
                final deleted = await deletePlaylistAction(playlist.kind);
                if (deleted && context.mounted) {
                  Navigator.pop(context);
                  setSection(AppSection.liked);
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
              ),
              child: const Text('Удалить'),
            ),
          ],
        );
      },
    );
  }
}

class _TrackTile extends StatelessWidget {
  final SimpleTrackDto track;
  final List<SimpleTrackDto> queue;
  final int index;
  final PlaylistDetailsDto playlist;
  final VoidCallback onRemove;
  final bool dragEnabled;

  const _TrackTile({
    required this.track,
    required this.queue,
    required this.index,
    required this.playlist,
    required this.onRemove,
    this.dragEnabled = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dragIndicator = Icon(
      Icons.drag_indicator_rounded,
      color: cs.onSurface.withValues(alpha: 0.38),
      size: DesktopTrackLayout.leadingInset,
    );
    final dragHandle = dragEnabled
        ? ReorderableDragStartListener(index: index, child: dragIndicator)
        : dragIndicator;
    return CommonTrackTile(
      trackId: track.id,
      isDisliked: track.isDisliked,
      isExplicit: track.isExplicit,
      title: track.title,
      version: track.version,
      artists: track.artists,
      albumId: track.albumId,
      sheetCoverUrl: track.coverUrl,
      trailing: Platform.isAndroid && dragEnabled
          ? SizedBox(width: 40, child: dragHandle)
          : null,
      leading: Platform.isAndroid
          ? AppCover(coverUrl: track.coverUrl)
          : SizedBox(
              width: 84,
              child: Row(
                children: [
                  dragHandle,
                  AppCover(coverUrl: track.coverUrl),
                ],
              ),
            ),
      durationMs: track.durationMs,
      isLiked: track.isLiked,
      hoverActions: [
        IconButton(
          icon: Icon(Icons.playlist_remove_rounded, color: cs.error),
          onPressed: onRemove,
          tooltip: 'Удалить из плейлиста',
        ),
      ],
      onTap: () => PlaybackController.playTrackList(
        queue,
        track.id,
        collectionKey: 'playlist:${playlist.uid}:${playlist.kind}',
      ),
      onTitleTap: () {
        if (track.albumId != null) {
          openTrackAlbum(track.albumId, track.id);
        }
      },
    );
  }
}
