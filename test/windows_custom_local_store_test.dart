import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_custom_profile.dart';
import 'package:niran/platform/windows/windows_native_host.dart';
import 'package:niran/platform/windows/windows_platform_backend.dart';
import 'package:niran/core/registration/device_registration.dart';
import 'package:niran/platform/windows/windows_subscription_parser.dart';

final class _Host implements WindowsNativeHostApi {
  @override
  Future<Map<dynamic, dynamic>> getBuildConfig() async => {
    'appVersion': 'test',
  };
  @override
  Future<bool> recoverSystemProxy() async => false;
  @override
  Future<String> getSystemProxyState(int port) async => 'clear';
  @override
  Future<String> protectData(String value) async =>
      base64Encode(utf8.encode(value));
  @override
  Future<String> unprotectData(String value) async =>
      utf8.decode(base64Decode(value));
  @override
  dynamic noSuchMethod(Invocation call) =>
      throw StateError('Unexpected native call: ${call.memberName}');
}

final class _Remote implements RemoteAccessController {
  String body = 'vless://id@example.com:443#Subscription';
  @override
  Future<void> requireAllowed() async {}
  @override
  Future<RemoteSubscription> fetchSubscription() async =>
      RemoteSubscription(utf8.encode(body), null);
}

String _protect(Object value) => jsonEncode({
  'format': 'dpapi-v1',
  'payload': base64Encode(utf8.encode(jsonEncode(value))),
});
WindowsPlatformBackend _backend(Directory dir, _Remote remote) =>
    WindowsPlatformBackend(
      host: _Host(),
      dataDirectory: dir,
      remoteAccess: remote,
      autoStartCore: false,
      startupReady: Completer<void>().future,
    );
Future<void> _seedSubscription(Directory dir) async {
  final record = const WindowsSubscriptionParser()
      .parse('vless://id@example.com:443#Original')
      .single;
  await File('${dir.path}/subscription-cache.json').writeAsString(
    _protect({
      'servers': [record.toPrivateJson()],
      'usage': {},
      'lastUpdated': 1,
    }),
  );
}

WindowsCustomProfile _local() =>
    const WindowsCustomProfileCodec().fromAetherPayload(
      '{"protocol":"masque"}',
      id: 'local_keep',
      name: 'Owner profile',
    );
void main() {
  test(
    'damaged encrypted local store does not abort bootstrap or overwrite original on save',
    () async {
      final dir = await Directory.systemTemp.createTemp('niran-local-damaged-');
      addTearDown(() => dir.delete(recursive: true));
      await _seedSubscription(dir);
      final file = File('${dir.path}/aether-profiles.json');
      const damaged = '{"format":"dpapi-v1","payload":"damaged-original"}';
      await file.writeAsString(damaged);
      final backend = _backend(dir, _Remote());
      final state = await backend.initialize();
      expect((state['servers'] as List).single['name'], 'Original');
      expect(await file.readAsString(), damaged);
      await expectLater(
        backend.saveAetherProfile(name: 'New', values: {'protocol': 'masque'}),
        throwsA(anything),
      );
      expect(await file.readAsString(), damaged);
    },
  );
  test(
    'interrupted local write recovers backup and selected local id',
    () async {
      final dir = await Directory.systemTemp.createTemp('niran-local-backup-');
      addTearDown(() => dir.delete(recursive: true));
      final profile = _local();
      await File(
        '${dir.path}/aether-profiles.json.bak',
      ).writeAsString(_protect([profile.toPrivateJson()]));
      await File('${dir.path}/state.json').writeAsString(
        jsonEncode({
          'selectedId': 'custom_local_keep',
          'settings': {},
          'openCount': 4,
        }),
      );
      final backend = _backend(dir, _Remote());
      final state = await backend.initialize();
      final local = (state['servers'] as List).single as Map;
      expect(local['id'], 'custom_local_keep');
      expect(local['selected'], true);
      expect(local['origin'], 'local');
      expect(
        (await backend.getAetherProfile('custom_local_keep'))['name'],
        'Owner profile',
      );
      expect(await File('${dir.path}/aether-profiles.json').exists(), true);
    },
  );
  test(
    'subscription cannot impersonate local id and refresh caches remain disjoint',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'niran-local-collision-',
      );
      addTearDown(() => dir.delete(recursive: true));
      await _seedSubscription(dir);
      final localFile = File('${dir.path}/aether-profiles.json');
      await localFile.writeAsString(_protect([_local().toPrivateJson()]));
      final remote = _Remote();
      final backend = _backend(dir, remote);
      await backend.initialize();
      final cache = File('${dir.path}/subscription-cache.json');
      final before = await cache.readAsString();
      final localBefore = await localFile.readAsString();
      final impostor = const WindowsCustomProfileCodec().fromAetherPayload(
        '{"protocol":"wg","carrier":"udp"}',
        id: 'local_keep',
        name: 'Subscription impostor',
      );
      remote.body = const WindowsCustomProfileCodec().encode(impostor);
      await expectLater(backend.refreshSubscription(), throwsA(anything));
      expect(await cache.readAsString(), before);
      expect(await localFile.readAsString(), localBefore);
      expect(
        (await backend.getAetherProfile('custom_local_keep'))['name'],
        'Owner profile',
      );
      remote.body = 'vless://id2@new.example:443#Refreshed';
      final result = await backend.refreshSubscription();
      expect(result['servers'], hasLength(2));
      final stored = jsonDecode(await cache.readAsString()) as Map;
      final clear =
          jsonDecode(utf8.decode(base64Decode(stored['payload'] as String)))
              as Map;
      expect(
        (clear['servers'] as List).map((v) => v['id']),
        isNot(contains('custom_local_keep')),
      );
      final restarted = await _backend(dir, _Remote()).initialize();
      expect(
        (restarted['servers'] as List).where(
          (v) => v['id'] == 'custom_local_keep',
        ),
        hasLength(1),
      );
      expect(
        (restarted['servers'] as List).where((v) => v['name'] == 'Refreshed'),
        hasLength(1),
      );
    },
  );
}
