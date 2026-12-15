import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:yayma/src/features/core/providers/notification_provider.dart';
import 'package:yayma/src/features/core/services/rust_bridge.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/content.dart' as rust;
import 'package:yayma/src/rust/api/models.dart';

class LocalMusicTab extends StatefulWidget {
  const LocalMusicTab({super.key});
  @override
  State<LocalMusicTab> createState() => LocalMusicTabState();
}

class LocalMusicTabState extends State<LocalMusicTab> {
  List<SimpleTrackDto> _tracks = [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(reload());
  }

  Future<void> reload({List<String> paths = const [], String? remove}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final tracks = await runRustFetch(
      (ctx) => rust.localMusic(ctx: ctx, paths: paths, remove: remove),
    );
    if (!mounted) return;
    if (tracks != null &&
        paths.isNotEmpty &&
        tracks.length - _tracks.length < paths.length) {
      showAppWarning(
        'Часть файлов уже есть в библиотеке или недоступна для чтения',
      );
    }
    setState(() {
      if (tracks != null) _tracks = tracks;
      _busy = false;
    });
  }

  Future<void> _pick() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['mp3', 'flac', 'm4a'],
      );
      if (!mounted || files.isEmpty) return;
      await reload(
        paths: files.map((file) => file.path).whereType<String>().toList(),
      );
    } on Object catch (error) {
      showAppError('Не удалось открыть файлы: $error');
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: MediaQuery.sizeOf(context).width < 600 ? 20 : 40,
    ),
    child: Column(
      children: [
        const SizedBox(height: 16),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _pick,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Добавить файлы'),
            ),
            const Spacer(),
            if (_busy)
              const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _tracks.isEmpty
              ? Center(
                  child: Text(
                    _busy
                        ? 'Загрузка…'
                        : 'Добавьте музыку с компьютера в формате MP3, FLAC или M4A',
                  ),
                )
              : ListView.builder(
                  itemCount: _tracks.length,
                  itemBuilder: (context, index) {
                    final track = _tracks[index];
                    final artist = track.artists.map((a) => a.name).join(', ');
                    final duration = Duration(milliseconds: track.durationMs);
                    return SignalBuilder(
                      builder: (context) => ListTile(
                        selected: currentTrackIdSignal.value == track.id,
                        leading: const Icon(Icons.music_note_rounded),
                        title: Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: artist.isEmpty
                            ? null
                            : Text(
                                artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                        onTap: () =>
                            PlaybackController.playTrackList(_tracks, track.id),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}',
                            ),
                            IconButton(
                              tooltip: 'Убрать из библиотеки',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: _busy
                                  ? null
                                  : () => reload(remove: track.id),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    ),
  );
}
