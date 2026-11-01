import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_custom_profile.dart';
import 'package:niran/platform/windows/windows_custom_runtime_config.dart';

void main() {
  const codec = WindowsCustomProfileCodec();
  const builder = WindowsCustomRuntimeConfig();

  Map<String, dynamic> build(String raw, {String? cache}) => jsonDecode(
    builder.build(
      profile: codec.fromJsonPayload(raw, name: 'Test'),
      socksPort: 19080,
      httpPort: 19081,
      metricsPort: 19082,
      cacheDirectory: cache,
    ),
  );

  test(
    'Xray ingress preserves TUN tag, sniffing and routing semantics for both ports',
    () {
      const raw =
          '{"inbounds":[{"protocol":"tun","tag":"owner-tun","settings":{"mtu":1400},"sniffing":{"enabled":true,"destOverride":["http","tls"]}}],"outbounds":[{"protocol":"freedom","tag":"direct"}],"dns":{"servers":["9.9.9.9"]},"routing":{"rules":[{"type":"field","inboundTag":["owner-tun"],"outboundTag":"direct"}]}}';
      final result = build(raw);
      final inputs = result['inbounds'] as List;
      expect(inputs[0]['protocol'], 'socks');
      expect(inputs[0]['tag'], 'owner-tun');
      expect(inputs[0]['sniffing']['destOverride'], ['http', 'tls']);
      expect(inputs[1]['protocol'], 'http');
      expect(
        result['routing']['rules'][0]['inboundTag'],
        containsAll(inputs.map((v) => v['tag'])),
      );
      expect(result['dns'], jsonDecode(raw)['dns']);
      expect(result['outbounds'], jsonDecode(raw)['outbounds']);
      expect(result['metrics']['listen'], '127.0.0.1:19082');
      expect(result['policy']['system']['statsInboundUplink'], true);
      expect(
        builder.trafficInboundTags(jsonEncode(result)),
        inputs.map((v) => v['tag']).toList(),
      );
    },
  );

  test(
    'sing-box uses mixed entrance with independent cache and preserves route/DNS',
    () {
      const raw =
          '{"inbounds":[{"type":"tun","tag":"input","sniff":true}],"outbounds":[{"type":"direct"}],"dns":{"servers":[]},"route":{"rules":[{"inbound":"input","outbound":"direct"}]}}';
      final result = build(raw, cache: r'C:\private\probe');
      final inputs = result['inbounds'] as List;
      expect(inputs.map((v) => v['type']), ['mixed', 'mixed']);
      expect(inputs[0]['tag'], 'input');
      expect(
        result['route']['rules'][0]['inbound'],
        containsAll(inputs.map((v) => v['tag'])),
      );
      expect(result['experimental']['cache_file']['path'], contains('probe'));
      expect(result['dns'], jsonDecode(raw)['dns']);
      expect(result['outbounds'], jsonDecode(raw)['outbounds']);
    },
  );

  test('unsafe listeners, ambiguous inputs, APIs and file access fail explicitly', () {
    for (final raw in [
      '{"inbounds":[{"protocol":"tun"},{"protocol":"tun"}],"outbounds":[{"protocol":"freedom"}]}',
      '{"inbounds":[{"protocol":"tun"},{"protocol":"socks","listen":"0.0.0.0","port":28080}],"outbounds":[{"protocol":"freedom"}]}',
      '{"api":{"tag":"api"},"outbounds":[{"protocol":"freedom"}]}',
      '{"log":{"error":"C:/private.log"},"outbounds":[{"protocol":"freedom"}]}',
      '{"outbounds":[{"protocol":"vless","streamSettings":{"tlsSettings":{"certificateFile":"C:/secret"}}}]}',
      '{"experimental":{"clash_api":{"external_controller":"0.0.0.0:9090"}},"outbounds":[{"type":"direct"}]}',
      '{"inbounds":[{"type":"socks","listen":"127.0.0.1","listen_port":10080},{"type":"socks","listen":"127.0.0.1","listen_port":10081}],"outbounds":[{"type":"direct"}]}',
    ]) {
      expect(
        () => build(raw, cache: r'C:\private\probe'),
        throwsFormatException,
        reason: raw,
      );
    }
  });

  test(
    'explicit loopback helper inlet is retained; conflicts and loops rejected',
    () {
      const raw =
          '{"inbounds":[{"protocol":"tun","tag":"tun"},{"protocol":"dokodemo-door","tag":"helper","listen":"127.0.0.1","port":20000,"settings":{"address":"1.1.1.1","port":53}}],"outbounds":[{"protocol":"freedom"}]}';
      final result = build(raw);
      expect((result['inbounds'] as List).last['tag'], 'helper');
      expect(
        () => build(raw.replaceAll('20000', '19080')),
        throwsFormatException,
      );
      expect(
        () => build(
          '{"outbounds":[{"protocol":"socks","settings":{"servers":[{"address":"127.0.0.1","port":19080}]}}]}',
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'source remains unchanged and profiles without inbounds get local entrances',
    () {
      const raw =
          '{"outbounds":[{"protocol":"freedom"}],"routing":{"rules":[]}}';
      final profile = codec.fromJsonPayload(raw, name: 'Test');
      builder.build(profile: profile, socksPort: 19080, httpPort: 19081);
      expect(profile.payload, raw);
      expect(build(raw)['inbounds'], hasLength(2));
    },
  );
  test(
    'sing-box app-owned cache object is preserved while path stays private',
    () {
      final result = build(
        '{"outbounds":[{"type":"direct"}],"experimental":{"cache_file":{"enabled":true,"store_fakeip":true}}}',
        cache: r'C:\private\isolated',
      );
      expect(result['experimental']['cache_file']['enabled'], true);
      expect(result['experimental']['cache_file']['store_fakeip'], true);
      expect(
        result['experimental']['cache_file']['path'],
        contains('isolated'),
      );
    },
  );
  test(
    'pinned native cores accept prepared custom JSON without connecting',
    () async {
      if (!Platform.isWindows) return;
      final directory = await Directory.systemTemp.createTemp(
        'niran-custom-validation-',
      );
      try {
        final sources = {
          'xray':
              '{"inbounds":[{"protocol":"tun","tag":"owner"}],"outbounds":[{"protocol":"freedom","tag":"direct"}],"routing":{"rules":[{"type":"field","inboundTag":["owner"],"outboundTag":"direct"}]},"dns":{"servers":["9.9.9.9"]}}',
          'sing-box':
              '{"inbounds":[{"type":"tun","tag":"owner"}],"outbounds":[{"type":"direct","tag":"direct"}],"route":{"rules":[{"inbound":"owner","outbound":"direct"}]},"experimental":{"cache_file":{"enabled":true}}}',
        };
        for (final entry in sources.entries) {
          final executable = File(
            entry.key == 'xray'
                ? 'windows/xray/bin/xray-v26.7.28.exe'
                : 'windows/sing-box/bin/sing-box-v1.14.0.exe',
          );
          expect(
            await executable.exists(),
            isTrue,
            reason: 'Pinned validation core must be present',
          );
          final config = File('${directory.path}/${entry.key}.json');
          await config.writeAsString(
            builder.build(
              profile: codec.fromJsonPayload(entry.value, name: 'Validation'),
              socksPort: 19080,
              httpPort: 19081,
              metricsPort: entry.key == 'xray' ? 19082 : null,
              cacheDirectory: directory.path,
            ),
          );
          final result = await Process.run(
            executable.absolute.path,
            entry.key == 'xray'
                ? ['run', '-test', '-c', config.path]
                : ['check', '-c', config.path],
          );
          expect(
            result.exitCode,
            0,
            reason: '${entry.key}: ${result.stdout}\n${result.stderr}',
          );
        }
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}
