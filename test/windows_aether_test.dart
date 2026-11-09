import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/aether/windows_aether_options.dart';
import 'package:niran/platform/windows/aether/windows_aether_arguments.dart';
import 'package:niran/platform/windows/aether/windows_aether_session.dart';
import 'package:niran/platform/windows/aether/windows_aether_job.dart';

void main() {
  test(
    'endpoint history validates protocol roles and cannot inject core flags',
    () {
      final value = WindowsAetherOptions.fromJson({
        'protocol': 'wg',
        'endpointHistory': {
          'masque': {'endpoint': '162.159.192.1:443'},
          'wg': {'endpoint': '162.159.193.1:2408'},
        },
      });
      expect(value.toJson()['endpointHistory'], contains('wg'));
      expect(
        () => WindowsAetherOptions.fromJson({
          'endpointHistory': {
            'wg': {'config': 'private'},
          },
        }),
        throwsFormatException,
      );
      expect(
        () => WindowsAetherOptions.fromJson({
          'endpointHistory': {
            'wg': {'outerEndpoint': '1.1.1.1:443'},
          },
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'local readiness does not require working upstream or SOCKS greeting',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = <Socket>[];
      final subscription = server.listen(accepted.add);
      try {
        expect(
          await WindowsAetherSession.localListenerReady(
            server.port,
          ).timeout(const Duration(seconds: 1)),
          true,
        );
      } finally {
        for (final socket in accepted) {
          socket.destroy();
        }
        await subscription.cancel();
        await server.close();
      }
    },
  );

  WindowsAetherOptions options(Map<String, dynamic> value) =>
      WindowsAetherOptions.fromJson(value);
  test('five modes preserve core protocol, hop identities and scan flags', () {
    for (final mode in WindowsAetherOptions.protocols) {
      final o = options({'protocol': mode});
      final argv = WindowsAetherArguments.build(o, 20000);
      expect(
        argv[argv.indexOf('--protocol') + 1],
        mode == 'wg-over-masque' ? 'gool' : mode,
      );
      expect(argv.contains('--gool-classic'), mode == 'gool');
      expect(
        WindowsAetherArguments.keyFiles(mode).length,
        ['wg', 'masque'].contains(mode) ? 1 : 2,
      );
      if (mode == 'gool') expect(argv, contains('--wiw-scan'));
      if (mode == 'mim') expect(argv, contains('--mim-scan'));
      if (o.overMasque) expect(argv, contains('--tls-verify'));
    }
    expect(
      WindowsAetherArguments.keyFiles('wg-over-masque').last,
      'aether-masque-gool.toml',
    );
  });
  test('legacy Android transport and two-hop endpoint normalize safely', () {
    expect(options({'mode': 'wireguard', 'carrier': 'h3'}).carrier, 'udp');
    final legacy = options({
      'mode': 'wireguard-over-masque',
      'endpoint': '162.159.199.65:443',
    });
    expect(legacy.text('outerEndpoint'), '162.159.199.65:443');
    expect(
      () => options({'protocol': 'wg', 'carrier': 'h2'}),
      throwsFormatException,
    );
    expect(
      () => options({'protocol': 'mim', 'endpoint': '1.1.1.1:443'}),
      throwsFormatException,
    );
    expect(
      () => options({
        'protocol': 'gool',
        'outerEndpoint': '1.1.1.1:2408',
        'innerEndpoint': '1.1.1.1:2408',
      }),
      throwsFormatException,
    );
    expect(
      () => options({
        'protocol': 'gool',
        'outerEndpoint': '1.1.1.1:443',
        'innerEndpoint': '1.1.1.1:2408',
      }),
      throwsFormatException,
    );
  });
  test(
    'rejects arbitrary flags, config paths and invalid transport settings',
    () {
      for (final value in [
        {'command': '--no-tls-verify'},
        {'dns': '--upstream'},
        {'dns': 'x\n--upstream'},
        {'endpoint': 'user:pass@host:443'},
        {'endpoint': '1.1.1.1:0'},
        {'fragment': true},
        {'startupTimeoutSeconds': 301},
        {'fingerprint': 'fake'},
      ]) {
        expect(() => options(value), throwsFormatException);
      }
    },
  );
  test(
    'HTTP2 suppresses UDP noise and maps real fragmentation, ECH and TLS flags',
    () {
      final o = options({
        'protocol': 'masque',
        'carrier': 'h2',
        'obfuscation': 'gfw',
        'fragment': true,
        'fragmentSize': '10-100',
        'fragmentDelay': '1-5',
        'ech': true,
        'fingerprint': 'chrome-120',
      });
      final argv = WindowsAetherArguments.build(o, 20000);
      expect(
        argv,
        containsAll([
          '--h2',
          '--fragment',
          '--fragment-size',
          '10-100',
          '--ech',
          '--tls-verify',
          '--tls-ciphers',
          '--tls-sigalgs',
        ]),
      );
      expect(argv, isNot(contains('--noize')));
    },
  );
  test(
    'mixed protocol scan retains inner WG endpoint and reverse registration route',
    () {
      final o = options({
        'protocol': 'wg-over-masque',
        'outerEndpoint': '1.1.1.1:443',
        'innerEndpoint': '1.0.0.1:2408',
        'psiphon': 'reverse',
        'registrationApi': 'api.example:443',
      });
      final scan = WindowsAetherArguments.build(o, 20000, scan: true);
      expect(scan, isNot(contains('--peer')));
      expect(
        scan,
        containsAll([
          '--gool-peer',
          '1.0.0.1:2408',
          '--psiphon-reverse',
          '--h2',
        ]),
      );
      final registration = WindowsAetherArguments.build(
        o,
        20000,
        register: true,
      );
      expect(
        registration,
        containsAll([
          '--register',
          'gool',
          '--api-address',
          'api.example:443',
          '--psiphon-reverse',
        ]),
      );
    },
  );
  test(
    'chain exposes Psiphon on requested port and reserves separate tunnel port',
    () {
      final argv = WindowsAetherArguments.build(
        options({'psiphon': 'chain'}),
        20000,
      );
      expect(argv[argv.indexOf('--bind') + 1], '127.0.0.1:20001');
      expect(argv[argv.indexOf('--psiphon-bind') + 1], '127.0.0.1:20000');
    },
  );
  test(
    'actual scan log formats preserve both hops including bracketless IPv6',
    () {
      expect(
        WindowsAetherScanResult.parse(
          'masque',
          'selected MASQUE gateway 1.1.1.1:443',
        )?.endpoint,
        '1.1.1.1:443',
      );
      expect(
        WindowsAetherScanResult.parse(
          'wg',
          'selected WireGuard endpoint 2606:4700::1:2408',
        )?.endpoint,
        '[2606:4700::1]:2408',
      );
      expect(
        WindowsAetherScanResult.parse(
          'gool',
          'using cloudflare edge 1.1.1.1:2408 (outer) and 1.0.0.1:2408 (inner)',
        )?.innerEndpoint,
        '1.0.0.1:2408',
      );
      expect(
        WindowsAetherScanResult.parse(
          'mim',
          'masque-in-masque ready: 1.1.1.1:443 (outer) and 1.0.0.1:443 (inner)',
        )?.innerEndpoint,
        '1.0.0.1:443',
      );
      expect(
        WindowsAetherScanResult.parse(
          'wg-over-masque',
          'gool ready: masque 1.1.1.1:443 carries wireguard 1.0.0.1:2408',
        )?.innerEndpoint,
        '1.0.0.1:2408',
      );
    },
  );
  test(
    'stock runtime cannot launch without verified patched provenance',
    () async {
      final dir = await Directory.systemTemp.createTemp('niran-aether-test-');
      try {
        final exe = File('${dir.path}/aether.exe');
        await exe.writeAsBytes([0]);
        final runtime = WindowsAetherSession(
          executablePath: exe.path,
          stateDirectory: '${dir.path}/state',
        );
        await expectLater(
          runtime.verifyRuntime(),
          throwsA(isA<FileSystemException>()),
        );
        await File('${dir.path}/runtime-manifest.json').writeAsString(
          jsonEncode({
            'sourceTag': 'v2.4.0',
            'tlsVerified': false,
            'aetherSha256': 'invalid',
          }),
        );
        await expectLater(
          runtime.verifyRuntime(),
          throwsA(isA<FileSystemException>()),
        );
        await runtime.stop();
      } finally {
        await dir.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
  test(
    'identity validation requires real key field names and every hop',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'niran-aether-identities-',
      );
      final key = base64Encode(List<int>.filled(32, 7));
      final valid =
          'device_id = "test-device"\naccess_token = "test-token"\nwg_private_key = "$key"\nwg_peer_public_key = "$key"\n';
      try {
        await File('${dir.path}/aether-wg.toml').writeAsString(valid);
        expect(await WindowsAetherSession.identityComplete(dir, 'wg'), isTrue);
        expect(
          await WindowsAetherSession.identityComplete(dir, 'gool'),
          isFalse,
        );
        await File('${dir.path}/aether-wg-secondary.toml').writeAsString(valid);
        expect(
          await WindowsAetherSession.identityComplete(dir, 'gool'),
          isTrue,
        );
        await File(
          '${dir.path}/aether-wg-secondary.toml',
        ).writeAsString('certificate = """\n$valid\n"""');
        expect(
          await WindowsAetherSession.identityComplete(dir, 'gool'),
          isFalse,
        );
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'packaged runtime verifies TLS provenance, bootstrap and dependencies',
    () async {
      final executable =
          '${Directory.current.path}/windows/aether/bin/aether.exe';
      final session = WindowsAetherSession(
        executablePath: executable,
        stateDirectory: '${Directory.systemTemp.path}/unused-aether-preflight',
      );
      await session.verifyRuntime();
      await session.stop();
    },
    skip:
        !Platform.isWindows ||
        !File(
          '${Directory.current.path}/windows/aether/bin/aether.exe',
        ).existsSync(),
  );
  test(
    'Windows job terminates a harmless owned child with bounded wait',
    () async {
      final child = await Process.start('C:\\Windows\\System32\\ping.exe', [
        '-n',
        '60',
        '127.0.0.1',
      ]);
      final job = WindowsAetherJob.attach(child.pid);
      child.stdout.drain<void>();
      child.stderr.drain<void>();
      job.terminate();
      job.terminate();
      expect(
        await child.exitCode.timeout(const Duration(seconds: 5)),
        isNot(0),
      );
    },
    skip: !Platform.isWindows,
  );
}
