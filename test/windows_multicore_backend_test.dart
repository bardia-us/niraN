import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/aether/windows_aether_arguments.dart';
import 'package:niran/platform/windows/aether/windows_aether_options.dart';
import 'package:niran/platform/windows/windows_platform_backend.dart';
import 'package:niran/platform/windows/windows_native_host.dart';

class _Host implements WindowsNativeHostApi {
  int encrypted = 0;
  @override
  Future<String> protectData(String value) async {
    encrypted++;
    return base64Encode(utf8.encode(value));
  }

  @override
  Future<String> unprotectData(String value) async =>
      utf8.decode(base64Decode(value));
  @override
  dynamic noSuchMethod(Invocation call) =>
      throw StateError('Unexpected native call: ${call.memberName}');
}

void main() {
  test('legacy Aether exit rules are ignored and never reach the core', () {
    final options = WindowsAetherOptions.fromJson({
      'protocol': 'masque',
      'exitLocation': 'DE,SE',
      'masqueSni': 'example.com',
    });
    expect(options.toJson().containsKey('exitLocation'), false);
    final args = WindowsAetherArguments.build(options, 10808);
    expect(args, isNot(contains('--exit-loc')));
    expect(args[args.indexOf('--masque-sni') + 1], 'example.com');
  });
  test(
    'safe Aether metadata includes actual protocol and configured Psiphon country',
    () async {
      final dir = await Directory.systemTemp.createTemp('niran-aether-label-');
      final backend = WindowsPlatformBackend(
        host: _Host(),
        dataDirectory: dir,
        autoStartCore: false,
      );
      try {
        for (final mode in ['wg', 'masque', 'gool', 'mim', 'wg-over-masque']) {
          final saved = await backend.saveAetherProfile(
            name: 'Renamable preset',
            values: {
              'protocol': mode,
              'psiphon': 'chain',
              'psiphonRegion': 'DE',
            },
          );
          final row =
              (saved['servers'] as List).singleWhere(
                    (r) => r['id'] == saved['id'],
                  )
                  as Map;
          expect(row['aetherProtocol'], mode);
          expect(row['country'], 'DE');
          expect(row.containsKey('payload'), false);
        }
        final only = await backend.saveAetherProfile(
          name: 'Renamed',
          values: {'psiphon': 'only', 'psiphonRegion': ''},
        );
        final row =
            (only['servers'] as List).singleWhere((r) => r['id'] == only['id'])
                as Map;
        expect(row['aetherProtocol'], 'psiphon');
        expect(row['country'], '');
        final off = await backend.saveAetherProfile(
          name: 'No Psiphon',
          values: {'psiphon': 'off', 'psiphonRegion': 'DE'},
        );
        expect(
          (off['servers'] as List).singleWhere(
            (r) => r['id'] == off['id'],
          )['country'],
          '',
        );
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'local Aether persists protected payload, safe metadata and edit without native connection',
    () async {
      final dir = await Directory.systemTemp.createTemp('niran-local-aether-');
      addTearDown(() => dir.delete(recursive: true));
      final host = _Host();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: dir,
        autoStartCore: false,
      );
      final saved = await backend.saveAetherProfile(
        name: 'Private Aether',
        values: {'protocol': 'wg', 'carrier': 'udp', 'psiphon': 'off'},
      );
      final id = saved['id'] as String;
      final record = (saved['servers'] as List).single as Map;
      expect(record['origin'], 'local');
      expect(record['infoAllowed'], false);
      expect(record.containsKey('payload'), false);
      final read = await backend.getAetherProfile(id);
      expect((read['values'] as Map)['protocol'], 'wg');
      final file = File('${dir.path}/aether-profiles.json');
      final stored = await file.readAsString();
      expect(jsonDecode(stored)['format'], 'dpapi-v1');
      expect(stored.contains('Private Aether'), false);
      expect(host.encrypted, 1);
      await backend.saveAetherProfile(
        id: id,
        name: 'Renamed',
        values: Map<String, Object?>.from(read['values'] as Map),
      );
      expect((await backend.getAetherProfile(id))['name'], 'Renamed');
      expect(host.encrypted, 2);
      await expectLater(
        backend.updateServerProfile(id, {'sni': 'should-not-apply'}),
        throwsA(anything),
      );
    },
  );
  test('failed protected storage leaves no half-created profile', () async {
    final dir = await Directory.systemTemp.createTemp('niran-local-fail-');
    addTearDown(() => dir.delete(recursive: true));
    final backend = WindowsPlatformBackend(
      host: _FailHost(),
      dataDirectory: dir,
      autoStartCore: false,
    );
    await expectLater(
      backend.saveAetherProfile(name: 'Fails', values: {'protocol': 'masque'}),
      throwsStateError,
    );
    expect(await File('${dir.path}/aether-profiles.json').exists(), false);
  });
}

class _FailHost extends _Host {
  @override
  Future<String> protectData(String value) async =>
      throw StateError('DPAPI failed');
}
