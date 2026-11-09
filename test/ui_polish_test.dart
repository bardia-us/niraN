import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:niran/core/localization/app_strings.dart';
import 'package:niran/core/theme/app_theme.dart';
import 'package:niran/core/widgets/replay_usage_bar.dart';
import 'package:niran/core/platform/native_models.dart';
import 'package:niran/features/vpn/app_controller.dart';
import 'package:niran/features/vpn/home_screen.dart';
import 'package:niran/features/logs/logs_screen.dart';

import 'home_canvas_test.dart' show CanvasController;

class UsageController extends CanvasController {
  @override
  Future<AppSnapshot> build() async => (await super.build()).copyWith(
    usage: const SubscriptionUsage(used: 25, total: 100, remaining: 75),
  );
}

class LiveLogController extends CanvasController {
  void appendLog() {
    final snapshot = state.requireValue;
    state = AsyncData(
      snapshot.copyWith(
        logs: [
          ...snapshot.logs,
          LogEntry(DateTime(2026), 'info', 'Live fixture log'),
        ],
      ),
    );
  }
}

Future<void> mount(
  WidgetTester tester,
  Widget body, {
  bool usage = false,
  bool performanceMode = false,
  CanvasController? controller,
}) async {
  tester.view.physicalSize = const Size(1180, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        performanceModeProvider.overrideWithValue(performanceMode),
        appControllerProvider.overrideWith(
          () => controller ?? (usage ? UsageController() : CanvasController()),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(body: body),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final performanceMode in [false, true]) {
    testWidgets(
      'log bursts do not rebuild Home controls (performance: $performanceMode)',
      (tester) async {
        final controller = LiveLogController();
        await mount(
          tester,
          const HomeScreen(),
          controller: controller,
          performanceMode: performanceMode,
        );
        final controls = find.byKey(const Key('home-connection'));
        final before = tester.widget(controls);
        for (var i = 0; i < 10; i++) {
          controller.appendLog();
          await tester.pump();
          expect(tester.widget(controls), same(before));
        }
        expect(
          find.textContaining('Live fixture log', findRichText: true),
          findsWidgets,
        );
      },
    );
  }

  testWidgets(
    'Logs allows manual text selection instead of only selecting a row',
    (tester) async {
      await mount(tester, const LogsScreen());
      expect(find.byType(SelectionArea), findsWidgets);
    },
  );
  testWidgets('log ink is owned and clipped by its own row', (tester) async {
    await mount(tester, const LogsScreen());
    final text = find.text('Recorded event 29');
    final material = tester.widget<Material>(
      find.ancestor(of: text, matching: find.byType(Material)).first,
    );
    expect(material.clipBehavior, isNot(Clip.none));
  });
  testWidgets(
    'subscription summary has no internal scroll and replay returns to actual usage',
    (tester) async {
      await mount(tester, const HomeScreen(), usage: true);
      final tile = find.byKey(const Key('home-tile-subscription'));
      expect(
        find.descendant(of: tile, matching: find.byType(Scrollable)),
        findsNothing,
      );
      final progress = find.descendant(
        of: tile,
        matching: find.byType(ReplayUsageBar),
      );
      expect(tester.widget<ReplayUsageBar>(progress).value, .25);
      final width = tester.getSize(progress).width;
      const radius = Radius.circular(4);
      final track = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, width, 8),
        radius,
      );
      final fill = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, 8 + (width - 8) * .25 - 1.5 * math.pi, 8),
        radius,
      );
      final settled = paints
        ..rrect(rrect: track)
        ..rrect(rrect: fill);
      expect(progress, settled);
      await tester.tap(progress);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(progress, isNot(settled));
      await tester.pumpAndSettle();
      expect(progress, settled);
      expect(tester.takeException(), isNull);
    },
  );
}
