import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:niran/core/widgets/usage_help_dialog.dart';
import 'package:niran/features/vpn/app_controller.dart';
import 'package:niran/core/widgets/replay_usage_bar.dart';

void main() {
  testWidgets('usage help closes from the edge of the highlighted control', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [performanceModeProvider.overrideWithValue(true)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showUsageHelpDialog(
                  context,
                  title: 'Usage help',
                  description: 'Today resets at local midnight.',
                ),
                child: const Text('Open help'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open help'));
    await tester.pumpAndSettle();
    expect(find.text('Today resets at local midnight.'), findsOneWidget);
    final close = find.ancestor(
      of: find.text('Close'),
      matching: find.byType(InkWell),
    );
    final rect = tester.getRect(close);
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(tester.widget<InkWell>(close).highlightColor, isNotNull);
    await tester.tapAt(Offset(rect.right - 3, rect.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('Usage help'), findsNothing);
  });

  testWidgets('tiny usage paints a rounded dot from the reading start', (
    tester,
  ) async {
    for (final direction in TextDirection.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: direction,
            child: const Scaffold(
              body: Center(
                child: SizedBox(width: 100, child: ReplayUsageBar(value: .001)),
              ),
            ),
          ),
        ),
      );
      expect(
        find.byType(ReplayUsageBar),
        paints
          ..rrect()
          ..circle(x: 4, y: 4),
      );
    }
  });
}
