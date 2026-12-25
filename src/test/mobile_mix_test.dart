import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yayma/src/features/core/providers/navigation_provider.dart';
import 'package:yayma/src/features/core/views/layout/mobile_full_player.dart';
import 'package:yayma/src/features/core/views/layout/navigation_bar.dart';
import 'package:yayma/src/features/home/views/mobile_mix.dart';
import 'package:yayma/src/features/playback/providers/playback_provider.dart';

import 'player_controls_test.dart' show state;

void main() {
  testWidgets('Compact navigation hides labels but keeps accessible tabs', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: mobileNavigationHeight(compact: true),
            child: const MobileDestinations(
              root: AppSection.home,
              compact: true,
            ),
          ),
        ),
      ),
    );
    expect(
      mobileNavigationHeight(compact: true),
      lessThan(mobileNavigationHeight(compact: false)),
    );
    for (final label in ['Главная', 'Поиск', 'Библиотека']) {
      expect(find.text(label), findsNothing);
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    expect(find.byType(Icon), findsNWidgets(3));
  });

  for (final size in const [
    Size(320, 568),
    Size(640, 320),
    Size(412, 892),
    Size(800, 1000),
  ]) {
    testWidgets('Mobile mix and controls fit $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(() async {
        playerStateSignal.value = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Expanded(child: MobileMix()),
                SizedBox(
                  height: 68,
                  child: MobileDestinations(root: AppSection.home),
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.byTooltip('Включить волну'), findsOneWidget);
      for (final label in ['Главная', 'Поиск', 'Библиотека']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(
        find.descendant(
          of: find.byType(MobileDestinations),
          matching: find.byIcon(Icons.settings_outlined),
        ),
        findsNothing,
      );
      expect(find.byTooltip('Настройки'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Музыка для вас')).dx, 16);
      expect(
        tester.getTopRight(find.byTooltip('Включить волну')).dx,
        size.width - 16,
      );
      expect(tester.takeException(), isNull);
      playerStateSignal.value = state();
      final controller = MobileFullPlayerController()..updateDrag(1);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MobileFullPlayer(
              plateRect: Rect.fromLTWH(
                16,
                size.height - 160,
                size.width - 32,
                72,
              ),
              coverRect: Rect.fromLTWH(32, size.height - 148, 48, 48),
              controller: controller,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.byTooltip('Текст песни'), findsOneWidget);
      expect(find.byTooltip('Воспроизвести').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Повтор').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
