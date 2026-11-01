import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/platform/native_models.dart';
import 'package:niran/platform/windows/windows_server_record.dart';
import 'package:niran/platform/windows/windows_subscription_parser.dart';
import 'package:niran/platform/windows/windows_xray_config_builder.dart';

const helper =
    '  {\n  "tag": "ech-helper",\n  "protocol": "direct",\n  "settings": {"note": "a+b"}\n}  ';

WindowsServerRecord record({
  String raw = helper,
  String ech = 'h2c://resolver.example/dns-query',
  String security = 'tls',
}) => WindowsServerRecord(
  id: 'sample',
  name: 'Sample',
  country: '',
  protocol: 'vless',
  address: 'example.com',
  port: 443,
  credential: 'sample-id',
  transport: 'tcp',
  security: security,
  parameters: {'echConfigList': ech, 'echOutbound': raw},
);

Map<String, dynamic> build(WindowsServerRecord server) =>
    jsonDecode(
          const WindowsXrayConfigBuilder().build(
            server: server,
            settings: const {},
          ),
        )
        as Map<String, dynamic>;

void main() {
  test('attaches the exact helper protocol and targets it only for ECH', () {
    final config = build(record());
    final outbounds = (config['outbounds'] as List).cast<Map>();
    final proxy = outbounds.singleWhere((item) => item['tag'] == 'proxy');
    final stream = proxy['streamSettings'] as Map;
    expect((stream['tlsSettings'] as Map)['echSockopt'], {
      'dialerProxy': 'ech-helper',
    });
    expect(
      outbounds.singleWhere((item) => item['tag'] == 'ech-helper')['protocol'],
      'direct',
    );
    expect(stream['sockopt'], isNull);
  });

  test('batch probes isolate identical helper tags for each proxy', () {
    final config =
        jsonDecode(
              const WindowsXrayConfigBuilder().buildSpeedtest(
                servers: [record(), record()],
                settings: const {},
                socksPorts: [12001, 12003],
                httpPorts: [12002, 12004],
              ),
            )
            as Map;
    final outbounds = (config['outbounds'] as List).cast<Map>();
    for (var i = 0; i < 2; i++) {
      final stream =
          outbounds.singleWhere(
                (item) => item['tag'] == 'test-out-$i',
              )['streamSettings']
              as Map;
      expect((stream['tlsSettings'] as Map)['echSockopt'], {
        'dialerProxy': 'test-out-$i-ech',
      });
      expect(
        outbounds.where((item) => item['tag'] == 'test-out-$i-ech'),
        hasLength(1),
      );
    }
    expect(
      outbounds.map((item) => item['tag']).toSet().length,
      outbounds.length,
    );
  });

  for (final invalid in <String>[
    '[]',
    '{}',
    '{"tag":"ech-helper","protocol":""}',
    '{"tag":"ech-helper","protocol":"direct"} {}',
    ...[
      'proxy',
      'ProxyOther',
      'DIRECT',
      'blocked',
      'Block',
      'DNS-OUT',
      'fragment',
      ' x ',
    ].map((tag) => jsonEncode({'tag': tag, 'protocol': 'direct'})),
    jsonEncode({'tag': 'x' * 129, 'protocol': 'direct'}),
    jsonEncode({
      'tag': 'ech-helper',
      'protocol': 'direct',
      'streamSettings': {
        'sockopt': {'dialerProxy': 'proxy'},
      },
    }),
    jsonEncode({
      'tag': 'ech-helper',
      'protocol': 'direct',
      'proxySettings': {'tag': 'ech-helper'},
    }),
    jsonEncode({
      'tag': 'ech-helper',
      'protocol': 'direct',
      'nested': {
        'proxySettings': {'tag': 'missing'},
      },
    }),
    jsonEncode({
      'tag': 'ech-helper',
      'protocol': 'direct',
      'nested': {'echOutbound': {}},
    }),
    jsonEncode({
      'tag': 'ech-helper',
      'protocol': 'direct',
      'settings': {'x': 'x' * 32768},
    }),
    '{"tag":"ech-helper","protocol":"direct","settings":${'[' * 25}0${']' * 25}}',
  ]) {
    test(
      'rejects invalid helper ${invalid.length < 180 ? invalid : invalid.length}',
      () {
        expect(() => build(record(raw: invalid)), throwsFormatException);
      },
    );
  }

  test('requires TLS and an ECH config; h2c requires a helper', () {
    expect(() => build(record(security: 'none')), throwsFormatException);
    expect(() => build(record(ech: '')), throwsFormatException);
    expect(() => build(record(raw: '')), throwsFormatException);
    expect(() => build(record(raw: '', ech: 'udp://1.1.1.1')), returnsNormally);
  });

  test('direct references and freedom protocol remain valid', () {
    final config = build(
      record(
        raw: jsonEncode({
          'tag': 'ech-helper',
          'protocol': 'freedom',
          'proxySettings': {'tag': 'direct'},
          'streamSettings': {
            'sockopt': {'dialerProxy': ''},
          },
        }),
      ),
    );
    expect(
      (config['outbounds'] as List).cast<Map>().singleWhere(
        (item) => item['tag'] == 'ech-helper',
      )['protocol'],
      'freedom',
    );
  });

  test('raw pretty JSON survives metadata, snapshots and share export', () {
    final server = record();
    final restored = WindowsServerRecord.fromJson(server.toPrivateJson());
    expect(restored.parameters['echOutbound'], helper);
    expect(restored.safeMetadata(null)['echOutbound'], helper);
    final info = ServerInfo.fromMap(
      restored.safeMetadata(null),
    ).copyWith(ping: 20);
    expect((info as dynamic).echOutbound, helper);
    const parser = WindowsSubscriptionParser();
    final imported = parser.parse(parser.exportShareLink(restored)).single;
    expect(imported.parameters['echOutbound'], helper);
  });

  test('VMess preserves raw helper whitespace and literal plus signs', () {
    final payload = base64Encode(
      utf8.encode(
        jsonEncode({
          'ps': 'sample',
          'add': 'example.com',
          'port': 443,
          'id': 'sample-id',
          'net': 'tcp',
          'tls': 'tls',
          'echConfigList': 'udp://1.1.1.1',
          'echOutbound': helper,
        }),
      ),
    );
    final imported = const WindowsSubscriptionParser()
        .parse('vmess://$payload')
        .single;
    expect(imported.parameters['echOutbound'], helper);
  });

  test('URI helper JSON preserves literal unescaped plus signs', () {
    final raw =
        '{"tag":"ech-helper","protocol":"direct","settings":{"value":"a+b"}}';
    final imported = const WindowsSubscriptionParser()
        .parse(
          'vless://id@example.com:443?security=tls&ech=udp://1.1.1.1&echOutbound=$raw',
        )
        .single;
    expect(imported.parameters['echOutbound'], raw);
  });
}
