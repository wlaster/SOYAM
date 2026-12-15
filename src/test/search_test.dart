import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yayma/src/features/core/views/widgets/track_tile.dart';
import 'package:yayma/src/features/search/providers/search_provider.dart';
import 'package:yayma/src/features/search/views/search_view.dart';
import 'package:yayma/src/rust/api/models.dart';

void main() {
  testWidgets('a track link highlights its search result until pressed', (
    tester,
  ) async {
    const url = 'https://music.yandex.ru/album/76/track/32?utm_source=share';
    const results = SearchResultsDto(
      linkedTrackId: '32',
      tracks: [
        SimpleTrackDto(
          id: '32:76',
          title: 'Linked song',
          artists: [],
          durationMs: 180000,
          isLiked: false,
          isDisliked: false,
          isExplicit: false,
        ),
      ],
      albums: [],
      artists: [],
      playlists: [],
    );
    addTearDown(() => searchQuerySignal.value = '');
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SearchView())),
    );
    await tester.enterText(find.byType(TextField), url);
    await tester.pump(const Duration(milliseconds: 300));
    expect(searchQuerySignal.value, url);

    searchResultsSignal.setValue(results);
    await tester.pumpAndSettle();
    CommonTrackTile tile() =>
        tester.widget<CommonTrackTile>(find.byType(CommonTrackTile));
    expect(tile().linkHighlighted, isTrue);

    await tester.tap(find.text('Linked song'));
    await tester.pumpAndSettle();
    expect(tile().linkHighlighted, isFalse);
  });
}
