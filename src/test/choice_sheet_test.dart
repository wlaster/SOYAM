import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yayma/src/features/core/views/widgets/choice_sheet.dart';

void main() {
  testWidgets(
    'Choice sheet covers dock, scrolls and returns the selected value',
    (tester) async {
      int? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: Navigator(
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (context) => Center(
                        child: TextButton(
                          onPressed: () async {
                            result = await showChoiceSheet(
                              context,
                              title: 'Профиль',
                              selected: 0,
                              options: [
                                for (var i = 0; i < 30; i++) (i, 'Вариант $i'),
                              ],
                            );
                          },
                          child: const Text('Открыть'),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 100, child: Text('Плеер')),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(
        tester.getBottomLeft(find.byType(BottomSheet)).dy,
        greaterThan(tester.getTopLeft(find.text('Плеер')).dy),
      );
      await tester.ensureVisible(find.text('Вариант 29'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Вариант 29'));
      await tester.pumpAndSettle();
      expect(result, 29);
    },
  );
}
