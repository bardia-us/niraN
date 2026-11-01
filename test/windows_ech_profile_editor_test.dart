import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/localization/app_strings.dart';
import 'package:niran/core/platform/native_models.dart';
import 'package:niran/features/servers/server_profile_settings_screen.dart';
import 'package:niran/features/vpn/app_controller.dart';

const rawHelper = '  {\n "tag": "ech-helper",\n "protocol": "direct"\n}  ';

class _Controller extends AppController {
  Map<String, String>? profileUpdate;
  @override
  Future<AppSnapshot> build() async => const AppSnapshot();
  @override
  Future<void> updateServerProfile(
    String id,
    Map<String, String> values,
  ) async {
    profileUpdate = values;
  }
}

Widget _app(
  _Controller controller, {
  String raw = rawHelper,
  String ech = 'h2c://resolver.example/dns-query',
  String security = 'TLS',
  String language = 'en',
}) => ProviderScope(
  overrides: [appControllerProvider.overrideWith(() => controller)],
  child: MaterialApp(
    locale: Locale(language),
    supportedLocales: const [Locale('en'), Locale('fa')],
    localizationsDelegates: const [AppStrings.delegate],
    home: ServerProfileSettingsScreen(
      controller: controller,
      server: ServerInfo.fromMap({
        'id': 'sample',
        'name': 'Sample',
        'security': security,
        'echConfigList': ech,
        'echOutbound': raw,
      }),
    ),
  ),
);

void main() {
  testWidgets('multiline ECH editor preserves exact JSON text when saving', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Controller();
    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();
    final editor = find.byKey(const Key('profile-ech-outbound'));
    expect(editor, findsOneWidget);
    expect(tester.widget<TextField>(editor).controller!.text, rawHelper);
    expect(tester.widget<TextField>(editor).minLines, greaterThan(1));
    const edited = ' \n{"tag":"another-helper","protocol":"freedom"}\n ';
    await tester.enterText(editor, edited);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(controller.profileUpdate?['echOutbound'], edited);
  });

  for (final value in ['', '[]', '{"tag":"ech-helper"}']) {
    testWidgets('invalid ECH helper prevents saving: $value', (tester) async {
      tester.view.physicalSize = const Size(1200, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _Controller();
      await tester.pumpWidget(_app(controller, raw: value));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(controller.profileUpdate, isNull);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('profile-ech-outbound')))
            .decoration!
            .errorText,
        isNotNull,
      );
    });
  }

  testWidgets(
    'Reality keeps the TLS-only helper out of its editor and update',
    (tester) async {
      final controller = _Controller();
      await tester.pumpWidget(_app(controller, security: 'Reality'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('profile-ech-outbound')), findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(controller.profileUpdate?.containsKey('echOutbound'), false);
    },
  );
}
