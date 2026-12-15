import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yayma/src/features/core/views/widgets/playback_feedback.dart';

void main() {
  testWidgets('tap stays clear, hold brightens and copies once', (
    tester,
  ) async {
    int taps = 0, copies = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: HoldHighlight(
            onTap: () => taps++,
            onLongPress: () => copies++,
            child: const Text('Song'),
          ),
        ),
      ),
    );
    final target = find.text('Song');
    double alpha() =>
        (tester
                    .widget<DecoratedBox>(
                      find.descendant(
                        of: find.byType(HoldHighlight),
                        matching: find.byType(DecoratedBox),
                      ),
                    )
                    .decoration
                as BoxDecoration)
            .color!
            .a;
    Future<void> tick(int ms) async {
      await tester.pump();
      await tester.pump(Duration(milliseconds: ms));
    }

    final tap = await tester.startGesture(tester.getCenter(target));
    await tick(100);
    expect(alpha(), 0);
    await tap.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
    final hold = await tester.startGesture(tester.getCenter(target));
    await tick(300);
    final partial = alpha();
    expect(partial, greaterThan(0));
    expect(copies, 0);
    await tick(300);
    expect(alpha(), greaterThan(partial));
    await hold.up();
    await tester.pumpAndSettle();
    expect(alpha(), 0);
    expect(copies, 1);
    expect(taps, 1);
  });
  testWidgets('mute and restore animate, drag interrupts immediately', (
    tester,
  ) async {
    double shown = -1;
    Future<void> set(double v, {bool drag = false}) => tester.pumpWidget(
      VolumeTransition(
        volume: v,
        interactive: drag,
        builder: (value) {
          shown = value;
          return const SizedBox();
        },
      ),
    );
    await set(80);
    expect(shown, 80);
    await set(0);
    await tester.pump(const Duration(milliseconds: 100));
    expect(shown, inExclusiveRange(0, 80));
    await tester.pumpAndSettle();
    expect(shown, 0);
    await set(80);
    await tester.pump(const Duration(milliseconds: 100));
    expect(shown, inExclusiveRange(0, 80));
    await set(40, drag: true);
    expect(shown, 40);
  });
}
