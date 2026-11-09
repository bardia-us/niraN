import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/localization/app_strings.dart';
import 'package:niran/core/platform/native_models.dart';
import 'package:niran/core/platform/platform_backend.dart';
import 'package:niran/core/widgets/clay_surface.dart';
import 'package:niran/core/widgets/clay_action_button.dart';
import 'package:niran/features/servers/aether_profile_screen.dart';
import 'package:niran/features/servers/servers_screen.dart';
import 'package:niran/features/vpn/app_controller.dart';
import 'package:niran/platform/windows/aether/windows_aether_options.dart';

ServerInfo server(String id, {bool aether = false, String origin = 'local'}) =>
    ServerInfo(
      id: id,
      name: id,
      country: 'DE',
      protocol: aether ? 'AETHER' : 'VLESS',
      transport: '',
      security: '',
      port: 443,
      selected: id == 's1',
      status: 'idle',
      profileKind: aether ? 'aether' : 'uri',
      origin: origin,
    );

class FakeAether implements NiranAetherBackend {
  FakeAether({this.values = const {}});
  final Map<String, Object?> values;
  Map<String, Object?>? saved;
  String? savedId;
  int preparations = 0;
  Map<String, Object?>? scan;

  @override
  Future<Map<dynamic, dynamic>> getAetherProfile(String id) async => {
    'name': id,
    'values': values,
  };
  @override
  Future<Map<dynamic, dynamic>> saveAetherProfile({
    String? id,
    required String name,
    required Map<String, Object?> values,
  }) async {
    WindowsAetherOptions.fromJson(values);
    saved = {...values, 'name': name};
    savedId = id;
    return {'id': id ?? 'created'};
  }

  @override
  Future<Map<dynamic, dynamic>> prepareAetherProfile(
    String id, {
    bool rescan = false,
  }) async {
    preparations++;
    return {'state': 'prepared', if (scan != null) 'scan': scan};
  }

  @override
  Future<Map<dynamic, dynamic>> renewAetherIdentity(String id) async => {
    'state': 'prepared',
  };
  @override
  Future<bool> cancelAetherPreparation() async => true;
}

class FakeDraftAether extends FakeAether implements NiranAetherDraftBackend {
  Map<String, Object?>? scanned;
  @override
  Future<Map<dynamic, dynamic>> scanAetherDraft({
    required String previewId,
    required Map<String, Object?> values,
  }) async {
    scanned = Map.of(values);
    return {
      'state': 'prepared',
      'scan': {
        'endpoint': '162.159.192.1:443',
        'innerEndpoint': '162.159.193.1:443',
      },
    };
  }
}

class FakeSuggestionAether extends FakeAether
    implements NiranAetherSuggestionBackend {
  String endpoint = '162.159.192.1:443';
  int reads = 0;

  @override
  Future<Map<dynamic, dynamic>> getAetherEndpointSuggestion(
    Map<String, Object?> values,
  ) async {
    reads++;
    return {
      'available': true,
      'kind': 'wifi',
      'at': 1,
      'endpoints': {'endpoint': endpoint},
    };
  }
}

class PendingDraftAether extends FakeDraftAether {
  final pending = Completer<Map<dynamic, dynamic>>();
  int cancellations = 0;
  @override
  Future<Map<dynamic, dynamic>> scanAetherDraft({
    required String previewId,
    required Map<String, Object?> values,
  }) => pending.future;
  @override
  Future<bool> cancelAetherPreparation() async {
    cancellations++;
    if (!pending.isCompleted) pending.complete({'state': 'prepared'});
    return true;
  }
}

class FakeServers extends AppController {
  final List<(int, int)> reorders = [];
  @override
  Future<AppSnapshot> build() async => AppSnapshot(
    servers: [server('s1'), server('a', aether: true), server('s2')],
  );
  @override
  Future<void> reorderServers(int oldIndex, int newIndex) async {
    reorders.add((oldIndex, newIndex));
  }
}

Future<void> mount(
  WidgetTester tester,
  Widget child, {
  String language = 'en',
}) async {
  tester.view.physicalSize = const Size(1100, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appControllerProvider.overrideWith(FakeServers.new)],
      child: MaterialApp(
        locale: Locale(language),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: const [AppStrings.delegate],
        home: child,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> choose(WidgetTester tester, String key, String value) async {
  final finder = find.byKey(ValueKey('aether-$key'));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
  await tester.tap(find.text(value).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'endpoint suggestion rechecks and edits the draft without saving',
    (tester) async {
      final backend = FakeSuggestionAether();
      await mount(tester, AetherProfileScreen(backend: backend));
      final tile = find.byKey(const ValueKey('aether-endpoint-suggestion'));
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      final apply = find.byKey(const ValueKey('aether-apply-suggestion'));
      await tester.ensureVisible(apply);
      backend.endpoint = '162.159.193.1:443';
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(backend.reads, 2);
      expect(backend.saved, isNull);
      final field = find.byKey(const ValueKey('aether-endpoint'));
      expect(tester.widget<TextFormField>(field).controller!.text, isEmpty);
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextFormField>(field).controller!.text,
        backend.endpoint,
      );
      expect(backend.saved, isNull);
    },
  );
  testWidgets(
    'protocol changes retain separate endpoint history across save/reopen',
    (tester) async {
      final backend = FakeAether(
        values: {'protocol': 'masque', 'endpoint': '162.159.192.1:443'},
      );
      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AetherProfileScreen(
                    server: server('a', aether: true),
                    backend: backend,
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await choose(tester, 'protocol', 'WireGuard (WARP)');
      final endpoint = find.byKey(const ValueKey('aether-endpoint'));
      await tester.ensureVisible(endpoint);
      expect(tester.widget<TextFormField>(endpoint).controller!.text, '');
      await tester.enterText(endpoint, '162.159.193.1:2408');
      await choose(tester, 'protocol', 'MASQUE (Aether)');
      expect(
        tester.widget<TextFormField>(endpoint).controller!.text,
        '162.159.192.1:443',
      );
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      expect((backend.saved?['endpointHistory'] as Map)['wg'], {
        'endpoint': '162.159.193.1:2408',
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(
        tester,
        AetherProfileScreen(
          server: server('a', aether: true),
          backend: FakeAether(values: {...backend.saved!}..remove('name')),
        ),
      );
      await choose(tester, 'protocol', 'WireGuard (WARP)');
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('aether-endpoint')),
            )
            .controller!
            .text,
        '162.159.193.1:2408',
      );
    },
  );

  testWidgets(
    'MASQUE fingerprint is editable, saved and disabled for plain WireGuard',
    (tester) async {
      final backend = FakeAether();
      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AetherProfileScreen(backend: backend),
                ),
              ),
              child: const Text('Open editor'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();
      expect(find.text('Native (BoringSSL)'), findsOneWidget);
      await choose(tester, 'fingerprint', 'Firefox');
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      expect(backend.saved?['fingerprint'], 'firefox');
      await mount(tester, AetherProfileScreen(backend: FakeAether()));
      await choose(tester, 'protocol', 'WireGuard (WARP)');
      final choice = find.byKey(const ValueKey('aether-fingerprint'));
      await tester.ensureVisible(choice);
      expect(tester.widget<ListTile>(choice).enabled, false);
    },
  );

  testWidgets('Scan becomes Cancel in the same single-surface footer button', (
    tester,
  ) async {
    final backend = PendingDraftAether();
    await mount(tester, AetherProfileScreen(backend: backend));
    final scan = find.byKey(const ValueKey('aether-prepare'));
    expect(
      find.descendant(of: scan, matching: find.byType(ClaySurface)),
      findsOneWidget,
    );
    final button = tester.widget<TextButton>(
      find.descendant(of: scan, matching: find.byType(TextButton)),
    );
    expect(button.style!.side!.resolve({WidgetState.hovered}), BorderSide.none);
    await tester.tap(scan);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Cancel scan'), findsOneWidget);
    expect(find.text('Scan IP'), findsNothing);
    await tester.tap(scan);
    await tester.pumpAndSettle();
    expect(backend.cancellations, 1);
    expect(find.text('Scan IP'), findsOneWidget);
    expect(backend.saved, isNull);
  });
  testWidgets('Aether drag proxy never crosses its group header', (
    tester,
  ) async {
    await mount(tester, const Scaffold(body: ServersScreen()));
    final row = find.byKey(const ValueKey('server-row-a'));
    final header = find.byKey(const ValueKey('server-group-toggle-aether'));
    final pointer = await tester.startGesture(tester.getCenter(row));
    await tester.pump(const Duration(milliseconds: 650));
    await pointer.moveBy(const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(row).top,
      greaterThanOrEqualTo(tester.getRect(header).bottom - 1),
    );
    await pointer.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'new unsaved draft scans without saving and keeps Scan/Save pinned',
    (tester) async {
      final backend = FakeDraftAether();
      await mount(tester, AetherProfileScreen(backend: backend));
      await choose(tester, 'protocol', 'MASQUE-in-MASQUE');
      final scan = find.byKey(const ValueKey('aether-prepare'));
      expect(tester.widget<ClayActionButton>(scan).onPressed, isNotNull);
      await tester.tap(scan);
      await tester.pumpAndSettle();
      expect(backend.scanned?['protocol'], 'mim');
      expect(backend.saved, isNull);
      expect(find.byKey(const ValueKey('aether-scan-result')), findsOneWidget);
      expect(find.byKey(const ValueKey('aether-apply-scan')), findsNothing);
      await tester.pumpAndSettle();
      expect(backend.saved, isNull);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(tester.getRect(scan).bottom, greaterThan(1450));
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      expect(backend.saved?['outerEndpoint'], '162.159.192.1:443');
      expect(backend.saved?['innerEndpoint'], '162.159.193.1:443');
    },
  );

  testWidgets(
    'all five modes are available without Advanced and actions stay together at top',
    (tester) async {
      await mount(tester, AetherProfileScreen(backend: FakeAether()));
      final save = find.byKey(const ValueKey('aether-save'));
      final scan = find.byKey(const ValueKey('aether-prepare'));
      expect(tester.getRect(save).bottom, greaterThan(1450));
      expect(tester.getCenter(scan).dx, lessThan(tester.getCenter(save).dx));
      expect(
        (tester.getRect(save).top - tester.getRect(scan).top).abs(),
        lessThan(8),
      );
      expect(tester.getSize(save).width, lessThan(240));
      await tester.tap(find.byKey(const ValueKey('aether-protocol')));
      await tester.pumpAndSettle();
      expect(find.text('WARP-in-WARP'), findsOneWidget);
      expect(find.text('MASQUE-in-MASQUE'), findsOneWidget);
    },
  );

  testWidgets(
    'advanced exposes five modes and WG clears stale HTTP carrier before safe save',
    (tester) async {
      final backend = FakeAether(
        values: {
          'protocol': 'masque',
          'carrier': 'h2',
          'dns': '1.1.1.1',
          'ech': true,
          'fingerprint': 'chrome',
          'fragment': true,
          'masqueSni': 'cloudflare.com',
          'endpoint': '162.159.192.1:443',
          'psiphon': 'reverse',
        },
      );
      await mount(
        tester,
        AetherProfileScreen(
          server: server('a', aether: true),
          backend: backend,
        ),
      );
      await tester.pumpAndSettle();
      await choose(tester, 'protocol', 'WARP-in-WARP');
      expect(
        find.byKey(const ValueKey('aether-outer-endpoint')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('aether-inner-endpoint')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('aether-carrier')))
            .enabled,
        false,
      );
      expect(find.text('UDP'), findsOneWidget);
      expect(
        tester
            .widget<ClayActionButton>(
              find.byKey(const ValueKey('aether-prepare')),
            )
            .onPressed,
        isNull,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('aether-save')));
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      expect(backend.saved?['protocol'], 'gool');
      expect(backend.saved?['carrier'], 'udp');
      expect(backend.saved?['dns'], '1.1.1.1');
      expect(backend.saved?['ech'], false);
      expect(backend.saved?['fragment'], false);
      expect(backend.saved?['fingerprint'], 'native');
      expect(backend.saved?.containsKey('masqueSni'), false);
      expect(backend.saved?['endpoint'], '');
      expect(backend.saved?['outerEndpoint'], '');
      expect(backend.saved?['innerEndpoint'], '');
      expect(backend.saved?['psiphon'], 'chain');
      expect(backend.preparations, 0);
    },
  );

  testWidgets(
    'MASQUE stacked mode exposes inner outer endpoints and validates input',
    (tester) async {
      final backend = FakeAether();
      await mount(tester, AetherProfileScreen(backend: backend));
      await tester.pumpAndSettle();
      await choose(tester, 'protocol', 'MASQUE-in-MASQUE');
      await tester.enterText(
        find.byKey(const ValueKey('aether-outer-endpoint')),
        'not-an-ip:443',
      );
      await tester.ensureVisible(find.byKey(const ValueKey('aether-save')));
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      expect(backend.saved, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('aether-outer-endpoint')),
        '[2606:4700::1]:443',
      );
      await tester.enterText(
        find.byKey(const ValueKey('aether-inner-endpoint')),
        '162.159.192.1:443',
      );
      await tester.ensureVisible(find.byKey(const ValueKey('aether-save')));
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      expect(backend.saved?['outerEndpoint'], '[2606:4700::1]:443');
      expect(backend.saved?['innerEndpoint'], '162.159.192.1:443');
      expect(backend.saved?['protocol'], 'mim');
    },
  );

  testWidgets('subscription preset requires a local copy before editing', (
    tester,
  ) async {
    final backend = FakeAether(values: {'protocol': 'wg', 'carrier': 'udp'});
    await mount(
      tester,
      AetherProfileScreen(
        server: server('preset', aether: true, origin: 'subscription'),
        backend: backend,
      ),
    );
    expect(find.byKey(const ValueKey('aether-save')), findsNothing);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('aether-name')))
          .enabled,
      false,
    );
    await tester.tap(find.byKey(const ValueKey('aether-create-copy')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('aether-name')),
      'Local copy',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('aether-save')));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('aether-save')),
        matching: find.byType(ClaySurface),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('aether-save')));
    await tester.pumpAndSettle();
    expect(backend.savedId, isNull);
    expect(backend.saved?['name'], 'Local copy');
  });

  testWidgets(
    'scan automatically fills endpoints without silently saving the profile',
    (tester) async {
      final backend = FakeAether(values: {'protocol': 'mim', 'carrier': 'h2'})
        ..scan = {
          'endpoint': '162.159.192.1:443',
          'innerEndpoint': '162.159.193.1:443',
        };
      await mount(
        tester,
        AetherProfileScreen(
          server: server('a', aether: true),
          backend: backend,
        ),
      );
      await tester.ensureVisible(find.byKey(const ValueKey('aether-prepare')));
      await tester.tap(find.byKey(const ValueKey('aether-prepare')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('aether-scan-result')), findsOneWidget);
      expect(backend.saved, isNull);
      expect(find.byKey(const ValueKey('aether-apply-scan')), findsNothing);
      expect(backend.saved, isNull);
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('aether-outer-endpoint')),
            )
            .controller!
            .text,
        '162.159.192.1:443',
      );
      expect(find.byKey(const ValueKey('aether-scan-applied')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('aether-save')));
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      expect(backend.saved?['outerEndpoint'], '162.159.192.1:443');
      expect(backend.saved?['innerEndpoint'], '162.159.193.1:443');
    },
  );

  testWidgets(
    'subscription scan cannot be applied without an explicit local copy',
    (tester) async {
      final backend = FakeAether(
        values: {'protocol': 'masque', 'carrier': 'h2'},
      )..scan = {'endpoint': '162.159.192.1:443'};
      await mount(
        tester,
        AetherProfileScreen(
          server: server('preset', aether: true, origin: 'subscription'),
          backend: backend,
        ),
      );
      await tester.ensureVisible(find.byKey(const ValueKey('aether-prepare')));
      await tester.tap(find.byKey(const ValueKey('aether-prepare')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('aether-scan-result')), findsOneWidget);
      expect(find.byKey(const ValueKey('aether-apply-scan')), findsNothing);
      expect(backend.saved, isNull);
    },
  );

  testWidgets(
    'two collapsible groups retain stable IDs and map reorder past headers',
    (tester) async {
      final controller = FakeServers();
      await mount(
        tester,
        ProviderScope(
          overrides: [appControllerProvider.overrideWith(() => controller)],
          child: const Scaffold(body: ServersScreen()),
        ),
      );
      expect(find.text('Subscription (2)'), findsOneWidget);
      expect(find.text('Aether (1)'), findsOneWidget);
      expect(find.byKey(const ValueKey('aether-add')), findsOneWidget);
      final list = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      // ignore: deprecated_member_use
      list.onReorder!(1, 3);
      await tester.pumpAndSettle();
      expect(controller.reorders, [(0, 3)]);
      // ignore: deprecated_member_use
      list.onReorder!(1, 5);
      await tester.pumpAndSettle();
      expect(controller.reorders, hasLength(1));
      await tester.tap(
        find.byKey(const ValueKey('server-group-toggle-subscription')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('server-row-s1')), findsNothing);
      expect(find.byKey(const ValueKey('server-row-a')), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('server-group-toggle-subscription')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('server-row-s1')), findsOneWidget);
      expect(
        ProviderScope.containerOf(
          tester.element(find.byType(ServersScreen)),
        ).read(appControllerProvider).asData!.value.selectedServer?.id,
        's1',
      );
    },
  );
}
