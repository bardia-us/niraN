import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Replays the visual fill only; the subscription's actual usage never changes.
class ReplayUsageBar extends StatefulWidget {
  const ReplayUsageBar({required this.value, super.key});
  final double value;
  @override
  State<ReplayUsageBar> createState() => _ReplayUsageBarState();
}

class _ReplayUsageBarState extends State<ReplayUsageBar>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
    value: 1,
  );
  void _replay() {
    if (MediaQuery.disableAnimationsOf(context)) return;
    _motion.forward(from: 0);
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final direction = Directionality.of(context);
    return Semantics(
      button: true,
      value: '${(widget.value * 100).round()}%',
      child: InkWell(
        onTap: _replay,
        borderRadius: BorderRadius.circular(8),
        child: AnimatedBuilder(
          animation: _motion,
          builder: (context, _) {
            final fraction = MediaQuery.disableAnimationsOf(context)
                ? 1.0
                : Curves.easeOutCubic.transform(_motion.value);
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: SizedBox(
                width: double.infinity,
                height: 8 + 4 * (1 - fraction),
                child: CustomPaint(
                  painter: _UsageCapsule(
                    fraction: widget.value * fraction,
                    color: colors.primary,
                    trackColor: colors.secondaryContainer,
                    direction: direction,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _UsageCapsule extends CustomPainter {
  const _UsageCapsule({
    required this.fraction,
    required this.color,
    required this.trackColor,
    required this.direction,
  });

  final double fraction;
  final Color color;
  final Color trackColor;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final height = math.min(size.height, size.width);
    final radius = height / 2;
    final top = (size.height - height) / 2;
    final cap = Radius.circular(radius);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, top, size.width, height), cap),
      Paint()..color = trackColor,
    );
    if (fraction <= 0) return;

    // Preserve the painted area ratio even when the fill is smaller than a cap.
    final capArea = math.pi * radius * radius;
    final area =
        (height * (size.width - height) + capArea) * fraction.clamp(0.0, 1.0);
    final paint = Paint()..color = color;
    canvas.save();
    if (direction == TextDirection.rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    if (area <= capArea) {
      canvas.drawCircle(
        Offset(radius, size.height / 2),
        math.sqrt(area / math.pi),
        paint,
      );
    } else {
      final width = height + (area - capArea) / height;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, top, width, height), cap),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_UsageCapsule oldDelegate) =>
      oldDelegate.fraction != fraction ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.direction != direction;
}
