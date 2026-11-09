import 'package:flutter/material.dart';

import 'clay_surface.dart';
import 'glass_dialog.dart';

Future<void> showUsageHelpDialog(
  BuildContext context, {
  required String title,
  required String description,
}) async {
  await showNirangDialog<void>(
    context: context,
    builder: (dialogContext) {
      final overlay = Theme.of(dialogContext).colorScheme.onSurface;
      final closeLabel = MaterialLocalizations.of(
        dialogContext,
      ).closeButtonLabel;
      const radius = BorderRadius.all(Radius.circular(18));
      return NirangAlertDialog(
        title: Text(title),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(description),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: ClaySurface(
                radius: 18,
                child: Material(
                  color: Colors.transparent,
                  borderRadius: radius,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    borderRadius: radius,
                    hoverColor: overlay.withValues(alpha: .08),
                    highlightColor: overlay.withValues(alpha: .14),
                    onTap: () => Navigator.pop(dialogContext),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.close_rounded, size: 19),
                            const SizedBox(width: 7),
                            Flexible(child: Text(closeLabel)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}
