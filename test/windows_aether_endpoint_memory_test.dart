import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_real_delay.dart';
import 'package:niran/platform/windows/aether/windows_aether_endpoint_memory.dart';
import 'package:niran/platform/windows/aether/windows_aether_options.dart';
import 'package:niran/platform/windows/aether/windows_aether_session.dart';

void main() {
  test(
    'automatic Aether ping retries readiness through the same path',
    () async {
      var attempts = 0;
      final value = await measureWindowsAetherWhenReady(
        probe: (_) async => ++attempts == 1 ? -1 : 42,
        isCurrent: () => true,
        cancelled: Completer<void>().future,
        retryPause: Duration.zero,
      );
      expect(value, 42);
      expect(attempts, 2);
    },
  );

  test(
    'automatic Aether ping discards results after connection change',
    () async {
      var current = true;
      final value = await measureWindowsAetherWhenReady(
        probe: (_) async {
          current = false;
          return 42;
        },
        isCurrent: () => current,
        cancelled: Completer<void>().future,
        retryPause: Duration.zero,
      );
      expect(value, -1);
    },
  );
  test(
    'endpoint history protects, validates, scopes and expires suggestions',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'niran-endpoint-history-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/history.json');
      var now = DateTime.utc(2026, 11, 5);
      final memory = WindowsAetherEndpointMemory(
        file: file,
        protect: (value) async => base64Encode(utf8.encode(value)),
        unprotect: (value) async => utf8.decode(base64Decode(value)),
        recover: (_) async {},
        write: (target, value) async {
          await target.writeAsString(jsonEncode(value));
        },
        clock: () => now,
      );
      final options = WindowsAetherOptions.fromJson({
        'protocol': 'wg-over-masque',
      });
      const wifi = 'wifi';
      const path = WindowsAetherScanResult(
        '162.159.192.1:443',
        '[2001:db8::1]:443',
      );
      expect(await memory.suggest(options, wifi), {
        'available': false,
        'kind': wifi,
      });
      await memory.record(options, wifi, path);
      expect(await file.readAsString(), isNot(contains(path.endpoint)));
      final suggestion = await memory.suggest(options, wifi);
      expect(suggestion['endpoints'], {
        'outerEndpoint': path.endpoint,
        'innerEndpoint': path.innerEndpoint,
      });
      expect((await memory.suggest(options, 'ethernet'))['available'], false);
      expect(
        (await memory.suggest(
          WindowsAetherOptions.fromJson({
            'protocol': 'wg-over-masque',
            'carrier': 'h2',
          }),
          wifi,
        ))['available'],
        false,
      );
      now = now.add(const Duration(days: 15));
      expect((await memory.suggest(options, wifi))['available'], false);
    },
  );
}
