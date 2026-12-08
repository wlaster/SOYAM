import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yayma/src/features/core/views/layout/player_bar.dart';
import 'package:yayma/src/features/core/views/widgets/common_ui.dart';
import 'package:yayma/src/features/home/views/home_view.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';
import 'package:yayma/src/rust/api/models.dart';

PlaybackState state({
  int volume = 50,
  bool playing = false,
  bool wave = false,
  bool explicit = false,
}) => PlaybackState(
  isPlaying: playing,
  isBuffering: false,
  volume: volume,
  isMuted: false,
  repeatMode: RepeatModeDto.none,
  isShuffled: false,
  queueCount: 2,
  queueIndex: 0,
  currentWaveSeeds: wave ? ['track:1'] : [],
  currentTrack: SimpleTrackDto(
    id: '1',
    title: 'Track',
    artists: const [TrackArtistDto(id: '1', name: 'Artist')],
    durationMs: 1000,
    isLiked: false,
    isDisliked: false,
    isExplicit: explicit,
  ),
);

void main() {
  void expectTrackHeaderAlignment(WidgetTester tester) {
    final title = tester.getRect(find.text('Track'));
    final artist = tester.getRect(find.text('Artist'));
    final badge = tester.getRect(find.byTooltip('Взрослый контент'));
    final actions = tester.getRect(find.byTooltip('Действия'));
    expect(badge.top, closeTo(title.top + 2, 1));
    expect(actions.center.dy, closeTo((title.top + artist.bottom) / 2, 1));
  }

  void expectVolumeSpacing(WidgetTester tester) {
    final mute = find.widgetWithIcon(IconButton, Icons.volume_up_rounded);
    final device = find.widgetWithIcon(IconButton, Icons.speaker_group_rounded);
    final slider = tester.getRect(find.byType(CommonVolumeSlider));
    expect(tester.getSize(mute), tester.getSize(device));
    final leftGap = slider.left - tester.getRect(mute).right;
    final rightGap = tester.getRect(device).left - slider.right;
    expect(leftGap, greaterThan(0));
    expect(leftGap, closeTo(rightGap, 0.01));
    expect(tester.widget<Icon>(find.byIcon(Icons.volume_up_rounded)).size, 24);
  }

  tearDown(() {
    playerStateSignal.value = null;
    playerProgressSignal.value = null;
    activeCollectionSignal.value = null;
  });

  testWidgets('rapid seeks commit only the last position after 100 ms', (
    tester,
  ) async {
    playerStateSignal.value = state();
    playerProgressSignal.value = const PlaybackProgressDto(
      positionMs: 0,
      durationMs: 1000,
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: CommonProgressSlider(compact: true)),
        ),
      ),
    );
    final timeline = tester.getRect(find.byType(CommonProgressSlider));
    await tester.tapAt(
      Offset(timeline.left + timeline.width / 3, timeline.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(
      Offset(timeline.right - timeline.width / 3, timeline.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 99));
    expect(playerProgressSignal.value?.positionMs, 0);
    await tester.pump(const Duration(milliseconds: 1));
    final lastPosition = playerProgressSignal.value!.positionMs;
    expect(lastPosition, greaterThan(500));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    expect(playerProgressSignal.value?.positionMs, greaterThan(lastPosition));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'desktop panel aligns track actions and spaces volume buttons evenly',
    (tester) async {
      playerStateSignal.value = state(explicit: true);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: PlayerBar())),
      );
      final actions = find.byTooltip('Действия');
      expectTrackHeaderAlignment(tester);
      expectVolumeSpacing(tester);
      await tester.tap(actions);
      await tester.pumpAndSettle();
      expect(find.text('Добавить в плейлист'), findsOneWidget);
      expect(find.text('Скопировать ссылку'), findsOneWidget);
    },
  );

  testWidgets('home aligns track actions and spaces volume buttons evenly', (
    tester,
  ) async {
    playerStateSignal.value = state(explicit: true);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: HomeView())),
    );
    expectTrackHeaderAlignment(tester);
    expectVolumeSpacing(tester);
    await tester.tap(find.byTooltip('Действия'));
    await tester.pumpAndSettle();
    expect(find.text('Добавить в плейлист'), findsOneWidget);
    expect(find.text('Скопировать ссылку'), findsOneWidget);
  });

  testWidgets('collection play button highlights only its playing collection', (
    tester,
  ) async {
    var starts = 0;
    playerStateSignal.value = state();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CollectionPlayButton(
            collectionKey: 'album:1',
            onPlay: () async {
              starts++;
            },
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    final offColor = tester
        .widget<IconButton>(find.byType(IconButton))
        .style!
        .backgroundColor!
        .resolve({});
    await tester.tap(find.byType(IconButton));
    expect(starts, 1);
    activeCollectionSignal.value = 'album:1';
    playerStateSignal.value = state(playing: true);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    final onColor = tester
        .widget<IconButton>(find.byType(IconButton))
        .style!
        .backgroundColor!
        .resolve({});
    expect(onColor, isNot(offColor));
    await tester.tap(find.byType(IconButton));
    expect(starts, 1); // Pause/resume must not reload the collection.
    playerStateSignal.value = state();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    playerStateSignal.value = state(playing: true, wave: true);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    activeCollectionSignal.value = 'playlist:2:3';
    playerStateSignal.value = state(playing: true);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
  });

  testWidgets(
    'volume wheel accumulates small movements and clamps at both ends',
    (tester) async {
      final values = <int>[];
      playerStateSignal.value = state();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: VolumeScrollRegion(
                onChanged: values.add,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [VolumeStateIcon(), CommonVolumeSlider(width: 240)],
                ),
              ),
            ),
          ),
        ),
      );
      final position = tester.getCenter(find.byType(VolumeScrollRegion));
      Future<void> scroll(double delta) async {
        await tester.sendEventToBinding(
          PointerScrollEvent(position: position, scrollDelta: Offset(0, delta)),
        );
      }

      await scroll(120);
      expect(values.last, 47);
      await tester.pump();
      expect(find.text('47'), findsOneWidget);
      final label = find.byKey(const ValueKey('wheel-volume-label'));
      final firstX = tester.getCenter(label).dx;
      await scroll(-120);
      expect(values.last, 50);
      await tester.pump();
      expect(find.text('50'), findsOneWidget);
      expect(tester.getCenter(label).dx, greaterThan(firstX));
      await scroll(10);
      await scroll(10);
      await scroll(10);
      expect(values.last, 49);
      await scroll(10000);
      expect(values.last, 0);
      await scroll(-10000);
      expect(values.last, 100);
      await tester.pump();
      expect(find.text('100'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byKey(const ValueKey('wheel-volume-label')), findsNothing);
    },
  );
}
