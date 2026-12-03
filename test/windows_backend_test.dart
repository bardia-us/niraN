import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_native_host.dart';
import 'package:niran/core/platform/platform_backend.dart';
import 'package:niran/platform/windows/windows_custom_profile.dart';
import 'package:niran/platform/windows/windows_platform_backend.dart';
import 'package:niran/platform/windows/windows_real_delay.dart';
import 'package:niran/platform/windows/windows_server_record.dart';
import 'package:niran/platform/windows/windows_subscription_parser.dart';
import 'package:niran/platform/windows/windows_xray_config_builder.dart';
import 'package:niran/core/registration/device_registration.dart';
import 'package:niran/platform/windows/windows_auto_start.dart';
import 'package:niran/platform/windows/windows_traffic.dart';

void main() {
  test(
    'failed automatic Core startup reports the saved selection and cause',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-select-port-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        localPortPreflight: (_) async =>
            throw PlatformException(code: 'port_in_use'),
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await expectLater(
          backend.selectServer('server'),
          throwsA(
            isA<SavedSelectionConnectionFailure>()
                .having(
                  (failure) => (failure.cause as PlatformException).code,
                  'reason',
                  'port_in_use',
                )
                .having(
                  (failure) => failure.servers.singleWhere(
                    (row) => row['id'] == 'server',
                  )['selected'],
                  'saved selection',
                  true,
                ),
          ),
        );
        expect(
          (await backend.initialize())['connection'],
          containsPair('state', 'error'),
        );
        expect(host.running, isFalse);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test('retries a Core version probe after a startup timeout', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niran-core-retry-',
    );
    final host = _FakeWindowsHost()
      ..coreVersionFailure = PlatformException(
        code: 'core_version',
        message: 'Xray Core version check timed out',
      );
    final backend = WindowsPlatformBackend(
      host: host,
      dataDirectory: directory,
      autoStartCore: false,
      remoteAccess: _AllowedRemoteAccess(),
      proxyReadinessProbe: (_) async {},
      localPortPreflight: (_) async {},
      trafficCounterQuery: () async => const TrafficCounters(0, 0),
    );
    try {
      await _seedConnectableServer(directory);
      final startupFailure = backend.events.firstWhere((event) {
        final data = event['data'];
        return event['type'] == 'logEntry' &&
            data is Map &&
            data['message'] ==
                'Background startup task failed: Xray Core version check timed out';
      });
      await backend.initialize();
      await startupFailure.timeout(const Duration(seconds: 2));
      host.coreVersionFailure = null;

      await backend.selectServer('server');

      expect(host.running, isTrue);
      expect(
        (await backend.initialize())['connection'],
        containsPair('state', 'connected'),
      );
    } finally {
      await backend.disconnect();
      await directory.delete(recursive: true);
    }
  });

  test('updates untouched Aether presets and adds WireGuard once', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niran-aether-presets-',
    );
    final host = _FakeWindowsHost();
    WindowsPlatformBackend backend() => WindowsPlatformBackend(
      host: host,
      dataDirectory: directory,
      autoStartCore: false,
      remoteAccess: _AllowedRemoteAccess(),
    );
    const codec = WindowsCustomProfileCodec();
    const legacyOptions = {
      'protocol': 'wg-over-masque',
      'scan': 'balanced',
      'ipFamily': 'v4',
      'carrier': 'h2',
      'outerEndpoint': '162.159.199.65:443',
      'psiphonMode': 'auto',
      'psiphonRegion': '',
    };
    final plain = codec.fromAetherPayload(
      jsonEncode({...legacyOptions, 'psiphon': 'off'}),
      id: 'local_builtin_plain',
      name: 'Aether',
    );
    final edited = codec.fromAetherPayload(
      jsonEncode({...legacyOptions, 'psiphon': 'chain'}),
      id: 'local_builtin_psiphon',
      name: 'My edited Psiphon',
    );
    final store = File('${directory.path}/aether-profiles.json');
    await store.writeAsString(
      jsonEncode({
        'format': 'dpapi-v1',
        'payload': await host.protectData(
          jsonEncode([plain.toPrivateJson(), edited.toPrivateJson()]),
        ),
      }),
    );
    final first = backend();
    final second = backend();
    try {
      await first.initialize();
      final updated = await first.getAetherProfile(
        'custom_local_builtin_plain',
      );
      expect(updated['values'], containsPair('protocol', 'masque'));
      expect(updated['values']['outerEndpoint'], anyOf(isNull, ''));
      final preserved = await first.getAetherProfile(
        'custom_local_builtin_psiphon',
      );
      expect(preserved['name'], 'My edited Psiphon');
      expect(preserved['values'], containsPair('protocol', 'wg-over-masque'));
      final wg = await first.getAetherProfile('custom_local_builtin_wireguard');
      expect(wg['name'], 'WireGuard');
      expect(wg['values'], containsPair('protocol', 'wg'));
      expect(wg['values'], containsPair('psiphon', 'off'));
      final reopened = await second.initialize();
      expect(
        (reopened['servers'] as List).where(
          (row) => row['id'] == 'custom_local_builtin_wireguard',
        ),
        hasLength(1),
      );
    } finally {
      await first.disconnect();
      await second.disconnect();
      await directory.delete(recursive: true);
    }
  });

  test(
    'local Aether order survives edit and reopening after reorder',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-aether-order-',
      );
      final host = _FakeWindowsHost();
      WindowsPlatformBackend makeBackend() => WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
      );
      List<String> ids(dynamic rows) =>
          (rows as List).map((row) => row['id'] as String).toList();
      final backend = makeBackend();
      try {
        await backend.initialize();
        final first = await backend.saveAetherProfile(
          name: 'First',
          values: {'protocol': 'masque'},
        );
        final second = await backend.saveAetherProfile(
          name: 'Second',
          values: {'protocol': 'masque'},
        );
        final initialOrder = ids(second['servers']);
        final edited = await backend.saveAetherProfile(
          id: first['id'] as String,
          name: 'Edited',
          values: {'protocol': 'masque'},
        );
        expect(ids(edited['servers']), initialOrder);
        final reordered = initialOrder.reversed.toList();
        await backend.reorderServers(reordered);
        final reopened = makeBackend();
        try {
          expect(ids((await reopened.initialize())['servers']), reordered);
        } finally {
          await reopened.disconnect();
        }
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'global latency completes ordinary subscription rows before slow custom probes',
    () async {
      final dir = await Directory.systemTemp.createTemp('niran-ping-order-');
      final backend = WindowsPlatformBackend(
        host: _FakeWindowsHost(),
        dataDirectory: dir,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        realDelayProbe: (_) async => 12,
      );
      final finished = <String>[];
      final sub = backend.events.listen((e) {
        if (e['type'] == 'serverPing' &&
            (e['data'] as Map)['status'] == 'success') {
          finished.add((e['data'] as Map)['id'] as String);
        }
      });
      try {
        await _seedCustomPreflightTarget(dir);
        await backend.initialize();
        await backend.pingAll();
        expect(finished, ['server', 'custom_preflight_target']);
      } finally {
        await sub.cancel();
        await backend.disconnect();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'cancelling a pending port preflight never starts its stale core',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'niran-cancel-before-start-',
      );
      final host = _FakeWindowsHost();
      final entered = Completer<void>();
      final gate = Completer<void>();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: dir,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {
          if (!entered.isCompleted) entered.complete();
          await gate.future;
        },
      );
      Future<void>? pending;
      try {
        await _seedConnectableServer(dir);
        await backend.initialize();
        pending = backend.connect('server');
        await entered.future.timeout(const Duration(seconds: 2));
        await backend.disconnect().timeout(const Duration(seconds: 2));
        gate.complete();
        await pending.timeout(const Duration(seconds: 2));
        expect(
          host.calls.where((v) => v == 'start' || v == 'startSingBox'),
          isEmpty,
        );
        expect(
          (await backend.initialize())['connection'],
          containsPair('state', 'disconnected'),
        );
      } finally {
        if (!gate.isCompleted) gate.complete();
        if (pending != null) await pending;
        await backend.disconnect();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'independent draft scan failure preserves saved profile and live pipeline and allows retry',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-draft-scan-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
        trafficCounterQuery: () async => const TrafficCounters(0, 0),
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.connect('server');
        final saved = await backend.saveAetherProfile(
          name: 'Kept',
          values: {'protocol': 'masque'},
        );
        final before = await File(
          '${directory.path}/aether-profiles.json',
        ).readAsBytes();
        final calls = List<String>.of(host.calls);
        for (var i = 0; i < 2; i++) {
          await expectLater(
            backend.scanAetherDraft(
              previewId: saved['id'] as String,
              values: {'protocol': 'mim'},
            ),
            throwsA(isA<FileSystemException>()),
          );
          expect(
            await File('${directory.path}/aether-profiles.json').readAsBytes(),
            before,
          );
          expect(host.calls, calls);
          expect(
            (await backend.initialize())['connection']['state'],
            'connected',
          );
        }
        expect(await backend.cancelAetherPreparation(), false);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  for (final fixture in [
    (
      label: 'JSON with ISO country code',
      body: '{"ip":"192.0.2.1","country":"Germany","country_code":"DE"}',
      ip: '192.0.2.1',
      country: 'DE',
    ),
    (label: 'plain IPv6', body: '2001:db8::1', ip: '2001:db8::1', country: ''),
    (
      label: 'invalid provider result',
      body: '{"ip":"invalid"}',
      ip: null,
      country: null,
    ),
  ]) {
    test('IP lookup completes for ${fixture.label}', () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-public-country-',
      );
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      proxy.listen((request) async {
        request.response.write(fixture.body);
        await request.response.close();
      });
      final backend = WindowsPlatformBackend(
        host: _FakeWindowsHost(),
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
        trafficCounterQuery: () async => const TrafficCounters(0, 0),
      );
      final checked = Completer<Map>();
      final subscription = backend.events.listen((event) {
        if (event['type'] == 'connectionState' &&
            (event['data'] as Map)['publicIpChecked'] == true &&
            !checked.isCompleted) {
          checked.complete(event['data'] as Map);
        }
      });
      try {
        await _seedConnectableServer(directory);
        final file = File('${directory.path}/state.json');
        final state = jsonDecode(await file.readAsString()) as Map;
        (state['settings'] as Map)['localHttpPort'] = proxy.port;
        (state['settings'] as Map)['ipCheckUrl'] = 'http://geoip.invalid/json';
        await file.writeAsString(jsonEncode(state));
        await backend.initialize();
        await backend.connect('server');
        final result = await checked.future.timeout(const Duration(seconds: 3));
        expect(result['publicIp'], fixture.ip);
        expect(result['publicCountry'], fixture.country);
      } finally {
        await subscription.cancel();
        await backend.disconnect();
        await proxy.close(force: true);
        await directory.delete(recursive: true);
      }
    });
  }

  test(
    'selection during background startup cannot start a second pipeline',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-startup-selection-race-',
      );
      final host = _FakeWindowsHost();
      final entered = Completer<void>();
      final gate = Completer<void>();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: true,
        remoteAccess: _AllowedRemoteAccess(),
        localPortPreflight: (_) async {},
        customCorePreflight: (_) async {},
        trafficCounterQuery: () async => const TrafficCounters(0, 0),
        proxyReadinessProbe: (_) async {
          if (!entered.isCompleted) entered.complete();
          await gate.future;
        },
      );
      Future<Object?>? selection;
      try {
        await _seedCustomPreflightTarget(directory);
        await backend.initialize();
        await entered.future.timeout(const Duration(seconds: 2));
        selection = backend
            .selectServer('custom_preflight_target')
            .then<Object?>((_) => null, onError: (Object e) => e);
        final result = await selection.timeout(
          const Duration(seconds: 1),
          onTimeout: () => TimeoutException('second startup was not rejected'),
        );
        expect(
          result,
          isA<PlatformException>().having((e) => e.code, 'busy code', 'busy'),
        );
        expect(host.calls.where((c) => c == 'start'), hasLength(1));
        final snapshot = await backend.initialize();
        expect(
          (snapshot['servers'] as List).singleWhere(
            (r) => r['id'] == 'server',
          )['selected'],
          true,
        );
      } finally {
        if (!gate.isCompleted) gate.complete();
        if (selection != null) {
          await selection.timeout(const Duration(seconds: 2));
        }
        for (var i = 0; i < 50; i++) {
          final snapshot = await backend.initialize();
          if ((snapshot['connection'] as Map)['state'] != 'connecting') break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'custom probes create their private parent and complete repeated pings',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-custom-repeat-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        realDelayProbe: (_) async => 123,
      );
      try {
        await _seedCustomPreflightTarget(directory);
        await backend.initialize();
        expect(await Directory('${directory.path}/probes').exists(), false);
        for (var attempt = 0; attempt < 2; attempt++) {
          await backend.pingServer('custom_preflight_target');
          final state = await backend.initialize();
          final row = (state['servers'] as List).singleWhere(
            (r) => r['id'] == 'custom_preflight_target',
          );
          expect(row['status'], 'success');
          expect(row['ping'], 123);
        }
        expect(host.calls.where((c) => c == 'startSpeedtest'), hasLength(2));
        expect(await Directory('${directory.path}/probes').list().length, 0);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'unavailable probe directory terminates Aether ping without stuck Testing',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-aether-ping-error-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
      );
      final events = <Map<dynamic, dynamic>>[];
      final subscription = backend.events.listen(events.add);
      try {
        final saved = await backend.saveAetherProfile(
          name: 'Aether',
          values: {'protocol': 'masque'},
        );
        await File('${directory.path}/probes').writeAsString('occupied');
        for (var attempt = 0; attempt < 2; attempt++) {
          await backend.pingServer(saved['id'] as String);
          final ping = events.lastWhere((e) => e['type'] == 'serverPing');
          expect((ping['data'] as Map)['status'], 'timeout');
        }
        expect(host.calls.where((c) => c == 'startSpeedtest'), isEmpty);
      } finally {
        await subscription.cancel();
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'manual custom ping reuses connected pipeline rather than starting a second tunnel',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-custom-connected-ping-',
      );
      final host = _FakeWindowsHost();
      var measurements = 0;
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
        customCorePreflight: (_) async {},
        realDelayProbe: (_) async {
          measurements++;
          return 91;
        },
        trafficCounterQuery: () async => const TrafficCounters(0, 0),
      );
      try {
        await _seedCustomPreflightTarget(directory);
        await backend.initialize();
        await backend.connect('custom_preflight_target');
        final before = List<String>.of(host.calls);
        for (var i = 0; i < 2; i++) {
          await backend.pingServer('custom_preflight_target');
        }
        expect(measurements, 2);
        expect(
          host.calls,
          before,
          reason:
              'Active profile ping must not launch/stop another core or reuse WARP identity',
        );
        expect(await Directory('${directory.path}/probes').exists(), false);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'failed custom native preflight preserves selected live server and validates repeated target selection',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-preflight-selection-',
      );
      final host = _FakeWindowsHost();
      var validations = 0;
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
        trafficCounterQuery: () async => const TrafficCounters(100, 100),
        customCorePreflight: (server) async {
          expect(server.id, 'custom_preflight_target');
          validations++;
          throw const FormatException('Unsupported private configuration');
        },
      );
      try {
        await _seedCustomPreflightTarget(directory);
        await backend.initialize();
        await backend.connect('server');
        final before = List<String>.from(host.calls);
        for (var attempt = 1; attempt <= 2; attempt++) {
          await expectLater(
            backend.selectServer('custom_preflight_target'),
            throwsFormatException,
          );
          final snapshot = await backend.initialize();
          expect((snapshot['connection'] as Map)['state'], 'connected');
          expect((snapshot['connection'] as Map)['serverId'], 'server');
          final servers = snapshot['servers'] as List;
          expect(
            servers.singleWhere((v) => v['id'] == 'server')['selected'],
            true,
          );
          expect(
            servers.singleWhere(
              (v) => v['id'] == 'custom_preflight_target',
            )['selected'],
            false,
          );
          final stored =
              jsonDecode(
                    await File('${directory.path}/state.json').readAsString(),
                  )
                  as Map;
          expect(stored['selectedId'], 'server');
          expect(validations, attempt);
          expect(
            host.calls,
            before,
            reason:
                'Failed native preflight must not stop, launch or change proxy state',
          );
        }
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'disconnect during pending custom native preflight never launches cancelled target',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-preflight-cancel-',
      );
      final host = _FakeWindowsHost();
      final entered = Completer<void>();
      final gate = Completer<void>();
      var validations = 0;
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
        trafficCounterQuery: () async => const TrafficCounters(100, 100),
        customCorePreflight: (_) async {
          validations++;
          if (!entered.isCompleted) entered.complete();
          await gate.future;
        },
      );
      Future<Object?>? pending;
      try {
        await _seedCustomPreflightTarget(directory);
        await backend.initialize();
        await backend.connect('server');
        final starts = host.calls
            .where(
              (v) => v == 'start' || v == 'startSingBox' || v == 'start:tun',
            )
            .length;
        pending = backend
            .selectServer('custom_preflight_target')
            .then<Object?>((_) => null, onError: (Object error) => error);
        await entered.future.timeout(const Duration(seconds: 2));
        await expectLater(
          backend
              .selectServer('server')
              .timeout(const Duration(milliseconds: 250)),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'busy', 'busy'),
          ),
        );
        await backend.disconnect().timeout(const Duration(seconds: 2));
        gate.complete();
        final outcome = await pending.timeout(const Duration(seconds: 2));
        if (outcome != null) {
          expect(
            outcome,
            isA<PlatformException>().having(
              (v) => v.code,
              'cancelled operation',
              'cancelled',
            ),
          );
        }
        final snapshot = await backend.initialize();
        expect((snapshot['connection'] as Map)['state'], 'disconnected');
        expect(host.running, false);
        expect(
          host.calls
              .where(
                (v) => v == 'start' || v == 'startSingBox' || v == 'start:tun',
              )
              .length,
          starts,
        );
        expect(validations, 1);
        expect(
          (snapshot['servers'] as List).singleWhere(
            (v) => v['id'] == 'server',
          )['selected'],
          true,
        );
      } finally {
        if (!gate.isCompleted) gate.complete();
        if (pending != null) await pending.timeout(const Duration(seconds: 2));
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'automatic startup waits for usable UI while cached bootstrap returns',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-ui-ready-',
      );
      final ready = Completer<void>();
      final access = _DelayedRemoteAccess();
      final backend = WindowsPlatformBackend(
        host: _FakeWindowsHost(),
        dataDirectory: directory,
        remoteAccess: access,
        autoStartCore: false,
        startupReady: ready.future,
      );
      try {
        final snapshot = await backend.initialize().timeout(
          const Duration(seconds: 1),
        );
        expect(snapshot['connection'], containsPair('state', 'disconnected'));
        await Future<void>.delayed(Duration.zero);
        expect(access.started, isFalse);
        ready.complete();
        await Future<void>.delayed(Duration.zero);
        expect(access.started, isTrue);
      } finally {
        access.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'restart failure after disconnect never resumes stale traffic',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-restart-race-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        remoteAccess: _AllowedRemoteAccess(),
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
        trafficCounterQuery: () async => const TrafficCounters(100, 100),
      );
      try {
        await _seedConnectableServer(directory);
        final state = await backend.initialize();
        await backend.connect('${(state['servers'] as List).first['id']}');
        final pending = Completer<String>();
        host.pendingProtection = pending;
        host.protectionStarted = Completer<void>();
        final failed = expectLater(
          backend.restartApplication(),
          throwsA(anything),
        );
        await host.protectionStarted!.future;
        await backend.disconnect();
        pending.completeError(StateError('secure write failed'));
        await failed;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final snapshot = await backend.initialize();
        expect((snapshot['connection'] as Map)['state'], 'disconnected');
        expect((snapshot['traffic'] as Map)['available'], false);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );
  for (final storageFailure in [false, true]) {
    test(
      'failed application restart preserves live traffic: storage=$storageFailure',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'niran-restart-',
        );
        final host = _FakeWindowsHost();
        var counter = 0;
        final backend = WindowsPlatformBackend(
          host: host,
          dataDirectory: directory,
          autoStartCore: false,
          remoteAccess: _AllowedRemoteAccess(),
          proxyReadinessProbe: (_) async {},
          localPortPreflight: (_) async {},
          trafficCounterQuery: () async =>
              TrafficCounters(counter += 100, counter),
        );
        try {
          await _seedConnectableServer(directory);
          final state = await backend.initialize();
          await backend.connect('${(state['servers'] as List).first['id']}');
          await Future<void>.delayed(const Duration(milliseconds: 20));
          host.failProtection = storageFailure;
          host.failRestart = !storageFailure;
          await expectLater(backend.restartApplication(), throwsA(anything));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          final snapshot = await backend.initialize();
          expect((snapshot['connection'] as Map)['state'], 'connected');
          expect((snapshot['traffic'] as Map)['available'], true);
        } finally {
          host.failProtection = false;
          await backend.disconnect();
          await directory.delete(recursive: true);
        }
      },
    );
  }
  test('failed state commit preserves fingerprint after reopening', () async {
    final directory = await Directory.systemTemp.createTemp('niran-fp-reopen-');
    final backend = WindowsPlatformBackend(
      remoteAccess: _SourceOrderRemote(),
      autoStartCore: false,
      host: _FakeWindowsHost(),
      dataDirectory: directory,
    );
    final reopened = WindowsPlatformBackend(
      remoteAccess: _SourceOrderRemote(),
      autoStartCore: false,
      host: _FakeWindowsHost(),
      dataDirectory: directory,
    );
    try {
      await backend.initialize();
      final servers = (await backend.refreshSubscription())['servers'] as List;
      final id = '${servers.first['id']}';
      await backend.updateServerProfile(id, {'fp': 'firefox'});
      final blocked = Directory('${directory.path}/state.json.tmp');
      await blocked.create();
      await expectLater(
        backend.refreshSubscription(),
        throwsA(isA<FileSystemException>()),
      );
      await blocked.delete();
      await reopened.initialize();
      expect(
        Uri.parse(
          await reopened.exportServerShareLink(id),
        ).queryParameters['fp'],
        'firefox',
      );
    } finally {
      await backend.disconnect();
      await reopened.disconnect();
      await directory.delete(recursive: true);
    }
  });
  test(
    'successful refresh resets all manual TLS edits while failed refresh preserves them',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-refresh-fp-',
      );
      final remote = _SourceOrderRemote();
      final backend = WindowsPlatformBackend(
        remoteAccess: remote,
        autoStartCore: false,
        host: _FakeWindowsHost(),
        dataDirectory: directory,
      );
      try {
        await backend.initialize();
        final servers =
            (await backend.refreshSubscription())['servers'] as List;
        final id = '${servers.first['id']}';
        final original = Uri.parse(
          await backend.exportServerShareLink(id),
        ).queryParameters;
        await backend.updateServerProfile(id, {
          'fp': 'firefox',
          'sni': 'edited.example',
        });
        remote.fail = true;
        await expectLater(
          backend.refreshSubscription(),
          throwsA(isA<HttpException>()),
        );
        expect(
          Uri.parse(
            await backend.exportServerShareLink(id),
          ).queryParameters['fp'],
          'firefox',
        );
        remote.fail = false;
        await backend.refreshSubscription();
        final restored = Uri.parse(
          await backend.exportServerShareLink(id),
        ).queryParameters;
        expect(restored['fp'], isNot('firefox'));
        expect(restored['sni'], original['sni']);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'refresh rollback cannot undo a reorder queued during secure storage',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-commit-race-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _SourceOrderRemote(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
      );
      try {
        await backend.initialize();
        final first = (await backend.refreshSubscription())['servers'] as List;
        final pending = Completer<String>();
        final entered = Completer<void>();
        host.pendingProtection = pending;
        host.protectionStarted = entered;
        final failed = expectLater(
          backend.refreshSubscription(),
          throwsA(isA<StateError>()),
        );
        await entered.future;
        final reordering = backend.reorderServers(
          first.reversed.map((s) => '${s['id']}').toList(),
        );
        pending.completeError(StateError('Secure storage unavailable'));
        await failed;
        await reordering;
        final retained = (await backend.initialize())['servers'] as List;
        expect(retained.map((s) => s['name']), ['Third', 'Second', 'First']);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'failed state commit rolls back the persisted subscription, not only memory',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-refresh-atomic-',
      );
      final remote = _SourceOrderRemote();
      final backend = WindowsPlatformBackend(
        remoteAccess: remote,
        autoStartCore: false,
        host: _FakeWindowsHost(),
        dataDirectory: directory,
      );
      final blockedTemporary = Directory('${directory.path}/state.json.tmp');
      try {
        await backend.initialize();
        final before = (await backend.refreshSubscription())['servers'] as List;
        remote.pending = Completer<RemoteSubscription>()
          ..complete(
            RemoteSubscription(
              utf8.encode(
                'vless://00000000-0000-4000-8000-000000000009@changed.example:443?security=tls&type=tcp#Changed',
              ),
              null,
            ),
          );
        await blockedTemporary.create();
        await expectLater(
          backend.refreshSubscription(),
          throwsA(isA<FileSystemException>()),
        );
        await blockedTemporary.delete();
        final restored = await WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        ).initialize();
        expect(
          ((restored['servers'] as List).map((server) => server['name'])),
          before.map((server) => server['name']),
        );
      } finally {
        if (await blockedTemporary.exists()) await blockedTemporary.delete();
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'ping sort and immediate refresh keep source order across restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-ping-refresh-',
      );
      final backend = WindowsPlatformBackend(
        remoteAccess: _SourceOrderRemote(),
        autoStartCore: false,
        host: _FakeWindowsHost(),
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        realDelayProbe: (_) async => 42,
      );
      try {
        await backend.initialize();
        final initial =
            (await backend.refreshSubscription())['servers'] as List;
        final order = initial.reversed.map((s) => '${s['id']}').toList();
        for (var round = 0; round < 5; round++) {
          await backend.pingAll();
          final pinged = (await backend.initialize())['servers'] as List;
          expect(pinged.every((s) => s['ping'] == 42), isTrue);
          // Do not wait for the sort write before issuing the refresh.
          await Future.wait<Object?>([
            backend.reorderServers(order),
            backend.refreshSubscription(),
          ]);
          final current = (await backend.initialize())['servers'] as List;
          expect(current.map((s) => s['name']), ['First', 'Second', 'Third']);
        }
        final reopened = WindowsPlatformBackend(
          remoteAccess: _SourceOrderRemote(),
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        final persisted = (await reopened.initialize())['servers'] as List;
        expect(persisted.map((s) => s['name']), ['First', 'Second', 'Third']);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test('failed pending refresh does not undo a newer manual reorder', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niran-refresh-race-',
    );
    final remote = _SourceOrderRemote();
    final backend = WindowsPlatformBackend(
      remoteAccess: remote,
      autoStartCore: false,
      host: _FakeWindowsHost(),
      dataDirectory: directory,
    );
    try {
      await backend.initialize();
      final first = (await backend.refreshSubscription())['servers'] as List;
      remote.pending = Completer<RemoteSubscription>();
      final refresh = backend.refreshSubscription();
      final failed = expectLater(refresh, throwsA(isA<HttpException>()));
      await backend.reorderServers(
        first.reversed.map((s) => '${s['id']}').toList(),
      );
      remote.pending!.completeError(const HttpException('Offline'));
      await failed;
      final retained = (await backend.initialize())['servers'] as List;
      expect(retained.map((s) => s['name']), ['Third', 'Second', 'First']);
    } finally {
      await backend.disconnect();
      await directory.delete(recursive: true);
    }
  });

  test(
    'overlapping manual reorders persist one coherent final order',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-order-writes-',
      );
      final backend = WindowsPlatformBackend(
        remoteAccess: _SourceOrderRemote(),
        autoStartCore: false,
        host: _FakeWindowsHost(),
        dataDirectory: directory,
      );
      try {
        await backend.initialize();
        final first = (await backend.refreshSubscription())['servers'] as List;
        final ids = first.map((s) => '${s['id']}').toList();
        final reversed = ids.reversed.toList();
        await Future.wait([
          for (var i = 0; i < 12; i++)
            backend.reorderServers(i.isEven ? ids : reversed),
        ]);
        final reopened = WindowsPlatformBackend(
          remoteAccess: _SourceOrderRemote(),
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        final restored = (await reopened.initialize())['servers'] as List;
        expect(restored.map((s) => '${s['id']}'), reversed);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'a successful subscription refresh resets sorted order to source order',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-refresh-order-',
      );
      final remote = _SourceOrderRemote();
      final backend = WindowsPlatformBackend(
        remoteAccess: remote,
        autoStartCore: false,
        host: _FakeWindowsHost(),
        dataDirectory: directory,
      );
      try {
        await backend.initialize();
        final first = (await backend.refreshSubscription())['servers'] as List;
        await backend.reorderServers(
          first.reversed.map((s) => '${s['id']}').toList(),
        );
        final refreshed =
            (await backend.refreshSubscription())['servers'] as List;
        expect(refreshed.map((s) => s['name']), ['First', 'Second', 'Third']);
        remote.fail = true;
        await backend.reorderServers(
          refreshed.reversed.map((s) => '${s['id']}').toList(),
        );
        await expectLater(
          backend.refreshSubscription(),
          throwsA(isA<HttpException>()),
        );
        final unchanged = (await backend.initialize())['servers'] as List;
        expect(unchanged.map((s) => s['name']), ['Third', 'Second', 'First']);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'failed encrypted-cache write keeps the current manually sorted list',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-refresh-write-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _SourceOrderRemote(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
      );
      try {
        await backend.initialize();
        final first = (await backend.refreshSubscription())['servers'] as List;
        await backend.reorderServers(
          first.reversed.map((s) => '${s['id']}').toList(),
        );
        host.failProtection = true;
        await expectLater(
          backend.refreshSubscription(),
          throwsA(isA<StateError>()),
        );
        final retained = (await backend.initialize())['servers'] as List;
        expect(retained.map((s) => s['name']), ['Third', 'Second', 'First']);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'appearance choices persist without changing network settings',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-appearance-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: _FakeWindowsHost(),
        dataDirectory: directory,
      );
      final original = (await backend.initialize())['settings'] as Map;
      final result = await backend.updateSettings({
        'accentColor': 'blue',
        'darkStyle': 'oled',
        'sidebarRight': true,
        'subscriptionServersCollapsed': true,
        'aetherServersCollapsed': true,
      });
      expect(result['accentColor'], 'blue');
      expect(result['darkStyle'], 'oled');
      expect(result['sidebarRight'], true);
      expect(result['tunEnabled'], original['tunEnabled']);
      final loaded = await WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: _FakeWindowsHost(),
        dataDirectory: directory,
      ).initialize();
      expect((loaded['settings'] as Map)['accentColor'], 'blue');
      expect((loaded['settings'] as Map)['sidebarRight'], true);
      expect(
        (loaded['settings'] as Map)['subscriptionServersCollapsed'],
        isTrue,
      );
      expect((loaded['settings'] as Map)['aetherServersCollapsed'], isTrue);
      await expectLater(
        backend.updateSettings({'accentColor': 'invalid'}),
        throwsA(isA<PlatformException>()),
      );
    },
  );
  test(
    'one unsupported sing-box profile does not poison real-delay batch',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-mixed-ping-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        realDelayProbe: (_) async => 42,
      );
      try {
        await _seedConnectableServer(directory);
        final file = File('${directory.path}/subscription-cache.json');
        final cache =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final valid = (cache['servers'] as List).single as Map;
        cache['servers'] = [
          valid,
          {...valid, 'id': 'unsupported', 'transport': 'xhttp'},
        ];
        await file.writeAsString(jsonEncode(cache));
        await backend.initialize();
        await backend.updateSettings({
          'coreByProtocol': {'vless': 'sing-box'},
        });
        await backend.pingAll();
        final servers = ((await backend.initialize())['servers'] as List)
            .cast<Map>();
        expect(
          servers.firstWhere((s) => s['id'] == 'server')['status'],
          'success',
        );
        expect(
          servers.firstWhere((s) => s['id'] == 'unsupported')['status'],
          'failed',
        );
        expect(host.calls, contains('startSpeedtestSingBox'));
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );
  const parser = WindowsSubscriptionParser();
  const builder = WindowsXrayConfigBuilder();

  const helperJson = '''{
  "tag": "ech-helper",
  "protocol": "socks",
  "settings": {
    "servers": [{"address":"helper.example","port":443,
      "users":[{"user":"fixture","pass":"synthetic-helper-secret"}]}]
  }
}''';
  test(
    'ECH editor text survives restart but helper credentials are not stored in plain state',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-ech-storage-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.updateServerProfile('server', {
          'echConfigList': 'h2c://1.1.1.1/dns-query',
          'echOutbound': helperJson,
        });
        final stateText = await File(
          '${directory.path}/state.json',
        ).readAsString();
        expect(stateText, isNot(contains('synthetic-helper-secret')));
        expect(stateText, isNot(contains('helper.example')));
        final restored = await WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: host,
          dataDirectory: directory,
        ).initialize();
        expect((restored['servers'] as List).single['echOutbound'], helperJson);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'failed ECH profile persistence restores the previous in-memory profile',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-ech-failure-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.updateServerProfile('server', {
          'echConfigList': 'h2c://1.1.1.1/dns-query',
          'echOutbound': helperJson,
        });
        host.failProtection = true;
        await expectLater(
          backend.updateServerProfile('server', {
            'echOutbound': helperJson.replaceAll('fixture', 'changed'),
          }),
          throwsA(isA<StateError>()),
        );
        expect(
          ((await backend.initialize())['servers'] as List)
              .single['echOutbound'],
          helperJson,
        );
        host.failProtection = false;
        final restored = await WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: host,
          dataDirectory: directory,
        ).initialize();
        expect((restored['servers'] as List).single['echOutbound'], helperJson);
      } finally {
        host.failProtection = false;
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test('per-protocol core selection persists without changing TUN', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niran-core-selection-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final backend = WindowsPlatformBackend(
      remoteAccess: _AllowedRemoteAccess(),
      autoStartCore: false,
      host: _FakeWindowsHost(),
      dataDirectory: directory,
    );
    await backend.initialize();
    final settings = await backend.updateSettings({
      'coreByProtocol': {'vless': 'sing-box', 'trojan': 'xray'},
    });
    expect((settings['coreByProtocol'] as Map?)?['vless'], 'sing-box');
    expect(settings['tunEnabled'], isFalse);
    final restored = await WindowsPlatformBackend(
      remoteAccess: _AllowedRemoteAccess(),
      autoStartCore: false,
      host: _FakeWindowsHost(),
      dataDirectory: directory,
    ).initialize();
    expect(
      ((restored['settings'] as Map)['coreByProtocol'] as Map)['vless'],
      'sing-box',
    );
  });

  test(
    'connected sing-box profile edit rejects ECH before mutation or disconnect',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-profile-preflight-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.updateSettings({
          'coreByProtocol': {'vless': 'sing-box'},
        });
        await backend.connect('server');
        host.calls.clear();
        await expectLater(
          backend.updateServerProfile('server', {
            'echConfigList': 'h2c://1.1.1.1/dns-query',
            'echOutbound': helperJson,
          }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'unsupported_core_profile',
            ),
          ),
        );
        final snapshot = await backend.initialize();
        expect((snapshot['connection'] as Map)['state'], 'connected');
        expect((snapshot['servers'] as List).single['echOutbound'], '');
        expect(host.calls, isNot(contains('stopSingBox')));
        await backend.disconnect();
        final restored = await WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: host,
          dataDirectory: directory,
        ).initialize();
        expect((restored['servers'] as List).single['echOutbound'], '');
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'connected sing-box server selection rejects unsupported profile without changing selection',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-selection-preflight-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
      );
      try {
        await _seedConnectableServer(directory);
        final file = File('${directory.path}/subscription-cache.json');
        final cache =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final original = Map<String, dynamic>.from(
          (cache['servers'] as List).first as Map,
        );
        (cache['servers'] as List).add({
          ...original,
          'id': 'unsupported',
          'name': 'Unsupported',
          'parameters': {
            'sni': 'example.com',
            'encryption': 'mlkem768x25519plus.native.0rtt.synthetic-key',
          },
        });
        await file.writeAsString(jsonEncode(cache));
        await backend.initialize();
        await backend.updateSettings({
          'coreByProtocol': {'vless': 'sing-box'},
        });
        await backend.connect('server');
        host.calls.clear();
        await expectLater(
          backend.selectServer('unsupported'),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'unsupported_core_profile',
            ),
          ),
        );
        final snapshot = await backend.initialize();
        expect((snapshot['connection'] as Map)['state'], 'connected');
        expect((snapshot['connection'] as Map)['serverId'], 'server');
        expect(
          (snapshot['servers'] as List).singleWhere(
            (server) => server['selected'] == true,
          )['id'],
          'server',
        );
        expect(host.calls, isNot(contains('stopSingBox')));
        await backend.disconnect();
        final restored = await WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: host,
          dataDirectory: directory,
        ).initialize();
        expect(
          (restored['servers'] as List).singleWhere(
            (server) => server['selected'] == true,
          )['id'],
          'server',
        );
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'incompatible core change leaves healthy connection and preferences untouched',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-core-preflight-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
      );
      try {
        await _seedConnectableServer(directory);
        final file = File('${directory.path}/subscription-cache.json');
        final cache =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        (cache['servers'] as List).first['parameters']['encryption'] =
            'mlkem768x25519plus.native.0rtt.synthetic-key';
        await file.writeAsString(jsonEncode(cache));
        await backend.initialize();
        await backend.connect('server');
        host.calls.clear();
        await expectLater(
          backend.updateSettings({
            'coreByProtocol': {'vless': 'sing-box'},
          }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'unsupported_core_profile',
            ),
          ),
        );
        final snapshot = await backend.initialize();
        expect((snapshot['connection'] as Map)['state'], 'connected');
        expect(
          (snapshot['settings'] as Map)['coreByProtocol']?['vless'],
          isNot('sing-box'),
        );
        expect(
          host.calls,
          isNot(contains('stop')),
          reason:
              'Unsupported selection must be rejected before stopping the healthy Xray process',
        );
        expect(host.calls, isNot(contains('startSingBox')));
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'supported core change reconnects using sing-box without enabling TUN',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-core-supported-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.connect('server');
        host.calls.clear();
        await backend.updateSettings({
          'coreByProtocol': {'vless': 'sing-box'},
        });
        final snapshot = await backend.initialize();
        expect((snapshot['connection'] as Map)['state'], 'connected');
        expect((snapshot['settings'] as Map)['tunEnabled'], isFalse);
        expect(host.calls, contains('stop'));
        expect(host.calls, contains('startSingBox'));
        expect(host.calls, isNot(contains('startTunFrontend')));
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'sing-box proxy is used without TUN or administrator prerequisites',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-singbox-proxy-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        proxyReadinessProbe: (_) async {},
        localPortPreflight: (_) async {},
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.updateSettings({
          'coreByProtocol': {'vless': 'sing-box'},
          'routingMode': 'global',
        });
        await backend.connect('server');
        expect(host.calls, contains('startSingBox'));
        expect(host.calls, isNot(contains('start')));
        expect(host.calls, isNot(contains('validateTunFrontend')));
        expect(host.calls, isNot(contains('startTunFrontend')));
        await backend.disconnect();
        expect(host.calls, contains('stopSingBox'));
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'portable auto-start is applied and persisted only when changed',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-autostart-',
      );
      final autoStart = _FakeAutoStartController();
      try {
        final backend = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartController: autoStart,
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        await backend.initialize();
        final enabled = await backend.updateSettings({
          'startWithWindows': true,
        });
        expect(autoStart.values, [true]);
        expect(enabled['startWithWindows'], isTrue);
        await backend.updateSettings({'startWithWindows': true});
        expect(autoStart.values, [true]);
        final disabled = await backend.updateSettings({
          'startWithWindows': false,
        });
        expect(autoStart.values, [true, false]);
        expect(disabled['startWithWindows'], isFalse);
        final persisted =
            jsonDecode(
                  await File('${directory.path}\\state.json').readAsString(),
                )
                as Map;
        expect((persisted['settings'] as Map)['startWithWindows'], isFalse);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'selected sing-box TUN stops even with the legacy frontend flag off',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-core-tun-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        host: host,
        dataDirectory: directory,
        autoStartCore: false,
        useSingBoxTunFrontend: false,
        proxyReadinessProbe: (_) async {},
        tunReadinessProbe: () async {},
        localPortPreflight: (_) async {},
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.updateSettings({
          'coreByProtocol': {'vless': 'sing-box'},
          'routingMode': 'global',
          'tunEnabled': true,
          'systemProxyEnabled': false,
        });
        await backend.connect('server');
        expect(
          host.calls,
          containsAllInOrder(['startSingBox', 'startTunFrontend']),
        );
        host.calls.clear();
        await backend.disconnect();
        expect(
          host.calls,
          containsAllInOrder(['stopTunFrontend', 'stopSingBox']),
        );
        expect(host.tunFrontendRunning, isFalse);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test('Windows subscription parser supports VLESS, Trojan, and VMess', () {
    const vless =
        'vless://00000000-0000-4000-8000-000000000001@example.com:443'
        '?type=ws&security=tls&host=cdn.example.com&path=%2Fws#Germany';
    const trojan =
        'trojan://password@example.net:443?type=tcp&security=tls#France';
    final vmessPayload = base64Url.encode(
      utf8.encode(
        jsonEncode({
          'v': '2',
          'ps': 'Netherlands',
          'add': 'vmess.example.org',
          'port': '443',
          'id': '00000000-0000-4000-8000-000000000002',
          'aid': '0',
          'scy': 'auto',
          'net': 'ws',
          'type': 'none',
          'host': 'cdn.example.org',
          'path': '/ray',
          'tls': 'tls',
          'sni': 'cdn.example.org',
        }),
      ),
    );

    final servers = parser.parse('$vless\n$trojan\nvmess://$vmessPayload');

    expect(servers, hasLength(3));
    expect(servers.map((server) => server.protocol), {
      'vless',
      'trojan',
      'vmess',
    });
    expect(servers.first.country, 'DE');
    expect(servers.first.parameters['path'], '/ws');
    expect(servers[2].parameters['headerType'], 'none');
  });

  test('Patt-compatible TLS parameters survive import and export', () {
    const finalMask =
        '{"tcp":[{"type":"fragment","settings":{"packets":"tlshello","length":"1-1","delay":"1-2"}}]}';
    final link =
        'vless://00000000-0000-4000-8000-000000000001@104.16.0.1:443'
        '?security=tls&type=ws&host=cdn.example.com&sni=origin.example.com'
        '&path=%2Fedge%3Fed%3D2560&alpn=http%2F1.1&allowInsecure=1'
        '&fp=unsafe&cs=${Uri.encodeQueryComponent('TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384')}'
        '&fm=${Uri.encodeQueryComponent(finalMask)}&future=first&future=value%2Bkept#%F0%9F%87%B3%F0%9F%87%B1%20CDN';

    final server = parser.parse(link).single;
    expect(server.country, 'NL');
    expect(server.security, 'tls');
    expect(server.transport, 'ws');
    expect(server.parameters['host'], 'cdn.example.com');
    expect(server.parameters['sni'], 'origin.example.com');
    expect(server.parameters['path'], '/edge?ed=2560');
    expect(server.parameters['allowInsecure'], '1');
    expect(server.parameters['fp'], 'unsafe');
    expect(server.parameters['cs'], contains('TLS_AES_128_GCM_SHA256'));
    expect(server.parameters['fm'], finalMask);
    expect(server.parameters['future'], 'value+kept');

    final exported = parser.exportShareLink(server);
    expect(RegExp(r'(?:\?|&)future=').allMatches(exported), hasLength(2));
    final reparsed = parser.parse(exported).single;
    for (final key in [
      'security',
      'type',
      'host',
      'sni',
      'path',
      'alpn',
      'allowInsecure',
      'fp',
      'cs',
      'fm',
      'future',
    ]) {
      expect(reparsed.parameters[key], server.parameters[key], reason: key);
    }
  });

  test('CDN TLS fields are mapped field-for-field to Xray JSON', () {
    const finalMask = {
      'tcp': [
        {
          'type': 'fragment',
          'settings': {'packets': 'tlshello', 'length': '1-1', 'delay': '1-2'},
        },
      ],
    };
    final server = WindowsServerRecord(
      id: 'cdn',
      name: 'CDN',
      country: 'NL',
      protocol: 'vless',
      address: '104.16.0.1',
      port: 443,
      credential: '00000000-0000-4000-8000-000000000001',
      transport: 'ws',
      security: 'tls',
      parameters: {
        'security': 'tls',
        'type': 'ws',
        'host': 'cdn.example.com',
        'sni': 'origin.example.com',
        'path': '/edge?ed=2560',
        'alpn': 'http/1.1',
        'fp': 'unsafe',
        'cs': 'TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384',
        'fm': jsonEncode(finalMask),
        'allowInsecure': '1',
      },
    );
    final config =
        jsonDecode(builder.build(server: server, settings: _settings()))
            as Map<String, dynamic>;
    final stream =
        (config['outbounds'] as List).first['streamSettings']
            as Map<String, dynamic>;
    expect(stream['network'], 'ws');
    expect(stream['security'], 'tls');
    expect(stream['wsSettings']['host'], 'cdn.example.com');
    expect(stream['wsSettings']['path'], '/edge?ed=2560');
    expect(stream['tlsSettings']['serverName'], 'origin.example.com');
    expect(stream['tlsSettings']['alpn'], ['http/1.1']);
    expect(stream['tlsSettings']['fingerprint'], 'unsafe');
    expect(stream['tlsSettings'], isNot(contains('allowInsecure')));
    expect(
      stream['tlsSettings']['cipherSuites'],
      'TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384',
    );
    expect(stream['finalmask'], finalMask);
  });

  test('unsafe is rejected explicitly for incompatible Reality transport', () {
    final server = WindowsServerRecord(
      id: 'reality',
      name: 'Reality',
      country: 'NL',
      protocol: 'vless',
      address: 'example.com',
      port: 443,
      credential: '00000000-0000-4000-8000-000000000001',
      transport: 'xhttp',
      security: 'reality',
      parameters: const {'sni': 'example.com', 'fp': 'unsafe'},
    );
    expect(
      () => builder.build(server: server, settings: _settings()),
      throwsFormatException,
    );
  });

  test('Fragment maxSplit is emitted on the Freedom runtime outbound', () {
    final server = WindowsServerRecord(
      id: 'fragment',
      name: 'Fragment',
      country: 'DE',
      protocol: 'vless',
      address: 'example.com',
      port: 443,
      credential: '00000000-0000-4000-8000-000000000001',
      transport: 'ws',
      security: 'tls',
      parameters: const {'host': 'example.com'},
    );
    final json =
        jsonDecode(
              builder.build(
                server: server,
                settings: {
                  ..._settings(),
                  'fragmentEnabled': true,
                  'fragmentPackets': 'tlshello',
                  'fragmentLength': '10-20',
                  'fragmentInterval': '0-5',
                  'fragmentMaxSplit': '2-4',
                },
              ),
            )
            as Map;
    final outbounds = (json['outbounds'] as List).cast<Map>();
    final proxy = outbounds.firstWhere((item) => item['tag'] == 'proxy');
    final fragment = outbounds.firstWhere((item) => item['tag'] == 'fragment');
    expect(
      (proxy['streamSettings'] as Map)['sockopt']['dialerProxy'],
      'fragment',
    );
    expect((fragment['settings'] as Map)['fragment'], {
      'packets': 'tlshello',
      'length': '10-20',
      'interval': '0-5',
      'maxSplit': '2-4',
    });
  });

  test('Windows Xray config is proxy-only and keeps required local ports', () {
    final server = WindowsServerRecord(
      id: 'server',
      name: 'Server',
      country: 'DE',
      protocol: 'vless',
      address: 'example.com',
      port: 443,
      credential: '00000000-0000-4000-8000-000000000001',
      transport: 'ws',
      security: 'tls',
      parameters: const {
        'path': '/ws',
        'host': 'cdn.example.com',
        'sni': 'cdn.example.com',
        'fp': 'chrome',
      },
    );

    final config =
        jsonDecode(builder.build(server: server, settings: _settings()))
            as Map<String, dynamic>;
    final inbounds = config['inbounds'] as List<dynamic>;

    expect(
      inbounds.map((item) => item['protocol']),
      containsAll(['socks', 'http']),
    );
    expect(inbounds.map((item) => item['port']), containsAll([10808, 10809]));
    expect(inbounds.map((item) => item['protocol']), isNot(contains('tun')));
    expect((config['outbounds'] as List).first['protocol'], 'vless');
  });

  test('Windows Xray TUN config is independent from System Proxy', () {
    final server = WindowsServerRecord(
      id: 'server',
      name: 'Server',
      country: 'DE',
      protocol: 'vless',
      address: 'example.com',
      port: 443,
      credential: '00000000-0000-4000-8000-000000000001',
      transport: 'tcp',
      security: 'tls',
      parameters: const {'sni': 'example.com'},
    );
    final config =
        jsonDecode(
              builder.build(
                server: server,
                settings: {..._settings(), 'tunEnabled': true},
              ),
            )
            as Map<String, dynamic>;
    final inbounds = config['inbounds'] as List<dynamic>;
    expect(inbounds, hasLength(3));
    final tun = inbounds.singleWhere((item) => item['protocol'] == 'tun');
    expect(tun['settings']['autoOutboundsInterface'], 'auto');
    expect(tun['settings']['autoSystemWfpBlockLeak'], ['misconfigtun']);
    final dns = (config['outbounds'] as List).singleWhere(
      (item) => item['tag'] == 'dns-out',
    );
    expect(dns['settings'], {
      'rules': [
        {'action': 'hijack', 'qType': '1,28'},
        {'action': 'direct'},
      ],
    });
    expect(tun['settings']['autoSystemRoutingTable'], contains('0.0.0.0/0'));
    expect(
      inbounds.map((item) => item['protocol']),
      containsAll(['socks', 'http']),
    );
  });

  test('TUN routing modes reach the generated Xray rules', () {
    final server = WindowsServerRecord(
      id: 'server',
      name: 'Server',
      country: 'DE',
      protocol: 'vless',
      address: 'example.com',
      port: 443,
      credential: '00000000-0000-4000-8000-000000000001',
      transport: 'tcp',
      security: 'tls',
      parameters: const {'sni': 'example.com'},
    );
    Map build(String mode) =>
        jsonDecode(
              builder.build(
                server: server,
                settings: {
                  ..._settings(),
                  'tunEnabled': true,
                  'routingMode': mode,
                },
                iranCidrs: const ['2.144.0.0/14'],
              ),
            )
            as Map;

    final global = build('global');
    final globalRules = (global['routing']['rules'] as List).whereType<Map>();
    expect(
      globalRules.any(
        (rule) => (rule['domain'] as List? ?? const []).contains('domain:ir'),
      ),
      isFalse,
    );
    expect((global['outbounds'] as List).first['tag'], 'proxy');

    final bypass = build('bypassIran');
    final bypassRules = (bypass['routing']['rules'] as List).whereType<Map>();
    expect(
      bypassRules.any(
        (rule) =>
            rule['outboundTag'] == 'direct' &&
            (rule['domain'] as List? ?? const []).contains('domain:ir'),
      ),
      isTrue,
    );
    expect(
      bypassRules.any(
        (rule) =>
            rule['outboundTag'] == 'direct' &&
            (rule['ip'] as List? ?? const []).contains('2.144.0.0/14'),
      ),
      isTrue,
    );
    expect(
      (bypass['inbounds'] as List).every(
        (inbound) => inbound['sniffing']['routeOnly'] == false,
      ),
      isTrue,
      reason: 'Bypass Iran must respect the user routeOnly setting',
    );

    final bypassWithRouteOnly =
        jsonDecode(
              builder.build(
                server: server,
                settings: {
                  ..._settings(),
                  'tunEnabled': true,
                  'routingMode': 'bypassIran',
                  'routeOnly': true,
                },
                iranCidrs: const ['2.144.0.0/14'],
              ),
            )
            as Map;
    expect(
      (bypassWithRouteOnly['inbounds'] as List).every(
        (inbound) => inbound['sniffing']['routeOnly'] == true,
      ),
      isTrue,
    );

    final custom =
        jsonDecode(
              builder.build(
                server: server,
                settings: {
                  ..._settings(),
                  'tunEnabled': true,
                  'routingMode': 'custom',
                  'customDomains': 'domain:example.org',
                  'customIps': '203.0.113.0/24',
                },
              ),
            )
            as Map;
    final customRules = (custom['routing']['rules'] as List)
        .whereType<Map>()
        .where((rule) => rule['outboundTag'] == 'direct')
        .toList();
    expect(
      customRules.any(
        (rule) =>
            rule.containsKey('domain') &&
            !rule.containsKey('ip') &&
            (rule['domain'] as List).contains('domain:example.org'),
      ),
      isTrue,
    );
    expect(
      customRules.any(
        (rule) =>
            rule.containsKey('ip') &&
            !rule.containsKey('domain') &&
            (rule['ip'] as List).contains('203.0.113.0/24'),
      ),
      isTrue,
    );
  });

  test('disabling local SOCKS UDP does not disable Windows TUN UDP', () {
    final server = WindowsServerRecord(
      id: 'server',
      name: 'Server',
      country: 'DE',
      protocol: 'vless',
      address: 'example.com',
      port: 443,
      credential: '00000000-0000-4000-8000-000000000001',
      transport: 'tcp',
      security: 'tls',
      parameters: const {'sni': 'example.com'},
    );
    final config =
        jsonDecode(
              builder.build(
                server: server,
                settings: {
                  ..._settings(),
                  'tunEnabled': true,
                  'enableUdp': false,
                },
              ),
            )
            as Map<String, dynamic>;
    final inbounds = config['inbounds'] as List<dynamic>;
    final socks = inbounds.singleWhere((item) => item['protocol'] == 'socks');
    final tun = inbounds.singleWhere((item) => item['protocol'] == 'tun');
    expect(socks['settings']['udp'], isFalse);
    expect(tun['settings']['autoSystemRoutingTable'], contains('0.0.0.0/0'));
    expect((tun['sniffing']['destOverride'] as List), contains('quic'));
  });

  test(
    'Real Delay config isolates every server behind its own local proxy',
    () {
      final servers = [
        WindowsServerRecord(
          id: 'first',
          name: 'First',
          country: 'DE',
          protocol: 'vless',
          address: 'one.example.com',
          port: 443,
          credential: '00000000-0000-4000-8000-000000000001',
          transport: 'tcp',
          security: 'tls',
          parameters: const {'sni': 'one.example.com'},
        ),
        WindowsServerRecord(
          id: 'second',
          name: 'Second',
          country: 'NL',
          protocol: 'trojan',
          address: 'two.example.com',
          port: 443,
          credential: 'password',
          transport: 'tcp',
          security: 'tls',
          parameters: const {'sni': 'two.example.com'},
        ),
      ];

      final config =
          jsonDecode(
                builder.buildSpeedtest(
                  servers: servers,
                  settings: _settings(),
                  socksPorts: const [21001, 21002],
                  httpPorts: const [22001, 22002],
                ),
              )
              as Map<String, dynamic>;
      final inbounds = config['inbounds'] as List<dynamic>;
      final outbounds = config['outbounds'] as List<dynamic>;
      final rules =
          (config['routing'] as Map<String, dynamic>)['rules'] as List<dynamic>;

      expect(inbounds.map((item) => item['port']), [
        21001,
        22001,
        21002,
        22002,
      ]);
      expect(outbounds.map((item) => item['tag']), [
        'test-out-0',
        'test-out-1',
      ]);
      expect(rules[0]['inboundTag'], ['test-in-0', 'test-in-0-http']);
      expect(rules[0]['outboundTag'], 'test-out-0');
      expect(rules[1]['inboundTag'], ['test-in-1', 'test-in-1-http']);
      expect(rules[1]['outboundTag'], 'test-out-1');
    },
  );

  test(
    'Real Delay records stable latency through the Xray HTTP proxy',
    () async {
      Uri? capturedTarget;
      int? capturedPort;
      Duration? capturedTimeout;
      final delay = await measureWindowsRealDelay(
        target: Uri.parse('https://real-delay.test/generate_204'),
        proxyPort: 22080,
        timeout: const Duration(seconds: 9),
        probe: (target, proxyPort, timeout) async {
          capturedTarget = target;
          capturedPort = proxyPort;
          capturedTimeout = timeout;
          return 180;
        },
      );

      expect(delay, 180);
      expect(capturedTarget, Uri.parse('https://real-delay.test/generate_204'));
      expect(capturedPort, 22080);
      expect(capturedTimeout, const Duration(seconds: 9));
    },
  );

  test(
    'Real Delay distinguishes EOF, deadline, TLS and other failures',
    () async {
      final cases = <Object, String>{
        const HttpException(
          'Connection closed before full header was received',
        ): 'latencyEof',
        TimeoutException('Deadline'): 'timeout',
        const HandshakeException('CERTIFICATE_VERIFY_FAILED'): 'latencyTls',
        const SocketException('Connection refused'): 'failed',
      };
      for (final entry in cases.entries) {
        final result = await measureWindowsRealDelay(
          target: Uri.parse('https://real-delay.test/generate_204'),
          proxyPort: 22080,
          timeout: const Duration(seconds: 2),
          probe: (_, _, _) async => throw entry.key,
        );
        expect(windowsDelayStatus(result), entry.value);
      }
    },
  );

  test(
    'TUN startup retries one timeout but preserves a distinct failure',
    () async {
      var calls = 0;
      final cancelled = Completer<void>();
      final delay = await measureWindowsTunStartupDelay(
        probe: () async => ++calls == 1 ? -1 : 42,
        isCurrent: () => true,
        cancelled: cancelled.future,
        retryPause: Duration.zero,
      );
      expect(delay, 42);
      expect(calls, 2);

      calls = 0;
      final failure = await measureWindowsTunStartupDelay(
        probe: () async {
          calls++;
          return -3;
        },
        isCurrent: () => true,
        cancelled: cancelled.future,
        retryPause: Duration.zero,
      );
      expect(windowsDelayStatus(failure), 'latencyEof');
      expect(calls, 1);
      cancelled.complete();
    },
  );

  test('Real Delay returns -1 for a failed proxied request', () async {
    expect(
      await measureWindowsRealDelay(
        target: Uri.parse('https://real-delay.test/generate_204'),
        proxyPort: 22080,
        timeout: const Duration(seconds: 2),
        probe: (_, _, _) async => -1,
      ),
      -1,
    );
  });

  test(
    'Desktop initialization restores the selected Core and proxy policy',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niraN-auto-core-test-',
      );
      final host = _FakeWindowsHost();
      late WindowsPlatformBackend backend;
      try {
        await _seedConnectableServer(directory, systemProxyEnabled: true);
        backend = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          localPortPreflight: (_) async {},
          host: host,
          dataDirectory: directory,
          proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
        );

        final connected = Completer<void>();
        final subscription = backend.events.listen((event) {
          if (event['type'] == 'connectionState' &&
              (event['data'] as Map?)?['state'] == 'connected' &&
              !connected.isCompleted) {
            connected.complete();
          }
        });
        await backend.initialize();
        await connected.future.timeout(const Duration(seconds: 1));
        expect(host.calls, ['start', 'ready:10809', 'enable:10809']);
        expect(
          (await backend.initialize())['connection'],
          containsPair('state', 'connected'),
        );
        await subscription.cancel();
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test('Windows backend initializes through the platform contract', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-backend-test-',
    );
    try {
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: _FakeWindowsHost(),
        dataDirectory: directory,
      );
      final coreVersion = Completer<String>();
      final subscription = backend.events.listen((event) {
        if (event['type'] == 'coreVersion' && !coreVersion.isCompleted) {
          coreVersion.complete('${event['data']}');
        }
      });
      final bootstrap = await backend.initialize();

      expect(bootstrap['appVersion'], '0.1.0');
      expect(bootstrap['coreVersion'], 'Unavailable');
      expect(
        await coreVersion.future.timeout(const Duration(seconds: 1)),
        'v26.7.28',
      );
      expect(bootstrap['subscriptionConfigured'], isTrue);
      expect((bootstrap['settings'] as Map)['connectionMode'], 'proxy');
      await subscription.cancel();
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test(
    'connection is blocked when the runtime Core version mismatches',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niraN-core-version-mismatch-',
      );
      final host = _FakeWindowsHost()..coreVersion = 'v26.3.27';
      try {
        await _seedConnectableServer(directory);
        final backend = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          localPortPreflight: (_) async {},
          host: host,
          dataDirectory: directory,
        );
        await backend.initialize();

        await expectLater(backend.connect('server'), throwsA(isA<Object>()));
        expect(host.calls, isNot(contains('start')));
        final logs = await backend.getLogs();
        expect(
          logs.any(
            (entry) => '${(entry as Map)['message']}'.contains(
              'does not match expected v26.7.28',
            ),
          ),
          isTrue,
        );
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'Windows bootstrap is not blocked by the remote access request',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niraN-nonblocking-startup-',
      );
      final access = _DelayedRemoteAccess();
      try {
        final backend = WindowsPlatformBackend(
          remoteAccess: access,
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        final bootstrap = await backend.initialize().timeout(
          const Duration(seconds: 1),
        );
        expect(bootstrap['connection'], containsPair('state', 'disconnected'));
        expect(access.started, isTrue);
      } finally {
        access.complete();
        await Future<void>.delayed(Duration.zero);
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'Direct DNS migration adds defaults without overwriting user values',
    () async {
      Future<Map> loadWith(Map<String, Object?> settings) async {
        final directory = await Directory.systemTemp.createTemp(
          'niraN-dns-migration-',
        );
        addTearDown(() => directory.delete(recursive: true));
        await File(
          '${directory.path}\\state.json',
        ).writeAsString(jsonEncode({'settings': settings}));
        final backend = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        return (await backend.initialize())['settings'] as Map;
      }

      final migrated = await loadWith({'routingMode': 'global'});
      expect(migrated['directDnsEnabled'], isFalse);
      expect(migrated['directDnsAddress'], '178.22.122.100');
      expect(migrated['dnsQueryStrategy'], 'Auto');
      expect(migrated['dnsParallelQuery'], isFalse);
      expect(migrated['dnsServeStale'], isFalse);
      expect(migrated['proxyDialStrategy'], 'Auto');
      expect(migrated['happyEyeballs'], isFalse);
      expect(migrated['vpnInterfaceIpv6Address'], 'fdfe:dcba:9876::1/126');
      expect(migrated['blockQuic'], isFalse);
      expect(migrated['muxEnabled'], isFalse);
      expect(migrated['muxConcurrency'], 8);
      expect(migrated['muxXudpConcurrency'], 16);
      expect(migrated['muxQuicHandling'], 'reject');

      final preserved = await loadWith({
        'routingMode': 'global',
        'directDnsEnabled': true,
        'directDnsAddress': '9.9.9.9',
        'dnsParallelQuery': true,
        'proxyDialStrategy': 'UseIPv4',
        'blockQuic': true,
        'muxEnabled': true,
        'muxConcurrency': 16,
        'muxXudpConcurrency': 64,
        'muxQuicHandling': 'allow',
      });
      expect(preserved['directDnsEnabled'], isTrue);
      expect(preserved['directDnsAddress'], '9.9.9.9');
      expect(preserved['dnsParallelQuery'], isTrue);
      expect(preserved['proxyDialStrategy'], 'UseIPv4');
      expect(preserved['blockQuic'], isTrue);
      expect(preserved['muxEnabled'], isTrue);
      expect(preserved['muxConcurrency'], 16);
      expect(preserved['muxXudpConcurrency'], 64);
      expect(preserved['muxQuicHandling'], 'allow');
    },
  );

  test(
    'legacy explicit QUIC preference migrates without enabling by default',
    () async {
      Future<Map> loadWith(Map<String, Object?> settings) async {
        final directory = await Directory.systemTemp.createTemp(
          'niraN-quic-migration-',
        );
        addTearDown(() => directory.delete(recursive: true));
        await File(
          '${directory.path}\\state.json',
        ).writeAsString(jsonEncode({'settings': settings}));
        final backend = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        return (await backend.initialize())['settings'] as Map;
      }

      expect((await loadWith({}))['blockQuic'], isFalse);
      expect(
        (await loadWith({'blockQuicForTcpTransports': true}))['blockQuic'],
        isTrue,
      );
    },
  );

  test(
    'manual reorder of several servers persists across backend restart',
    () async {
      final directory = await Directory.systemTemp.createTemp('niraN-order-');
      try {
        final records = [
          for (final entry in const [
            ('a', 'one.example'),
            ('b', 'two.example'),
            ('c', 'three.example'),
          ])
            WindowsServerRecord(
              id: entry.$1,
              name: entry.$1.toUpperCase(),
              country: 'DE',
              protocol: 'vless',
              address: entry.$2,
              port: 443,
              credential: '00000000-0000-4000-8000-00000000000${entry.$1}',
              transport: 'tcp',
              security: 'tls',
              parameters: {'sni': entry.$2},
            ),
        ];
        await File('${directory.path}\\subscription-cache.json').writeAsString(
          jsonEncode({
            'servers': records.map((item) => item.toPrivateJson()).toList(),
            'usage': <String, Object?>{},
            'lastUpdated': 1,
          }),
        );
        await File('${directory.path}\\state.json').writeAsString(
          jsonEncode({
            'selectedId': 'a',
            'settings': {'routingMode': 'global', 'ipCheckUrl': ''},
          }),
        );
        final first = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        await first.initialize();
        final protectedCache = await File(
          '${directory.path}\\subscription-cache.json',
        ).readAsString();
        expect(protectedCache, contains('dpapi-v1'));
        expect(protectedCache, isNot(contains(records.first.credential)));
        await first.reorderServers(const ['c', 'a', 'b']);
        await first.reorderServers(const ['c', 'b', 'a']);

        final reopened = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          host: _FakeWindowsHost(),
          dataDirectory: directory,
        );
        final bootstrap = await reopened.initialize();
        expect(
          (bootstrap['servers'] as List).whereType<Map>().map(
            (item) => item['id'],
          ),
          ['c', 'b', 'a'],
        );
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test('Windows connection owns System Proxy in a safe order', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-lifecycle-test-',
    );
    final host = _FakeWindowsHost();
    late WindowsPlatformBackend backend;
    try {
      await _seedConnectableServer(directory, systemProxyEnabled: true);
      backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
      );
      await backend.initialize();
      host.calls.clear();

      await backend.connect('server');
      expect(host.calls, ['start', 'ready:10809', 'enable:10809']);

      await backend.disconnect();
      expect(host.calls, [
        'start',
        'ready:10809',
        'enable:10809',
        'disable',
        'stopSpeedtest',
        'stop',
      ]);
      expect(
        (await backend.initialize())['connection'],
        containsPair('state', 'disconnected'),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('real-delay testing leaves testing state within five seconds', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-ping-timeout-',
    );
    final events = <Map<dynamic, dynamic>>[];
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: _FakeWindowsHost(),
        dataDirectory: directory,
        proxyReadinessProbe: (_) => Completer<void>().future,
      );
      await backend.initialize();
      final subscription = backend.events.listen(events.add);
      final watch = Stopwatch()..start();
      await backend.pingServer('server');
      watch.stop();
      await subscription.cancel();
      expect(watch.elapsed, lessThan(const Duration(seconds: 6)));
      final pingEvents = events
          .where((event) => event['type'] == 'serverPing')
          .map((event) => event['data'] as Map)
          .toList();
      expect(pingEvents.first['status'], 'testing');
      expect(pingEvents.last['status'], 'timeout');
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test(
    'duplicate ping requests share one active speed-test operation',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niraN-ping-antispam-',
      );
      final delayStarted = Completer<void>();
      final releaseDelay = Completer<int>();
      final host = _FakeWindowsHost();
      try {
        await _seedConnectableServer(directory);
        final backend = WindowsPlatformBackend(
          remoteAccess: _AllowedRemoteAccess(),
          autoStartCore: false,
          localPortPreflight: (_) async {},
          host: host,
          dataDirectory: directory,
          proxyReadinessProbe: (_) async {},
          realDelayProbe: (_) {
            if (!delayStarted.isCompleted) delayStarted.complete();
            return releaseDelay.future;
          },
        );
        await backend.initialize();

        final first = backend.pingServer('server');
        await delayStarted.future.timeout(const Duration(seconds: 2));
        final duplicate = backend.pingServer('server');
        releaseDelay.complete(42);
        await Future.wait([first, duplicate]);

        expect(
          host.calls.where((call) => call == 'startSpeedtest'),
          hasLength(1),
        );
        expect(
          host.calls.where((call) => call == 'stopSpeedtest'),
          hasLength(1),
        );
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'Xray rejecting one outbound does not fail another in the batch',
    () async {
      if (!Platform.isWindows) return;
      final xray = File('windows/xray/bin/xray-v26.11.9.exe').absolute;
      expect(xray.existsSync(), isTrue);
      final directory = await Directory.systemTemp.createTemp(
        'niran-bad-ping-batch-',
      );
      addTearDown(() => directory.delete(recursive: true));
      await _seedConnectableServer(directory);
      final cache = File('${directory.path}\\subscription-cache.json');
      final stored = jsonDecode(await cache.readAsString()) as Map;
      final records = stored['servers'] as List;
      records.add({
        ...records.first as Map,
        'id': 'unsupported',
        'address': '203.0.113.1',
        'security': 'none',
        'parameters': {'encryption': 'none'},
      });
      await cache.writeAsString(jsonEncode(stored));
      var rejected = 0;
      final host = _FakeWindowsHost()
        ..checkSpeedtestConfig = (path) async {
          final config = jsonDecode(await File(path).readAsString()) as Map;
          final inputs = (config['inbounds'] as List).whereType<Map>();
          final outputs = (config['outbounds'] as List).whereType<Map>();
          expect(
            inputs.map((inbound) => inbound['protocol']),
            everyElement('http'),
          );
          expect(inputs.length, outputs.length);
          final process = await Process.run(xray.path, [
            'run',
            '-test',
            '-c',
            path,
          ]);
          if (process.exitCode != 0) {
            expect(
              '${process.stdout}${process.stderr}',
              contains('vless without TLS'),
            );
            rejected++;
            throw PlatformException(
              code: 'xray_speedtest_start',
              message: 'Xray exited during startup (23)',
            );
          }
        };
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        realDelayProbe: (_) async => 42,
      );
      await backend.initialize();
      await backend.pingAll();
      final snapshot = await backend.initialize();
      final servers = (snapshot['servers'] as List).whereType<Map>();
      expect(servers.singleWhere((row) => row['id'] == 'server')['ping'], 42);
      expect(
        servers.singleWhere((row) => row['id'] == 'unsupported')['status'],
        'failed',
      );
      expect(rejected, 2);
    },
  );
  test('manual ping can finish while the bulk ping is still running', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niran-bulk-manual-ping-',
    );
    addTearDown(() => directory.delete(recursive: true));
    await _seedConnectableServer(directory);
    final batchStarted = Completer<void>();
    final finishBatch = Completer<int>();
    var probes = 0;
    final backend = WindowsPlatformBackend(
      remoteAccess: _AllowedRemoteAccess(),
      autoStartCore: false,
      host: _FakeWindowsHost(),
      dataDirectory: directory,
      proxyReadinessProbe: (_) async {},
      realDelayProbe: (_) {
        if (++probes == 1) {
          batchStarted.complete();
          return finishBatch.future;
        }
        return Future.value(77);
      },
    );
    await backend.initialize();
    final batch = backend.pingAll();
    try {
      await batchStarted.future.timeout(const Duration(seconds: 3));
      await backend.pingServer('server').timeout(const Duration(seconds: 3));
      expect(probes, 2);
    } finally {
      finishBatch.complete(91);
      await batch;
    }
    final snapshot = await backend.initialize();
    final server = (snapshot['servers'] as List).whereType<Map>().singleWhere(
      (item) => item['id'] == 'server',
    );
    expect(server['ping'], 77);
  });
  test('different manual pings enter the measurement concurrently', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niran-parallel-ping-',
    );
    addTearDown(() => directory.delete(recursive: true));
    await _seedConnectableServer(directory);
    final cache = File('${directory.path}\\subscription-cache.json');
    final root = jsonDecode(await cache.readAsString()) as Map;
    final records = root['servers'] as List;
    records.add({...records.first as Map, 'id': 'second', 'name': 'Second'});
    await cache.writeAsString(jsonEncode(root));
    final entered = <int>[];
    final bothEntered = Completer<void>();
    final finish = Completer<int>();
    final backend = WindowsPlatformBackend(
      remoteAccess: _AllowedRemoteAccess(),
      autoStartCore: false,
      host: _FakeWindowsHost(),
      dataDirectory: directory,
      proxyReadinessProbe: (_) async {},
      realDelayProbe: (port) {
        entered.add(port);
        if (entered.length == 2) bothEntered.complete();
        return finish.future;
      },
    );
    await backend.initialize();
    final first = backend.pingServer('server');
    final second = backend.pingServer('second');
    try {
      await bothEntered.future.timeout(const Duration(seconds: 3));
      expect(entered.toSet(), hasLength(2));
    } finally {
      finish.complete(42);
      await Future.wait([first, second]);
    }
  });
  test('repeated Xray log lines are throttled in the UI log buffer', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-log-dedup-test-',
    );
    final host = _FakeWindowsHost();
    try {
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        host: host,
        dataDirectory: directory,
      );
      await backend.initialize();
      host.coreLogs.add('repeated tun route error');
      await backend.getLogs();
      host.coreLogs.add('repeated tun route error');
      final logs = await backend.getLogs();
      expect(
        logs.whereType<Map>().where(
          (entry) => '${entry['message']}'.contains('repeated tun'),
        ),
        hasLength(1),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test(
    'Connect uses cached access and does not add a network request',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niraN-blocked-connect-test-',
      );
      final host = _FakeWindowsHost();
      final access = _AllowedRemoteAccess();
      try {
        await _seedConnectableServer(directory);
        final backend = WindowsPlatformBackend(
          remoteAccess: access,
          autoStartCore: false,
          localPortPreflight: (_) async {},
          host: host,
          dataDirectory: directory,
          proxyReadinessProbe: (_) async {},
        );
        await backend.initialize();
        await Future<void>.delayed(Duration.zero);
        access.failure = const DeviceAccessException(
          'blocked_by_administrator',
          'This Windows device has been blocked by the administrator',
        );

        final checksBeforeConnect = access.checks;
        await backend.connect('server');
        expect(host.calls, contains('start'));
        expect(access.checks, checksBeforeConnect);
        await backend.disconnect();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'block discovered during refresh stops Core and emits access gate',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niraN-blocked-refresh-test-',
      );
      final host = _FakeWindowsHost();
      final access = _AllowedRemoteAccess();
      final events = <Map<dynamic, dynamic>>[];
      try {
        await _seedConnectableServer(directory);
        final backend = WindowsPlatformBackend(
          remoteAccess: access,
          autoStartCore: false,
          localPortPreflight: (_) async {},
          host: host,
          dataDirectory: directory,
          proxyReadinessProbe: (_) async {},
        );
        await backend.initialize();
        final subscription = backend.events.listen(events.add);
        addTearDown(subscription.cancel);
        await backend.connect('server');
        host.calls.clear();
        access.failure = const DeviceAccessException(
          'blocked_by_administrator',
          'This Windows device has been blocked by the administrator',
        );

        await expectLater(
          backend.refreshSubscription(),
          throwsA(isA<DeviceAccessException>()),
        );
        expect(host.calls, containsAllInOrder(['disable', 'stop']));
        expect(events.any((event) => event['type'] == 'accessBlocked'), isTrue);
        expect(
          (await backend.initialize())['connection'],
          containsPair('state', 'disconnected'),
        );
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'mandatory update discovered during refresh stops Core and emits update gate',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niraN-update-refresh-test-',
      );
      final host = _FakeWindowsHost();
      final access = _AllowedRemoteAccess();
      final events = <Map<dynamic, dynamic>>[];
      try {
        await _seedConnectableServer(directory);
        final backend = WindowsPlatformBackend(
          remoteAccess: access,
          autoStartCore: false,
          localPortPreflight: (_) async {},
          host: host,
          dataDirectory: directory,
          proxyReadinessProbe: (_) async {},
        );
        await backend.initialize();
        final subscription = backend.events.listen(events.add);
        addTearDown(subscription.cancel);
        await backend.connect('server');
        host.calls.clear();
        access.failure = const DeviceAccessException(
          'update_required',
          'niraN must be updated to 0.3.7 or newer',
        );

        await expectLater(
          backend.refreshSubscription(),
          throwsA(
            isA<DeviceAccessException>().having(
              (error) => error.reason,
              'reason',
              'update_required',
            ),
          ),
        );
        expect(host.calls, containsAllInOrder(['disable', 'stop']));
        expect(
          events.any((event) => event['type'] == 'updateRequired'),
          isTrue,
        );
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test('Windows TUN lifecycle never changes System Proxy', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-tun-lifecycle-test-',
    );
    final host = _FakeWindowsHost();
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
      );
      await backend.initialize();
      await backend.updateSettings({
        'tunEnabled': true,
        'systemProxyEnabled': false,
      });
      host.calls.clear();

      await backend.connect('server');
      expect(host.calls, [
        'validateTun',
        'stopSpeedtest',
        'start:tun',
        'ready:10809',
      ]);

      await backend.disconnect();
      expect(host.calls, [
        'validateTun',
        'stopSpeedtest',
        'start:tun',
        'ready:10809',
        'disable',
        'stopSpeedtest',
        'stop',
      ]);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test(
    'native TUN waits for the adapter and restores proxy on failure',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-native-tun-ready-',
      );
      final host = _FakeWindowsHost();
      final awaitingAdapter = Completer<void>();
      final adapter = Completer<void>();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        tunReadinessProbe: () {
          awaitingAdapter.complete();
          return adapter.future;
        },
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.connect('server');
        final toggle = backend.updateSettings({'tunEnabled': true});
        final rejected = expectLater(toggle, throwsA(isA<PlatformException>()));
        await awaitingAdapter.future.timeout(const Duration(seconds: 2));
        expect(
          (await backend.initialize())['connection'],
          containsPair('state', 'restarting'),
        );
        adapter.completeError(
          PlatformException(
            code: 'tun_adapter',
            message: 'Wintun adapter setup failed',
          ),
        );
        await rejected;
        final state = await backend.initialize();
        expect(state['connection'], containsPair('state', 'connected'));
        expect(state['settings'], containsPair('tunEnabled', false));
        expect(host.running, isTrue);
        expect(host.calls, containsAllInOrder(['start:tun', 'stop', 'start']));
      } finally {
        if (awaitingAdapter.isCompleted && !adapter.isCompleted) {
          adapter.complete();
        }
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test('sing-box TUN pipeline starts and stops in dependency order', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-singbox-tun-lifecycle-test-',
    );
    final host = _FakeWindowsHost();
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        useSingBoxTunFrontend: true,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
        tunReadinessProbe: () async {},
      );
      await backend.initialize();
      await backend.updateSettings({
        'tunEnabled': true,
        'systemProxyEnabled': false,
        'blockQuic': true,
        'muxEnabled': true,
        'muxConcurrency': 16,
      });
      host.calls.clear();

      await backend.connect('server');
      expect(host.calls, [
        'validateTunFrontend',
        'stopSpeedtest',
        'start',
        'ready:10808',
        'ready:10809',
        'startTunFrontend',
      ]);
      final xrayConfig = jsonDecode(host.lastXrayConfig!) as Map;
      expect(
        (xrayConfig['inbounds'] as List).whereType<Map>().any(
          (inbound) => inbound['protocol'] == 'tun',
        ),
        isFalse,
      );
      expect(
        ((xrayConfig['routing'] as Map)['rules'] as List).whereType<Map>().any(
          (rule) => rule['outboundTag'] == 'dns-out',
        ),
        isFalse,
      );
      expect(
        ((xrayConfig['routing'] as Map)['rules'] as List).whereType<Map>().any(
          (rule) =>
              rule['network'] == 'udp' &&
              rule['port'] == '443' &&
              rule['outboundTag'] == 'blocked',
        ),
        isTrue,
      );
      expect((xrayConfig['outbounds'] as List).first['mux'], {
        'enabled': true,
        'concurrency': 16,
        'xudpConcurrency': 16,
        'xudpProxyUDP443': 'reject',
      });

      await backend.restartService();
      expect(
        host.calls,
        containsAllInOrder([
          'stopTunFrontend',
          'stop',
          'validateTunFrontend',
          'start',
          'startTunFrontend',
        ]),
      );

      host.calls.clear();
      await backend.disconnect();
      expect(host.calls, [
        'disable',
        'stopSpeedtest',
        'stopTunFrontend',
        'stop',
      ]);
      expect(host.running, isFalse);
      expect(host.tunFrontendRunning, isFalse);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('sing-box TUN startup failure rolls Xray back completely', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-singbox-tun-rollback-test-',
    );
    final host = _FakeWindowsHost()
      ..tunStartFailure = PlatformException(
        code: 'tun_startup',
        message: 'sing-box failed',
      );
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        useSingBoxTunFrontend: true,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        tunReadinessProbe: () async {},
      );
      await backend.initialize();
      await backend.updateSettings({
        'tunEnabled': true,
        'systemProxyEnabled': false,
      });
      host.calls.clear();

      await expectLater(backend.connect('server'), throwsA(isA<Object>()));

      expect(
        host.calls,
        containsAllInOrder([
          'start',
          'startTunFrontend',
          'disable',
          'stopTunFrontend',
          'stop',
        ]),
      );
      expect(host.running, isFalse);
      expect(host.tunFrontendRunning, isFalse);
      expect(
        (await backend.initialize())['connection'],
        containsPair('state', 'error'),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('sing-box TUN monitor stops Xray when the frontend exits', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-singbox-tun-monitor-test-',
    );
    final host = _FakeWindowsHost();
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        useSingBoxTunFrontend: true,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
        tunReadinessProbe: () async {},
      );
      await backend.initialize();
      await backend.updateSettings({
        'tunEnabled': true,
        'systemProxyEnabled': false,
      });
      await backend.connect('server');
      host
        ..calls.clear()
        ..tunFrontendRunning = false;

      await Future<void>.delayed(const Duration(milliseconds: 1150));

      final connection =
          (await backend.initialize())['connection'] as Map<dynamic, dynamic>;
      expect(connection['state'], 'error');
      expect('${connection['error']}', contains('sing-box TUN exited'));
      expect(host.calls, containsAllInOrder(['stopTunFrontend', 'stop']));
      expect(host.running, isFalse);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('TUN ping uses the active Xray proxy without a second Core', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-tun-ping-test-',
    );
    final host = _FakeWindowsHost();
    final events = <Map<dynamic, dynamic>>[];
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
        tunReadinessProbe: () async {},
        endpointLatencyProbe: (_) async => 999,
        realDelayProbe: (port) async {
          expect(port, 10809);
          return 42;
        },
      );
      await backend.initialize();
      await backend.updateSettings({
        'tunEnabled': true,
        'systemProxyEnabled': false,
      });
      await backend.connect('server');
      host.calls.clear();
      final subscription = backend.events.listen(events.add);

      await backend.pingServer('server');

      await subscription.cancel();
      expect(host.calls, isNot(contains('startSpeedtest')));
      expect(
        events
            .where((event) => event['type'] == 'serverPing')
            .map((event) => event['data'] as Map)
            .last,
        containsPair('ping', 42),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test(
    'System Proxy and TUN choices survive exit and startup recovery',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-proxy-pref-',
      );
      try {
        final host = _FakeWindowsHost()..proxyState = 'clear';
        WindowsPlatformBackend open(_FakeWindowsHost host) =>
            WindowsPlatformBackend(
              remoteAccess: _AllowedRemoteAccess(),
              autoStartCore: false,
              localPortPreflight: (_) async {},
              host: host,
              dataDirectory: directory,
              proxyReadinessProbe: (_) async {},
            );
        final first = open(host);
        final fresh = await first.initialize();
        expect(fresh['settings']['systemProxyEnabled'], isFalse);
        await _seedConnectableServer(directory);
        final original = open(host);
        await original.initialize();
        await original.updateSettings({'tunEnabled': true});
        await original.connect('server');
        await original.setSystemProxy();
        await original.exitApplication();
        // Native tray shutdown releases the temporary Windows proxy.
        await host.disableSystemProxy();
        expect(host.proxyState, 'clear');

        final reopened = open(host);
        final restored = await reopened.initialize();
        expect(restored['settings']['tunEnabled'], isTrue);
        expect(restored['settings']['systemProxyEnabled'], isTrue);
        expect(restored['settings']['systemProxyState'], 'clear');
        await reopened.connect('server');
        expect(host.proxyState, 'niran');
        expect(restored['settings']['systemProxyState'], 'niran');
        await reopened.clearSystemProxy();
        await reopened.exitApplication();
        final cleared = await open(host).initialize();
        expect(cleared['settings']['systemProxyEnabled'], isFalse);
        expect(cleared['settings']['tunEnabled'], isTrue);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'rapid network edits use latest values and restart at most once',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'niran-setting-batch-',
      );
      final host = _FakeWindowsHost();
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
      );
      try {
        await _seedConnectableServer(directory);
        await backend.initialize();
        await backend.connect('server');
        host.calls.clear();

        await Future.wait([
          backend.updateSettings({'muxEnabled': true}),
          backend.updateSettings({'muxEnabled': false}),
        ]);
        expect(host.calls, isNot(contains('stop')));

        final results = await Future.wait([
          backend.updateSettings({'muxEnabled': true}),
          backend.updateSettings({'muxConcurrency': 16}),
        ]);
        expect(host.calls.where((call) => call == 'stop'), hasLength(1));
        expect(results.last['muxEnabled'], isTrue);
        expect(results.last['muxConcurrency'], 16);
      } finally {
        await backend.disconnect();
        await directory.delete(recursive: true);
      }
    },
  );

  test('Clear System Proxy leaves Xray and local proxies running', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-clear-proxy-test-',
    );
    final host = _FakeWindowsHost();
    late WindowsPlatformBackend backend;
    try {
      await _seedConnectableServer(directory);
      backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
      );
      await backend.initialize();
      host.calls.clear();
      await backend.connect('server');

      await backend.clearSystemProxy();
      expect(host.running, isTrue);
      expect(host.calls.last, 'clear');
      expect(host.calls, isNot(contains('stop')));

      await backend.setSystemProxy();
      expect(host.running, isTrue);
      expect(host.calls.sublist(host.calls.length - 2), [
        'ready:10809',
        'enable:10809',
      ]);
    } finally {
      await backend.disconnect();
      await directory.delete(recursive: true);
    }
  });

  test('TUN prerequisite failure preserves running Core and proxy', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-tun-preflight-test-',
    );
    final host = _FakeWindowsHost();
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
      );
      await backend.initialize();
      await backend.connect('server');
      host.calls.clear();
      host.tunValidationFailure = PlatformException(
        code: 'tun_privilege',
        message: 'TUN mode requires administrator privileges.',
      );

      await expectLater(
        backend.updateSettings({'tunEnabled': true}),
        throwsA(isA<PlatformException>()),
      );

      expect(host.calls, ['validateTun']);
      expect(host.running, isTrue);
      expect(
        (await backend.initialize())['connection'],
        containsPair('state', 'connected'),
      );
      expect(
        (await backend.initialize())['settings'],
        containsPair('tunEnabled', false),
      );
      await backend.disconnect();
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('TUN prerequisite failure before connect never starts Core', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-tun-connect-preflight-test-',
    );
    final host = _FakeWindowsHost();
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
      );
      await backend.initialize();
      await backend.updateSettings({'tunEnabled': true});
      host.calls.clear();
      host.tunValidationFailure = PlatformException(
        code: 'tun_privilege',
        message: 'TUN mode requires administrator privileges.',
      );

      await expectLater(
        backend.connect('server'),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'tun_privilege',
          ),
        ),
      );

      expect(host.calls, ['validateTun', 'disable', 'stopSpeedtest', 'stop']);
      expect(host.running, isFalse);
      expect(
        (await backend.initialize())['connection'],
        containsPair('state', 'error'),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('System Proxy enable failure restores proxy and stops Xray', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-enable-failure-test-',
    );
    final host = _FakeWindowsHost()
      ..enableFailure = PlatformException(
        code: 'proxy',
        message: 'enable failed',
      );
    try {
      await _seedConnectableServer(directory, systemProxyEnabled: true);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (port) async => host.calls.add('ready:$port'),
      );
      await backend.initialize();
      host.calls.clear();

      await expectLater(backend.connect('server'), throwsA(isA<Object>()));
      expect(host.calls, [
        'start',
        'ready:10809',
        'enable:10809',
        'disable',
        'stopSpeedtest',
        'stop',
      ]);
      expect(
        (await backend.initialize())['connection'],
        containsPair('state', 'error'),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('Xray crash reports error even when proxy restore fails', () async {
    final directory = await Directory.systemTemp.createTemp(
      'niraN-crash-test-',
    );
    final host = _FakeWindowsHost();
    try {
      await _seedConnectableServer(directory);
      final backend = WindowsPlatformBackend(
        remoteAccess: _AllowedRemoteAccess(),
        autoStartCore: false,
        localPortPreflight: (_) async {},
        host: host,
        dataDirectory: directory,
        proxyReadinessProbe: (_) async {},
      );
      await backend.initialize();
      await backend.connect('server');
      host
        ..running = false
        ..disableFailure = PlatformException(
          code: 'proxy',
          message: 'restore failed',
        );

      await Future<void>.delayed(const Duration(milliseconds: 1150));
      final connection =
          (await backend.initialize())['connection'] as Map<dynamic, dynamic>;
      expect(connection['state'], 'error');
      expect('${connection['error']}', contains('cleanup failed'));

      host.disableFailure = null;
      await backend.disconnect();
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('official bundled Xray accepts a generated Windows config', () async {
    final xray = File('windows/xray/bin/xray-v26.11.9.exe');
    if (!await xray.exists()) return;
    final directory = await Directory.systemTemp.createTemp('niraN-xray-test-');
    final config = File('${directory.path}\\config.json');
    try {
      await config.writeAsString(
        builder.build(
          server: WindowsServerRecord(
            id: 'server',
            name: 'Server',
            country: 'DE',
            protocol: 'vless',
            address: 'example.com',
            port: 443,
            credential: '00000000-0000-4000-8000-000000000001',
            transport: 'ws',
            security: 'tls',
            parameters: const {
              'host': 'cdn.example.com',
              'sni': 'example.com',
              'path': '/edge?ed=2560',
              'alpn': 'http/1.1',
              'fp': 'unsafe',
              'cs': 'TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384',
              'fm':
                  '{"tcp":[{"type":"fragment","settings":{"packets":"tlshello","length":"1-1","delay":"1-2"}}]}',
            },
          ),
          settings: {
            ..._settings(),
            'dnsQueryStrategy': 'UseSystem',
            'dnsParallelQuery': true,
            'dnsServeStale': true,
            'directTargetStrategy': 'UseIPv4',
            'proxyTargetStrategy': 'UseIP',
            'proxyDialStrategy': 'UseIP',
            'happyEyeballs': true,
          },
        ),
      );
      final result = await Process.run(xray.absolute.path, [
        'run',
        '-test',
        '-c',
        config.path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('official bundled Xray accepts the Windows TUN schema', () async {
    final xray = File('windows/xray/bin/xray-v26.11.9.exe');
    if (!await xray.exists()) return;
    final directory = await Directory.systemTemp.createTemp(
      'niraN-xray-tun-test-',
    );
    try {
      for (final mode in const ['global', 'bypassIran']) {
        final config = File('${directory.path}\\config-$mode.json');
        await config.writeAsString(
          builder.build(
            server: WindowsServerRecord(
              id: 'server',
              name: 'Server',
              country: 'DE',
              protocol: 'vless',
              address: 'example.com',
              port: 443,
              credential: '00000000-0000-4000-8000-000000000001',
              transport: 'tcp',
              security: 'tls',
              parameters: const {'sni': 'example.com'},
            ),
            settings: {
              ..._settings(),
              'tunEnabled': true,
              'enableUdp': false,
              'routingMode': mode,
              'vpnInterfaceIpv6Address': 'fdfe:dcba:9876::5/126',
            },
            iranCidrs: const ['2.144.0.0/14', '2001:470:1f0b::/48'],
          ),
        );
        final result = await Process.run(xray.absolute.path, [
          'run',
          '-test',
          '-c',
          config.path,
        ]);
        expect(
          result.exitCode,
          0,
          reason: '$mode: ${result.stdout}\n${result.stderr}',
        );
      }
    } finally {
      await directory.delete(recursive: true);
    }
  });
}

Map<String, Object?> _settings() => {
  'connectionMode': 'proxy',
  'systemProxyEnabled': true,
  'tunEnabled': false,
  'routingMode': 'global',
  'enableLocalDns': true,
  'enableFakeDns': false,
  'remoteDns': 'https://dns.google/dns-query',
  'localSocksPort': 10808,
  'localHttpPort': 10809,
  'vpnDns': '1.1.1.1',
  'vpnInterfaceAddress': '10.10.14.1/30',
  'vpnInterfaceIpv6Address': 'fdfe:dcba:9876::1/126',
  'vpnMtu': 1500,
  'domainStrategy': 'AsIs',
  'sniffingEnabled': true,
  'routeOnly': false,
  'enableIpv6': true,
  'preferIpv6': false,
};

Future<void> _seedConnectableServer(
  Directory directory, {
  bool systemProxyEnabled = false,
}) async {
  final server = WindowsServerRecord(
    id: 'server',
    name: 'Server',
    country: 'DE',
    protocol: 'vless',
    address: 'example.com',
    port: 443,
    credential: '00000000-0000-4000-8000-000000000001',
    transport: 'tcp',
    security: 'tls',
    parameters: const {'sni': 'example.com'},
  );
  await File('${directory.path}\\subscription-cache.json').writeAsString(
    jsonEncode({
      'servers': [server.toPrivateJson()],
      'usage': <String, Object?>{},
      'lastUpdated': DateTime.now().millisecondsSinceEpoch,
    }),
  );
  await File('${directory.path}\\state.json').writeAsString(
    jsonEncode({
      'selectedId': server.id,
      'hiddenIds': <String>[],
      'settings': {
        'routingMode': 'global',
        'ipCheckUrl': '',
        'systemProxyEnabled': systemProxyEnabled,
      },
      'openCount': 0,
    }),
  );
}

Future<void> _seedCustomPreflightTarget(Directory directory) async {
  await _seedConnectableServer(directory);
  final file = File('${directory.path}/subscription-cache.json');
  final stored = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  final profile = const WindowsCustomProfileCodec().fromJsonPayload(
    '{"outbounds":[{"protocol":"freedom"}]}',
    id: 'preflight_target',
    name: 'Custom target',
  );
  (stored['servers'] as List).add(
    WindowsServerRecord.fromCustom(profile).toPrivateJson(),
  );
  await file.writeAsString(jsonEncode(stored));
}

final class _FakeWindowsHost
    implements WindowsNativeHostApi, WindowsRestartHostApi {
  bool failRestart = false;
  @override
  Future<void> restartApplication({bool asAdministrator = false}) async {
    if (failRestart) throw PlatformException(code: 'restart_failed');
  }

  bool failProtection = false;
  Completer<String>? pendingProtection;
  Completer<void>? protectionStarted;
  final List<String> calls = [];
  final List<String> coreLogs = [];
  bool running = false;
  Object? enableFailure;
  Object? disableFailure;
  Object? tunValidationFailure;
  Object? tunStartFailure;
  String proxyState = 'niran';
  String coreVersion = 'v26.7.28';
  Object? coreVersionFailure;
  bool tunFrontendRunning = false;
  String? lastXrayConfig;
  Future<void> Function(String)? checkSpeedtestConfig;

  @override
  Future<Map<dynamic, dynamic>> getBuildConfig() async => {
    'subscriptionUrl': '',
    'telegramUrl': '',
    'telegramContact': '',
    'appVersion': '0.1.0',
    'expectedCoreVersion': 'v26.7.28',
  };

  @override
  Future<Map<dynamic, dynamic>> getDeviceRegistrationInfo() async => const {};

  @override
  Future<String> protectData(String value) async {
    if (pendingProtection case final pending?) {
      pendingProtection = null;
      protectionStarted?.complete();
      return pending.future;
    }
    if (failProtection) throw StateError('Secure storage unavailable');
    return base64Encode(utf8.encode(value));
  }

  @override
  Future<String> unprotectData(String value) async =>
      utf8.decode(base64Decode(value));

  @override
  Future<void> exitApplication() async {}

  @override
  Future<void> validateTunPrerequisites() async {
    calls.add('validateTun');
    if (tunValidationFailure case final failure?) throw failure;
  }

  @override
  Future<void> validateTunFrontendPrerequisites() async {
    calls.add('validateTunFrontend');
    if (tunValidationFailure case final failure?) throw failure;
  }

  @override
  Future<String> getXrayVersion() async {
    if (coreVersionFailure case final failure?) throw failure;
    return coreVersion;
  }

  @override
  Future<String> getSingBoxVersion() async => '1.14.0';

  @override
  Future<bool> recoverSystemProxy() async => false;

  @override
  Future<List<String>> drainXrayLogs() async {
    final result = List<String>.of(coreLogs);
    coreLogs.clear();
    return result;
  }

  @override
  Future<Map<dynamic, dynamic>> getXrayStatus() async => {
    'running': running,
    if (!running) 'exitCode': 23,
  };

  @override
  Future<void> disableSystemProxy() async {
    calls.add('disable');
    if (disableFailure case final failure?) throw failure;
    proxyState = 'clear';
  }

  @override
  Future<void> clearSystemProxy() async {
    calls.add('clear');
    proxyState = 'clear';
  }

  @override
  Future<void> enableSystemProxy(int httpPort) async {
    calls.add('enable:$httpPort');
    if (enableFailure case final failure?) throw failure;
    proxyState = 'niran';
  }

  @override
  Future<String> getSystemProxyState(int httpPort) async => proxyState;

  @override
  Future<void> openExternalUrl(String url) async {}

  @override
  Future<void> startXray(String configPath, {required bool tunMode}) async {
    calls.add(tunMode ? 'start:tun' : 'start');
    lastXrayConfig = await File(configPath).readAsString();
    running = true;
  }

  @override
  Future<void> stopXray() async {
    calls.add('stop');
    running = false;
  }

  @override
  Future<void> startSingBox(String configPath) async {
    calls.add('startSingBox');
    lastXrayConfig = await File(configPath).readAsString();
    running = true;
  }

  @override
  Future<void> stopSingBox() async {
    calls.add('stopSingBox');
    running = false;
  }

  @override
  Future<Map<dynamic, dynamic>> getSingBoxStatus() => getXrayStatus();
  @override
  Future<List<String>> drainSingBoxLogs() async => const [];
  @override
  Future<void> startSpeedtestSingBox(String configPath) async {
    calls.add('startSpeedtestSingBox');
  }

  @override
  Future<void> startTunFrontend(String configPath) async {
    calls.add('startTunFrontend');
    if (tunStartFailure case final failure?) throw failure;
    tunFrontendRunning = true;
  }

  @override
  Future<void> stopTunFrontend() async {
    calls.add('stopTunFrontend');
    tunFrontendRunning = false;
  }

  @override
  Future<Map<dynamic, dynamic>> getTunFrontendStatus() async => {
    'running': tunFrontendRunning,
    if (!tunFrontendRunning) 'exitCode': 0,
  };

  @override
  Future<List<String>> drainTunFrontendLogs() async => const [];

  @override
  Future<void> startSpeedtestXray(String configPath) async {
    calls.add('startSpeedtest');
    await checkSpeedtestConfig?.call(configPath);
  }

  @override
  Future<void> stopSpeedtestXray({String? configPath}) async {
    calls.add('stopSpeedtest');
  }
}

final class _SourceOrderRemote implements RemoteAccessController {
  bool fail = false;
  Completer<RemoteSubscription>? pending;
  @override
  Future<void> requireAllowed() async {}
  @override
  Future<RemoteSubscription> fetchSubscription() async {
    if (pending != null) return pending!.future;
    if (fail) throw const HttpException('Offline');
    return RemoteSubscription(
      utf8.encode(
        [
          'vless://00000000-0000-4000-8000-000000000001@one.example:443?security=tls&type=tcp#First',
          'vless://00000000-0000-4000-8000-000000000002@two.example:443?security=tls&type=tcp#Second',
          'vless://00000000-0000-4000-8000-000000000003@three.example:443?security=tls&type=tcp#Third',
        ].join('\n'),
      ),
      null,
    );
  }
}

final class _AllowedRemoteAccess implements RemoteAccessController {
  int checks = 0;
  DeviceAccessException? failure;

  @override
  Future<void> requireAllowed() async {
    checks++;
    if (failure case final error?) throw error;
  }

  @override
  Future<RemoteSubscription> fetchSubscription() async {
    await requireAllowed();
    return const RemoteSubscription([], null);
  }
}

final class _DelayedRemoteAccess implements RemoteAccessController {
  final Completer<void> _completer = Completer<void>();
  bool started = false;

  void complete() {
    if (!_completer.isCompleted) _completer.complete();
  }

  @override
  Future<void> requireAllowed() {
    started = true;
    return _completer.future;
  }

  @override
  Future<RemoteSubscription> fetchSubscription() async {
    await requireAllowed();
    return const RemoteSubscription([], null);
  }
}

final class _FakeAutoStartController implements AutoStartController {
  final List<bool> values = [];

  @override
  Future<void> setEnabled(bool enabled) async => values.add(enabled);
}
