import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/views/widgets/app_context_menu.dart';
import 'package:yayma/src/features/core/views/widgets/app_cover.dart';
import 'package:yayma/src/features/core/views/widgets/tab_visibility.dart';
import 'package:yayma/src/features/core/views/widgets/track_context_actions.dart';
import 'package:yayma/src/features/library/providers/library_provider.dart';

class TrackActionsButton extends StatelessWidget {
  final TrackContextActions actions;
  final double buttonSize;
  final double? iconSize;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;
  final VoidCallback? onAction;

  const TrackActionsButton({
    required this.actions,
    super.key,
    this.buttonSize = 40,
    this.iconSize,
    this.onOpen,
    this.onClose,
    this.onAction,
  });

  const TrackActionsButton.nowPlaying({required this.actions, super.key})
    : buttonSize = nowPlayingSize,
      iconSize = 19,
      onOpen = null,
      onClose = null,
      onAction = null;

  static const double nowPlayingSize = 28;
  static const double nowPlayingGap = 6;

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (watchContext) {
        // Menu content is built lazily here; no subscription while
        // the hosting tab is hidden.
        final playlists = visibleSignal(watchContext, playlistsSignal);
        final membershipKinds =
            visibleSignal(
              watchContext,
              trackPlaylistMembershipSignal,
            )[actions.trackId] ??
            const <int>{};
        return AppContextMenu<String>(
          onOpen: () {
            onOpen?.call();
            unawaited(refreshTrackPlaylistMembership(actions.trackId));
          },
          onClose: onClose,
          onSelected: (value) async {
            if (!context.mounted) return;
            onAction?.call();
            await actions.handle(context, value);
          },
          items: [
            AppContextMenuItem(
              label: 'Добавить в плейлист',
              searchable: true,
              icon: Icons.playlist_add_rounded,
              subItems: [
                ...playlists.map(
                  (p) => AppContextMenuItem(
                    value: 'add_to_${p.kind}',
                    label: p.title,
                    icon: Icons.library_music_rounded,
                    isSelected: membershipKinds.contains(p.kind),
                    leading: p.coverUrl == null
                        ? null
                        : AppCover(
                            coverUrl: p.coverUrl,
                            url: p.coverUrl,
                            size: 32,
                          ),
                  ),
                ),
                const AppContextMenuItem(
                  value: 'create_playlist',
                  pinned: true,
                  label: 'Создать плейлист',
                  icon: Icons.add_rounded,
                ),
              ],
            ),
            if (actions.albumId != null)
              const AppContextMenuItem(
                value: 'go_to_album',
                label: 'Перейти к альбому',
                icon: Icons.album_rounded,
              ),
            const AppContextMenuItem(
              value: 'lyrics',
              label: 'Открыть текст',
              icon: Icons.lyrics_rounded,
            ),
            const AppContextMenuItem(
              value: 'copy_link',
              label: 'Скопировать ссылку',
              icon: Icons.link_rounded,
            ),
            const AppContextMenuItem(
              value: 'wave',
              label: 'Моя волна по треку',
              icon: Icons.waves_rounded,
            ),
            const AppContextMenuItem(
              value: 'about',
              label: 'О треке',
              icon: Icons.info_outline_rounded,
            ),
            const AppContextMenuItem(
              label: 'Скачать',
              icon: Icons.download_rounded,
              subItems: [
                AppContextMenuItem(
                  value: 'download_cache',
                  label: 'В кэш приложения',
                  icon: Icons.offline_bolt_rounded,
                ),
                AppContextMenuItem(
                  value: 'download_files',
                  label: 'В отдельный файл',
                  icon: Icons.file_download_rounded,
                ),
              ],
            ),
            if (visibleSignal(
              watchContext,
              downloadedTracksSignal,
            ).contains(actions.trackId))
              const AppContextMenuItem(
                value: 'delete_downloaded',
                label: 'Удалить из загрузок',
                icon: Icons.remove_circle_outline_rounded,
              ),
          ],
          triggerBuilder: (toggle) => Tooltip(
            message: 'Действия',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: toggle,
                borderRadius: BorderRadius.circular(buttonSize * 0.35),
                hoverColor: Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withValues(alpha: 0.1),
                highlightColor: Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withValues(alpha: 0.1),
                child: SizedBox(
                  width: buttonSize,
                  height: buttonSize,
                  child: Icon(
                    Icons.more_vert_rounded,
                    size: iconSize,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
          child: const SizedBox.shrink(),
        );
      },
    );
  }
}
