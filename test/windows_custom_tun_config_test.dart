import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_custom_tun_config.dart';

void main() {
  const builder = WindowsCustomTunConfigBuilder();
  const paths = [
    r'C:\niraN\xray\xray.exe',
    r'C:\niraN\sing-box\sing-box.exe',
    r'C:\niraN\aether\aether.exe',
    r'C:\niraN\aether\psiphon-tunnel-core.exe',
  ];
  String build({
    Map<String, Object?> settings = const {},
    int port = 10808,
    List<String> protected = paths,
    bool udp = true,
  }) => builder.build(
    settings: settings,
    socksPort: port,
    protectedProcessPaths: protected,
    socksUdpSupported: udp,
  );

  test('TCP, UDP and raw DNS destinations reach the custom core unchanged', () {
    final config = jsonDecode(build()) as Map;
    expect(config.containsKey('dns'), false);
    final tun = (config['inbounds'] as List).single as Map;
    expect(tun['dns_mode'], 'disabled');
    expect(tun.containsKey('dns_address'), false);
    expect(tun['auto_route'], true);
    expect(tun['strict_route'], true);
    final route = config['route'] as Map;
    expect(route['final'], 'custom-core');
    expect(route.containsKey('default_domain_resolver'), false);
    final rules = (route['rules'] as List).cast<Map>();
    expect(rules, hasLength(1));
    expect(rules.single.keys.toSet(), {'process_path', 'action', 'outbound'});
    expect(rules.single['process_path'], paths);
    expect(rules.single['outbound'], 'core-egress');
    final proxy = (config['outbounds'] as List).cast<Map>().first;
    expect(proxy['type'], 'socks');
    expect(proxy['version'], '5');
    expect(proxy['server'], '127.0.0.1');
    expect(proxy['server_port'], 10808);
    expect(proxy.containsKey('network'), false);
    expect(proxy.containsKey('udp_over_tcp'), false);
  });

  test(
    'ordinary app DNS, Iran/local bypass and filter settings cannot affect packets',
    () {
      expect(
        build(
          settings: {
            'remoteDns': 'https://dns.example/custom',
            'vpnDns': '8.8.8.8',
            'domesticDns': '1.2.3.4',
            'enableLocalDns': true,
            'enableFakeDns': true,
            'routingMode': 'bypassIran',
            'bypassIran': true,
            'localBypassMode': 'always',
            'customRulesEnabled': true,
            'customDomains': 'domain:example.com',
            'customIps': '192.168.0.0/16',
            'blockQuic': true,
            'enableUdp': false,
            'sniffingEnabled': true,
            'dnsQueryStrategy': 'UseIPv6',
            'fragmentEnabled': true,
          },
        ),
        build(),
      );
    },
  );

  test(
    'only interface addresses, MTU and enabled IP families are inherited',
    () {
      final config =
          jsonDecode(
                build(
                  settings: {
                    'enableIpv6': false,
                    'vpnInterfaceAddress': '10.88.0.1/30',
                    'vpnMtu': 1400,
                  },
                ),
              )
              as Map;
      final tun = (config['inbounds'] as List).single as Map;
      expect(tun['address'], ['10.88.0.1/30']);
      expect(tun['mtu'], 1400);
      expect(tun['interface_name'], 'niraN');
    },
  );

  test(
    'UDP must be supported, rather than silently falling through directly',
    () {
      expect(() => build(udp: false), throwsFormatException);
    },
  );

  test('protection uses exact core paths, normalized and deduplicated', () {
    final config =
        jsonDecode(build(protected: [paths.first, 'c:/niraN/xray/xray.exe']))
            as Map;
    final rule = ((config['route'] as Map)['rules'] as List).single as Map;
    expect(rule['process_path'], [paths.first]);
    for (final invalid in [
      r'xray.exe',
      r'C:\niraN\..\xray.exe',
      r'C:\*\xray.exe',
      r'C:\niraN\browser.exe',
      '',
      r'C:\niraN\xray.exe:other',
    ]) {
      expect(
        () => build(protected: [invalid]),
        throwsFormatException,
        reason: invalid,
      );
    }
    expect(() => build(protected: []), throwsFormatException);
  });

  test(
    'invalid local ports, interface prefixes and MTU fail before launching TUN',
    () {
      for (final port in [0, 1023, 65536]) {
        expect(() => build(port: port), throwsFormatException);
      }
      for (final settings in <Map<String, Object?>>[
        {'vpnInterfaceAddress': 'host.example/30'},
        {'vpnInterfaceAddress': '127.0.0.1/30'},
        {'vpnInterfaceAddress': '0.0.0.0/0'},
        {'vpnInterfaceAddress': '10.0.0.1/33'},
        {'vpnInterfaceAddress': '::1/30'},
        {'vpnInterfaceIpv6Address': '10.0.0.1/30'},
        {'vpnInterfaceIpv6Address': 'fe80::1/64'},
        {'vpnInterfaceIpv6Address': 'fd00::1/129'},
        {'vpnMtu': 1279},
        {'vpnMtu': 9001},
        {'enableIpv6': 'true'},
      ]) {
        expect(
          () => build(settings: settings),
          throwsFormatException,
          reason: '$settings',
        );
      }
    },
  );

  test(
    'generated config passes the packaged sing-box 1.14.6 offline checker',
    () async {
      final exe = File(
        r'build\windows\x64\runner\Release\sing-box\sing-box.exe',
      );
      if (!Platform.isWindows || !await exe.exists()) return;
      final version = await Process.run(exe.absolute.path, ['version']);
      expect(version.exitCode, 0);
      expect(version.stdout, startsWith('sing-box version 1.14.6'));
      final directory = await Directory.systemTemp.createTemp(
        'niran-custom-tun-check-',
      );
      try {
        for (final ipv6 in [false, true]) {
          final file = File('${directory.path}/tun-$ipv6.json');
          await file.writeAsString(build(settings: {'enableIpv6': ipv6}));
          final result = await Process.run(exe.absolute.path, [
            'check',
            '-c',
            file.path,
          ]);
          expect(
            result.exitCode,
            0,
            reason: '${result.stdout}\n${result.stderr}',
          );
        }
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}
