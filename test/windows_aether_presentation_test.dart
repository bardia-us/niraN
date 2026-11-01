import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/platform/native_models.dart';
import 'package:niran/core/theme/app_theme.dart';
import 'package:niran/core/widgets/country_flag_badge.dart';
import 'package:niran/core/widgets/psiphon_brand_icon.dart';
import 'package:niran/features/vpn/app_controller.dart';
import 'package:niran/features/vpn/home_screen.dart';
import 'package:niran/features/servers/servers_screen.dart';
import 'package:niran/main.dart';
import 'package:niran/features/servers/aether_profile_screen.dart';
import 'windows_aether_profile_ui_test.dart' show FakeAether, mount;

ServerInfo profile({String region = '', String name = 'Renamed preset'}) =>
    ServerInfo.fromMap({
      'id': 'aether',
      'name': name,
      'country': '',
      'protocol': 'AETHER',
      'transport': 'Aether',
      'security': 'Custom',
      'port': 0,
      'selected': true,
      'status': 'idle',
      'isCustom': true,
      'profileKind': 'aether',
      'psiphon': true,
      'psiphonRegion': region,
      'aetherProtocol': 'wg-over-masque',
    });

class _Controller extends AppController {
  _Controller(this.server, this.connection);
  final ServerInfo server;
  final ConnectionInfo connection;
  @override
  Future<AppSnapshot> build() async => AppSnapshot(
    servers: [server],
    connection: connection,
    settings: const NativeSettings(
      performanceModePrompted: true,
      themeMode: 'light',
      language: 'en',
    ),
  );
}

Future<void> home(
  WidgetTester tester,
  ServerInfo server,
  ConnectionInfo connection,
) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appControllerProvider.overrideWith(
          () => _Controller(server, connection),
        ),
      ],
      child: const NirangApp(),
    ),
  );
  await tester.pumpAndSettle();
}

List<String> flags(WidgetTester tester, Finder scope) => tester
    .widgetList<CountryFlagBadge>(
      find.descendant(of: scope, matching: find.byType(CountryFlagBadge)),
    )
    .map((f) => f.countryCode)
    .toList();
const observed = ConnectionInfo(
  state: 'connected',
  serverId: 'aether',
  publicIp: '192.0.2.1',
  publicCountry: 'DE',
  publicIpChecked: true,
);
void main() {
  for (final sample in [
    (200, 'green'),
    (201, 'yellow'),
    (400, 'yellow'),
    (401, 'red'),
  ]) {
    testWidgets('Home ping ${sample.$1} uses ${sample.$2}', (tester) async {
      await home(
        tester,
        profile().copyWith(ping: sample.$1, status: 'success'),
        observed,
      );
      final text = find.text('${sample.$1} ms');
      final context = tester.element(text);
      final expected = sample.$2 == 'green'
          ? context.semanticColors.success
          : sample.$2 == 'yellow'
          ? context.semanticColors.warning
          : Theme.of(context).colorScheme.error;
      expect(tester.widget<Text>(text).style?.color, expected);
    });
  }
  testWidgets(
    'Home automatic Psiphon shows verified exit flag and actual protocol',
    (tester) async {
      await home(tester, profile(), observed);
      final scope = find.byType(HomeScreen);
      expect(flags(tester, scope), contains('DE'));
      expect(find.text('WireGuard over MASQUE · Psiphon'), findsOneWidget);
    },
  );
  testWidgets(
    'manual Psiphon region wins over observed exit and misleading name flag',
    (tester) async {
      await home(
        tester,
        profile(region: 'NL', name: '🇫🇷 Renamed preset'),
        observed,
      );
      final codes = flags(tester, find.byType(HomeScreen));
      expect(codes, contains('NL'));
      expect(codes, isNot(contains('FR')));
      expect(codes, isNot(contains('DE')));
    },
  );
  for (final connection in [
    const ConnectionInfo(
      state: 'disconnected',
      serverId: 'aether',
      publicIp: '192.0.2.1',
      publicCountry: 'DE',
      publicIpChecked: true,
    ),
    const ConnectionInfo(
      state: 'connected',
      serverId: 'another',
      publicIp: '192.0.2.1',
      publicCountry: 'DE',
      publicIpChecked: true,
    ),
    const ConnectionInfo(
      state: 'connected',
      serverId: 'aether',
      publicIp: '192.0.2.1',
      publicCountry: 'DE',
      publicIpChecked: false,
    ),
  ]) {
    testWidgets(
      'automatic country ignores stale or unverified exit: ${connection.state}/${connection.serverId}/${connection.publicIpChecked}',
      (tester) async {
        await home(tester, profile(), connection);
        expect(flags(tester, find.byType(HomeScreen)), isNot(contains('DE')));
      },
    );
  }
  testWidgets(
    'Servers shows configured flag before Psiphon mark and real protocol',
    (tester) async {
      final server = profile(region: 'NL');
      await mount(
        tester,
        ProviderScope(
          overrides: [
            appControllerProvider.overrideWith(
              () => _Controller(server, observed),
            ),
          ],
          child: const Scaffold(body: ServersScreen()),
        ),
      );
      final scope = find.byType(ServersScreen);
      expect(flags(tester, scope), contains('NL'));
      expect(find.text('WireGuard over MASQUE · Psiphon'), findsOneWidget);
      final flag = find.descendant(
        of: scope,
        matching: find.byType(CountryFlagBadge),
      );
      final brand = find.descendant(
        of: scope,
        matching: find.byType(PsiphonBrandIcon),
      );
      expect(tester.getCenter(flag).dx, lessThan(tester.getCenter(brand).dx));
    },
  );
  testWidgets(
    'Psiphon region picker includes country flags next to country names',
    (tester) async {
      await mount(
        tester,
        AetherProfileScreen(backend: FakeAether(values: {'psiphon': 'chain'})),
      );
      final mode = find.byKey(const ValueKey('aether-psiphon'));
      await tester.ensureVisible(mode);
      await tester.tap(mode);
      await tester.pumpAndSettle();

      final region = find.byKey(const ValueKey('aether-psiphonRegion'));
      await tester.ensureVisible(region);
      await tester.tap(region);
      await tester.pumpAndSettle();
      final row = find.ancestor(
        of: find.text('Germany'),
        matching: find.byType(ListTile),
      );
      expect(
        find.descendant(of: row, matching: find.byType(CountryFlagBadge)),
        findsOneWidget,
      );
    },
  );
}
