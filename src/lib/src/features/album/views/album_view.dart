import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderSliverMultiBoxAdaptor;
import 'package:flutter/services.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/app/session.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/providers/notification_provider.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/core/views/widgets/download_menu.dart';
import 'package:yayma/src/features/core/views/widgets/responsive.dart';
import 'package:yayma/src/features/core/views/widgets/tab_visibility.dart';
import 'package:yayma/src/features/core/views/widgets/track_list.dart';
import 'package:yayma/src/features/core/views/widgets/track_tile.dart';
import 'package:yayma/src/features/library/providers/library_provider.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/content.dart' as rust;
import 'package:yayma/src/rust/api/models.dart';

class AlbumView extends StatefulWidget {
  final String? albumId;
  const AlbumView({super.key, this.albumId});

  @override
  State<AlbumView> createState() => _AlbumViewState();
}

class _AlbumViewState extends State<AlbumView>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  final GlobalKey _listKey = GlobalKey();
  final GlobalKey _rowKey = GlobalKey();
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  );
  int _serial = 0;
  int _targetIndex = -1;

  void _scheduleTarget(AlbumDetailsDto album, AlbumTarget? request) {
    if (request == null ||
        request.serial == _serial ||
        request.page.id != widget.albumId ||
        !identical(currentNavStateSignal.peek(), request.page) ||
        !TabVisibility.of(context)) {
      return;
    }
    _serial = request.serial;
    _targetIndex = album.tracks.indexWhere(
      (track) => track.id.split(':').first == request.track,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _serial != request.serial || !_scroll.hasClients) return;
      if (albumTargetSignal.peek()?.serial == request.serial) {
        albumTargetSignal.value = null;
      }
      _pulse.reset();
      if (_targetIndex < 0) return;
      // Distant rows in a lazy sliver have no BuildContext yet.
      for (
        var attempt = 0;
        attempt < 4 && _rowKey.currentContext == null;
        attempt++
      ) {
        final list =
            _listKey.currentContext?.findRenderObject()
                as RenderSliverMultiBoxAdaptor?;
        final first = list?.firstChild;
        if (list == null) return;
        final position = _scroll.position;
        final offset = first == null
            ? list.constraints.precedingScrollExtent
            : list.constraints.precedingScrollExtent +
                  (list.childScrollOffset(first) ?? 0) +
                  (_targetIndex - list.indexOf(first)) * first.size.height -
                  position.viewportDimension * .4;
        _scroll.jumpTo(offset.clamp(0.0, position.maxScrollExtent));
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || _serial != request.serial || !_scroll.hasClients) {
          return;
        }
      }
      final row = _rowKey.currentContext;
      if (row == null || !row.mounted) return;
      await _scroll.position.ensureVisible(
        row.findRenderObject()!,
        alignment: .42,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
      if (mounted &&
          _serial == request.serial &&
          identical(currentNavStateSignal.peek(), request.page)) {
        _pulse.forward(from: 0);
      }
    });
  }

  late final FutureSignal<AlbumDetailsDto?> _albumAsync;
  final FlutterSignal<bool> _isDownloadingAlbum = signal(false);
  EffectCleanup? _refreshSub;
  var _lastRefreshSeen = 0;

  @override
  void initState() {
    super.initState();
    final idStr = widget.albumId;
    _albumAsync = futureSignal(() async {
      if (idStr == null) return null;
      final id = int.tryParse(idStr);
      if (id == null) return null;
      final ctx = appContextSignal.value;
      if (ctx == null) return null;
      return await rust.getAlbumDetails(albumId: id, ctx: ctx);
    });
    unawaited(refreshLikedAlbums());
    _lastRefreshSeen = refreshRequestSignal.peek();
    _refreshSub = refreshRequestSignal.subscribe((count) {
      if (count == _lastRefreshSeen) return;
      _lastRefreshSeen = count;
      final nav = currentNavStateSignal.peek();
      if (nav.section == AppSection.album && nav.id == widget.albumId) {
        unawaited(_handleRefresh());
      }
    });
  }

  @override
  void dispose() {
    _pulse.dispose();
    _scroll.dispose();
    _refreshSub?.call();
    super.dispose();
  }

  Future<void> _handleRefresh() async {
    await Future.wait([_albumAsync.refresh(), refreshLikedAlbums()]);
  }

  Future<void> _toggleAlbumLike(AlbumDetailsDto album, bool isLiked) async {
    final success = isLiked
        ? await removeLikedAlbumAction(album.id)
        : await addLikedAlbumAction(album.id);

    if (!mounted) return;
    if (success) {
      final current = likedAlbumsSignal.value;
      if (isLiked) {
        likedAlbumsSignal.value = current
            .where((a) => a.id != album.id)
            .toList();
      } else if (!current.any((a) => a.id == album.id)) {
        likedAlbumsSignal.value = [
          SimpleAlbumDto(
            id: album.id,
            title: album.title,
            artists: album.artists,
            year: album.year,
            coverUrl: album.coverUrl,
          ),
          ...current,
        ];
      }

      showAppSuccess(
        isLiked ? 'Альбом удалён из любимых' : 'Альбом добавлен в любимые',
      );
    } else {
      showAppError('Ошибка при обновлении любимых альбомов');
    }
  }

  Future<void> _copyAlbumLink(AlbumDetailsDto album) async {
    await Clipboard.setData(
      ClipboardData(text: 'https://music.yandex.ru/album/${album.id}'),
    );
    showAppSuccess('Ссылка скопирована');
  }

  Future<void> _downloadAlbum(AlbumDetailsDto album, DownloadMode mode) async {
    if (_isDownloadingAlbum.value) return;

    final ctx = appContextSignal.value;
    if (ctx == null) return;

    _isDownloadingAlbum.value = true;
    showAppSuccess(
      mode == DownloadMode.cache
          ? 'Скачивание альбома в кэш началось...'
          : 'Скачивание альбома в файлы началось...',
    );

    try {
      if (mode == DownloadMode.cache) {
        final trackIds = album.tracks
            .where((t) => !downloadedTracksSignal.value.contains(t.id))
            .map((t) => t.id)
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
        showAppSuccess('Альбом сохранён в кэш');
      } else {
        final paths = await downloadCollectionToFilesAction(
          album.tracks,
          collectionName: 'Альбом - ${album.title}',
        );

        if (!mounted) return;
        showAppSuccess('Сохранено файлов: ${paths.length}');
      }
    } on Object catch (e) {
      if (!mounted) return;
      showAppError('Ошибка при скачивании: $e');
    } finally {
      _isDownloadingAlbum.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.albumId == null) {
      return const Center(child: Text('Альбом не выбран'));
    }

    return SignalBuilder(
      builder: (context) {
        // No subscription while the screen is hidden.
        final target = visibleSignal(context, albumTargetSignal);
        return CommonAsyncView<AlbumDetailsDto?>(
          state: visibleSignal(context, _albumAsync),
          isEmpty: (album) => album == null,
          empty: const Center(child: Text('Альбом не найден')),
          builder: (context, album) {
            final albumData = album!;
            _scheduleTarget(albumData, target);
            return SignalBuilder(
              builder: (context) {
                final cs = Theme.of(context).colorScheme;
                // No subscriptions while the screen is hidden.
                final isLiked = visibleSignal(
                  context,
                  likedAlbumsSignal,
                ).any((likedAlbum) => likedAlbum.id == albumData.id);
                final isDownloading = visibleSignal(
                  context,
                  _isDownloadingAlbum,
                );
                final isAndroid = Platform.isAndroid;

                final albumActions = [
                  CollectionPlayButton(
                    collectionKey: 'album:${albumData.id}',
                    onPlay: () =>
                        PlaybackController.playAlbum(int.parse(albumData.id)),
                  ),
                  IconButton(
                    onPressed: () =>
                        unawaited(_toggleAlbumLike(albumData, isLiked)),
                    tooltip: isLiked ? 'В любимых' : 'В любимые',
                    icon: Icon(
                      isLiked
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                    ),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(56, 56),
                      iconSize: 26,
                      backgroundColor: isLiked
                          ? cs.primary
                          : cs.onSurface.withValues(alpha: 0.1),
                      foregroundColor: isLiked ? cs.onPrimary : cs.onSurface,
                      side: isLiked
                          ? null
                          : BorderSide(color: cs.outlineVariant),
                    ),
                  ),
                  M3EButton.icon(
                    onPressed: () => unawaited(_copyAlbumLink(albumData)),
                    icon: const Icon(Icons.link_rounded),
                    label: isAndroid
                        ? const SizedBox.shrink()
                        : const Text('Ссылка'),
                    style: M3EButtonStyle.outlined,
                    size: M3EButtonSize.md,
                    decoration: M3EButtonDecoration.styleFrom(
                      backgroundColor: cs.onSurface.withValues(alpha: 0.1),
                      foregroundColor: cs.onSurface,
                    ),
                  ),
                  DownloadTargetMenu(
                    compact: isAndroid,
                    isLoading: isDownloading,
                    onSelected: (mode) =>
                        unawaited(_downloadAlbum(albumData, mode)),
                  ),
                ];
                final androidAlbumActions = [
                  CollectionPlayButton(
                    collectionKey: 'album:${albumData.id}',
                    onPlay: () =>
                        PlaybackController.playAlbum(int.parse(albumData.id)),
                  ),
                  IconButton(
                    onPressed: () =>
                        unawaited(_toggleAlbumLike(albumData, isLiked)),
                    tooltip: isLiked ? 'В любимых' : 'В любимые',
                    icon: Icon(
                      isLiked
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                    ),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(64, 56),
                      iconSize: 26,
                      backgroundColor: isLiked
                          ? cs.primary
                          : cs.onSurface.withValues(alpha: 0.1),
                      foregroundColor: isLiked ? cs.onPrimary : cs.onSurface,
                      side: isLiked
                          ? null
                          : BorderSide(color: cs.outlineVariant),
                    ),
                  ),
                  IconButton(
                    onPressed: () => unawaited(_copyAlbumLink(albumData)),
                    tooltip: 'Ссылка',
                    icon: const Icon(Icons.link_rounded),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(64, 56),
                      iconSize: 26,
                      backgroundColor: cs.onSurface.withValues(alpha: 0.1),
                      foregroundColor: cs.onSurface,
                      side: BorderSide(color: cs.outlineVariant),
                    ),
                  ),
                  DownloadTargetMenu(
                    compact: true,
                    isLoading: isDownloading,
                    onSelected: (mode) =>
                        unawaited(_downloadAlbum(albumData, mode)),
                  ),
                ];

                return CommonDetailSliverLayout(
                  controller: _scroll,
                  onRefresh: _handleRefresh,
                  header: CommonDetailHeader(
                    type: 'Альбом',
                    title: albumData.title,
                    artists: albumData.artists,
                    secondarySubtitle: albumData.year?.toString(),
                    coverUrl: albumData.coverUrl,
                    actions: isAndroid
                        ? [
                            Row(
                              children: [
                                for (
                                  var i = 0;
                                  i < androidAlbumActions.length;
                                  i++
                                )
                                  Expanded(
                                    child: Padding(
                                      padding: EdgeInsets.only(
                                        right:
                                            i == androidAlbumActions.length - 1
                                            ? 0
                                            : 6,
                                      ),
                                      child: Center(
                                        child: androidAlbumActions[i],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ]
                        : albumActions,
                  ),
                  slivers: [
                    AppSliverTrackList(
                      key: _listKey,
                      itemCount: albumData.tracks.length,
                      addAutomaticKeepAlives: false,
                      padding: EdgeInsets.symmetric(
                        horizontal: context.horizontalPadding,
                        vertical: 4,
                      ),
                      itemBuilder: (context, index) {
                        final track = albumData.tracks[index];
                        final tile = CommonTrackTile(
                          trackId: track.id,
                          isDisliked: track.isDisliked,
                          isExplicit: track.isExplicit,
                          replaceLeadingWhenPlaying: true,
                          title: track.title,
                          version: track.version,
                          artists: track.artists,
                          albumId: albumData.id,
                          sheetCoverUrl: albumData.coverUrl,
                          leading: SizedBox(
                            width: 32,
                            height: 48,
                            child: Center(
                              child: Text(
                                '${index + 1}',
                                style: TextStyle(
                                  color: cs.onSurface.withValues(alpha: 0.38),
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          ),
                          durationMs: track.durationMs,
                          isLiked: track.isLiked,
                          onTap: () => PlaybackController.playTrackList(
                            albumData.tracks,
                            track.id,
                            collectionKey: 'album:${albumData.id}',
                          ),
                        );
                        if (index != _targetIndex) return tile;
                        return AnimatedBuilder(
                          key: _rowKey,
                          animation: _pulse,
                          child: tile,
                          builder: (context, child) => DecoratedBox(
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(
                                alpha:
                                    .28 *
                                    math.sin(_pulse.value * math.pi * 3).abs(),
                              ),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: child,
                          ),
                        );
                      },
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
}
