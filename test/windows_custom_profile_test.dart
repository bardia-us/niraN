import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_custom_profile.dart';
import 'package:niran/platform/windows/windows_server_record.dart';
import 'package:niran/platform/windows/windows_subscription_parser.dart';

void main() {
  test('Aether export excludes local endpoint history for older clients', () {
    const codec = WindowsCustomProfileCodec();
    final profile = codec.fromAetherPayload(
      '{"protocol":"masque","endpoint":"162.159.192.1:443","endpointHistory":{"wg":{"endpoint":"162.159.193.1:2408"}}}',
      id: 'local_history',
      name: 'Aether',
    );
    final shared = codec.decode(codec.encode(profile));
    expect(shared.payload, isNot(contains('endpointHistory')));
    expect(shared.payload, contains('162.159.192.1:443'));
    expect(profile.payload, contains('endpointHistory'));
  });

  const codec = WindowsCustomProfileCodec();
  const parser = WindowsSubscriptionParser();
  const payload =
      '{ "dns": {"servers":["1.1.1.1"]}, "outbounds": [{"protocol":"freedom"}], "routing":{"rules":[]} }';

  test('Android Aether default and all canonical protocols import safely', () {
    final android = codec.fromAetherPayload(
      '{"mode":"wireguard-over-masque","scan":"balanced","ipFamily":"v4","carrier":"h2","psiphon":"chain","psiphonMode":"auto","endpoint":"162.159.199.65:443"}',
      name: 'Android',
    );
    expect(codec.decode(codec.encode(android)).payload, android.payload);
    for (final protocol in [
      'masque',
      'wg',
      'gool',
      'mim',
      'wg-over-masque',
      'wiw',
      'warp-in-warp',
    ]) {
      final record = parser
          .parse('aether://?protocol=$protocol&psiphon=off#Aether%20Test')
          .single;
      expect(record.name, 'Aether Test');
      final options = jsonDecode(record.customProfile!.payload) as Map;
      expect(
        options['protocol'],
        const {'wiw': 'gool', 'warp-in-warp': 'gool'}[protocol] ?? protocol,
      );
    }
    final modern = codec.fromAetherUri(
      'aether://?protocol=wg-over-masque&outer=162.159.199.65%3A443',
    );
    expect(jsonDecode(modern.payload)['outerEndpoint'], '162.159.199.65:443');
    expect(
      () => codec.fromAetherUri('aether://?protocol=wg&protocol=masque'),
      throwsFormatException,
    );
    expect(
      () => codec.fromAetherPayload(
        '{"protocol":"masque","privateKey":"secret"}',
        name: 'Bad',
      ),
      throwsFormatException,
    );
  });

  test('malformed custom scheme is atomic regardless of scheme case', () {
    final result = parser.parseDetailed(
      'vless://id@example.com:443#OK\nNIRA-PROFILE://v1/broken',
    );
    expect(result.records, hasLength(1));
    expect(result.customFailures, 1);
    expect(result.requireCompleteCustomProfiles, throwsFormatException);
  });
  test('full JSON envelope preserves bytes and hides secrets in metadata', () {
    final profile = codec.fromJsonPayload(
      payload,
      id: 'json_one',
      name: 'Full JSON',
    );
    final wire = codec.encode(profile);
    final decoded = codec.decode(wire);
    expect(decoded.payload, payload);
    expect(decoded.engine, 'xray');
    final record = parser.parse(wire).single;
    expect(record.rejectionReason, isNull);
    expect(record.customProfile!.payload, payload);
    expect(record.safeMetadata(null)['canEditTls'], false);
    expect(record.safeMetadata(null)['engine'], 'xray');
    expect(jsonEncode(record.safeMetadata(null)), isNot(contains('1.1.1.1')));
    expect(
      WindowsServerRecord.fromJson(
        record.toPrivateJson(),
      ).customProfile!.payload,
      payload,
    );
    expect(parser.exportShareLink(record), wire);
  });

  test('mixed subscription preserves ordinary entries and custom engines', () {
    final xray = codec.fromJsonPayload(payload, id: 'x', name: 'Xray');
    final sing = codec.fromJsonPayload(
      '{"endpoints":[{"type":"wireguard"}]}',
      id: 's',
      name: 'Sing',
    );
    final result = parser.parseDetailed(
      'vless://id@example.com:443#Ordinary\n${codec.encode(xray)}\n${codec.encode(sing)}',
    );
    expect(result.records, hasLength(3));
    expect(result.failedEntries, 0);
    expect(result.records.last.customProfile!.engine, 'sing-box');
  });

  test('raw multiline JSON retains original DNS/routing', () {
    const raw =
        '{\n "outbounds":[{"type":"direct"}],\n "route":{"auto_detect_interface":true}\n}';
    final record = parser.parse(raw).single;
    expect(record.customProfile!.payload, raw);
    expect(record.customProfile!.engine, 'sing-box');
  });

  test('ambiguous engines, duplicate keys and invalid types fail closed', () {
    for (final raw in [
      '{"outbounds":[{"type":"direct","protocol":"freedom"}]}',
      '{"outbounds":[{"type":"direct"},{"protocol":"freedom"}]}',
      '{"outbounds":[{"type":"direct"}],"inbounds":{}}',
      '{"outbounds":[{"type":"direct"}],"outbounds":[]}',
      '{"outbounds":[{"type":"direct"}],"outbo\\u0075nds":[]}',
      '{"outbounds":[]}',
      '{"outbounds":[{"type":"direct"}],"name":"\\ud800"}',
    ]) {
      expect(
        () => codec.fromJsonPayload(raw, name: 'Bad'),
        throwsFormatException,
        reason: raw,
      );
    }
    final valid = codec.fromJsonPayload(payload, name: 'Valid').toPrivateJson();
    expect(
      () => codec.fromPrivateJson({...valid, 'version': 1.0}),
      throwsFormatException,
    );
    expect(
      () => codec.fromPrivateJson({...valid, 'payload': {}}),
      throwsFormatException,
    );
    expect(
      () => codec.fromPrivateJson({...valid, 'privateKey': 'secret'}),
      throwsFormatException,
    );
    expect(
      () => codec.fromJsonPayload(
        '{"outbounds":[{"type":"direct"}],"data":"${'a' * (256 * 1024)}"}',
        name: 'Large',
      ),
      throwsFormatException,
    );
  });

  test(
    'malformed custom or conflicting id cannot silently replace servers',
    () {
      final a = codec.fromJsonPayload(payload, id: 'same', name: 'A');
      final b = codec.fromJsonPayload(payload, id: 'same', name: 'B');
      final result = parser.parseDetailed(
        '${codec.encode(a)}\n${codec.encode(b)}\nnira-profile://v1/broken',
      );
      expect(result.customFailures, 2);
      expect(result.requireCompleteCustomProfiles, throwsFormatException);
      expect(result.records, hasLength(1));
    },
  );

  test('canonical URL base64 and declared engine must match', () {
    final profile = codec.fromJsonPayload(payload, name: 'Test');
    final wire = codec.encode(profile);
    expect(() => codec.decode('$wire='), throwsFormatException);
    expect(
      () => codec.fromPrivateJson({
        ...profile.toPrivateJson(),
        'engine': 'sing-box',
      }),
      throwsFormatException,
    );
  });
}
