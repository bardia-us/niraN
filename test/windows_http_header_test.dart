import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_subscription_parser.dart';
import 'package:niran/platform/windows/windows_xray_config_builder.dart';

void main() {
  Map stream(String query) {
    final server = const WindowsSubscriptionParser()
        .parse(
          'vless://00000000-0000-4000-8000-000000000001@example.com:80?encryption=none&security=none&type=tcp&$query#Synthetic',
        )
        .single;
    return jsonDecode(
          const WindowsXrayConfigBuilder().build(server: server, settings: {}),
        )['outbounds'][0]['streamSettings']
        as Map;
  }

  test('TCP HTTP forwards Host and Path arrays with request defaults', () {
    final header = stream(
      'headerType=http&host=cdn.example.com,%20other.example.com&path=%2Fone,%20%2Ftwo',
    )['tcpSettings']['header'];
    expect(header['type'], 'http');
    expect(header['request'], isA<Map>());
    expect(header['request']['method'], 'GET');
    expect(header['request']['version'], '1.1');
    expect(header['request']['path'], ['/one', '/two']);
    expect(header['request']['headers']['Host'], [
      'cdn.example.com',
      'other.example.com',
    ]);
    expect(header['request']['headers']['Connection'], ['keep-alive']);
  });
  test('missing HTTP host is not invented and path defaults to slash', () {
    final request = stream(
      'headerType=http',
    )['tcpSettings']['header']['request'];
    expect(request, isA<Map>());
    expect(request['path'], ['/']);
    expect(request['headers'].containsKey('Host'), isFalse);
  });
  test('non-HTTP TCP headers retain their previous structure', () {
    expect(stream('headerType=srtp')['tcpSettings'], {
      'header': {'type': 'srtp'},
    });
    expect(stream('headerType=none').containsKey('tcpSettings'), isFalse);
  });
}
