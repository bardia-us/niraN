import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/src/engine/stretch.dart';

void main() {
  for (final drag in [
    const Offset(40, 40),
    const Offset(-40, 40),
    const Offset(40, -40),
    const Offset(-40, -40),
    const Offset(40, 0),
    const Offset(0, 40),
  ]) {
    testWidgets('anchored lens preserves area and compresses across $drag', (
      tester,
    ) async {
      const key = ValueKey('lens');
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RawLiquidStretch(
              anchorStretch: true,
              stretchPixels: drag,
              anchorStretchIntensity: .65,
              anchorSquashFactor: .25,
              child: const SizedBox(key: key, width: 44, height: 44),
            ),
          ),
        ),
      );
      final matrix = tester.renderObject(find.byKey(key)).getTransformTo(null);
      final a = matrix.entry(0, 0),
          b = matrix.entry(0, 1),
          c = matrix.entry(1, 0),
          d = matrix.entry(1, 1);
      expect(a * d - b * c, closeTo(1, 1e-6));
      final u = drag / drag.distance;
      final v = Offset(-u.dy, u.dx);
      double transformed(Offset p) => math.sqrt(
        math.pow(a * p.dx + b * p.dy, 2) + math.pow(c * p.dx + d * p.dy, 2),
      );
      expect(transformed(u), greaterThan(1));
      expect(transformed(v), lessThan(1));
      expect(transformed(u), lessThanOrEqualTo(1.08));
    });
  }
}
