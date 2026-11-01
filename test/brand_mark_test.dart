import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/widgets/brand_mark.dart';
import 'package:niran/core/widgets/startup_loading.dart';

void main() {
  testWidgets(
    'startup brand is painted in the first frame without image decoding',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StartupLoadingScreen(stage: StartupStage.device),
        ),
      );
      final mark = find.byType(BrandMark);
      expect(mark, findsOneWidget);
      expect(
        find.descendant(of: mark, matching: find.byType(CustomPaint)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: mark, matching: find.byType(Image)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
