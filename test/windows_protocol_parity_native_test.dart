import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_subscription_parser.dart';
import 'package:niran/platform/windows/windows_xray_config_builder.dart';

void main() {
  test(
    'packaged Xray accepts generated HTTP and h2c ECH helper without connecting',
    () async {
      if (!Platform.isWindows) return;
      const parser = WindowsSubscriptionParser();
      const builder = WindowsXrayConfigBuilder();
      final executable = File('windows/xray/bin/xray-v26.7.28.exe').absolute;
      final directory = await Directory.systemTemp.createTemp(
        'niran-parity-config-',
      );
      try {
        final http = parser
            .parse(
              'vless://00000000-0000-4000-8000-000000000001@example.com:80?security=none&encryption=none&type=tcp&headerType=http&host=cdn.example.com&path=%2F#Synthetic',
            )
            .single;
        final tls = parser
            .parse(
              'vless://00000000-0000-4000-8000-000000000002@example.com:443?security=tls&type=ws&path=%2F&sni=origin.example&fp=chrome#Synthetic',
            )
            .single;
        final ech = tls.copyWithParameters({
          ...tls.parameters,
          'echConfigList': 'h2c://1.1.1.1/dns-query',
          'echOutbound': jsonEncode({
            'tag': 'tls-repack-dns',
            'protocol': 'direct',
            'settings': {'redirect': '1.1.1.1:443'},
            'streamSettings': {
              'security': 'tls',
              'tlsSettings': {
                'serverName': 'www.microsoft.com',
                'verifyPeerCertByName': 'fromMitM,www.microsoft.com',
                'alpn': ['fromMitM'],
                'fingerprint': 'chrome',
              },
            },
          }),
        });
        final configs = [
          builder.build(server: http, settings: {}),
          builder.build(server: ech, settings: {}),
          builder.buildSpeedtest(
            servers: [http, ech, ech],
            settings: {},
            socksPorts: [19081, 19082, 19083],
            httpPorts: [19091, 19092, 19093],
          ),
        ];
        for (var i = 0; i < configs.length; i++) {
          final config = File('${directory.path}/config-$i.json');
          await config.writeAsString(configs[i]);
          final result = await Process.run(executable.path, [
            'run',
            '-test',
            '-c',
            config.path,
          ]);
          expect(
            result.exitCode,
            0,
            reason: 'Synthetic config $i: ${result.stdout}\n${result.stderr}',
          );
        }
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}
