import 'package:flutter/material.dart';
import 'clay_surface.dart';
import 'interactive_depth.dart';

/// One material surface and one feedback transform; the inner control never
/// paints a second border, filled background or hover overlay.
class ClayActionButton extends StatelessWidget {
  const ClayActionButton({
    required this.icon,
    required this.onPressed,
    this.label,
    this.selected = false,
    super.key,
  });
  final IconData icon;
  final VoidCallback? onPressed;
  final String? label;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final radius = label == null ? 22.0 : 14.0;
    return InteractiveDepth(
      enabled: onPressed != null,
      tiltEnabled: false,
      hoverLift: 3,
      radius: radius,
      child: ClaySurface(
        radius: radius,
        selected: selected,
        child: TextButton.icon(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            backgroundColor: Colors.transparent,
            overlayColor: Colors.transparent,
            shadowColor: Colors.transparent,
            elevation: 0,
            side: BorderSide.none,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            minimumSize: Size(label == null ? 44 : 0, 48),
            padding: EdgeInsets.symmetric(horizontal: label == null ? 10 : 16),
          ),
          icon: Icon(icon, size: 19),
          label: label == null
              ? const SizedBox.shrink()
              : Text(label!, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }
}
