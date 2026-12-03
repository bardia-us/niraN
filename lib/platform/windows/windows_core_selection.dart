import 'dart:convert';

import 'windows_server_record.dart';
import 'windows_tls_certificate_policy.dart';

enum WindowsProxyCore { xray, singBox }

abstract final class WindowsCoreSelection {
  static const protocols = [
    'vless',
    'vmess',
    'trojan',
    'shadowsocks',
    'socks',
    'http',
    'hysteria2',
  ];
  static WindowsProxyCore forProtocol(
    Map<String, Object?> settings,
    String protocol,
  ) {
    final mapping = settings['coreByProtocol'];
    return mapping is Map && mapping[protocol.toLowerCase()] == 'sing-box'
        ? WindowsProxyCore.singBox
        : WindowsProxyCore.xray;
  }

  static Map<String, String> validateMapping(Object? value) {
    if (value is! Map) throw const FormatException('Invalid core selection');
    final result = <String, String>{};
    for (final entry in value.entries) {
      if (!protocols.contains(entry.key) ||
          !const ['xray', 'sing-box'].contains(entry.value)) {
        throw const FormatException('Invalid core selection');
      }
      result['${entry.key}'] = '${entry.value}';
    }
    return Map.unmodifiable(result);
  }

  /// Fail explicitly instead of silently discarding Xray-only profile features.
  static String? singBoxUnsupportedReason(
    WindowsServerRecord server,
    Map<String, Object?> settings,
  ) {
    final p = server.parameters;
    // Bundled sing-box 1.14 supports SPKI pins, not Xray's whole-certificate
    // pins or a verification name independent of the ClientHello SNI.
    for (final key in WindowsTlsCertificatePolicy.pinKeys) {
      if (p.containsKey(key)) return 'TLS certificate pin ($key)';
    }
    if (p.containsKey('vcn')) {
      return 'TLS certificate verification name (vcn)';
    }
    if (!protocols.contains(server.protocol.toLowerCase())) return 'protocol';
    final protocol = server.protocol.toLowerCase();
    final transport = server.transport.toLowerCase();
    if (!const ['vless', 'vmess', 'trojan'].contains(protocol) &&
        transport != 'tcp' &&
        !(protocol == 'hysteria2' && transport == 'hysteria')) {
      return 'protocol transport';
    }
    if ((p['flow'] ?? '').isNotEmpty && protocol != 'vless') {
      return 'flow';
    }
    if (transport == 'ws' &&
        ((p['ed'] ?? '').isNotEmpty ||
            (p['eh'] ?? '').isNotEmpty ||
            RegExp(r'[?&]ed=').hasMatch(p['path'] ?? ''))) {
      return 'WebSocket early data';
    }
    if (!const [
      'tcp',
      'ws',
      'grpc',
      'httpupgrade',
      'http',
      'h2',
      'hysteria',
    ].contains(server.transport.toLowerCase())) {
      return 'transport';
    }
    if (!const [
      '',
      'none',
      'tls',
      'reality',
    ].contains(server.security.toLowerCase())) {
      return 'security';
    }
    if ((p['fm'] ?? '').trim().isNotEmpty) {
      if (protocol != 'hysteria2') return 'fm';
      try {
        hysteria2SalamanderPassword(p);
      } on FormatException {
        return 'fm';
      }
    }
    for (final key in [
      'extra',
      'pqv',
      'mldsa65Verify',
      'plugin',
      'ech',
      'echConfigList',
      'echOutbound',
    ]) {
      if ((p[key] ?? '').trim().isNotEmpty) return key;
    }
    if (settings['fragmentEnabled'] == true) return 'fragmentation';
    if (settings['muxEnabled'] == true &&
        const ['vless', 'vmess'].contains(server.protocol)) {
      return 'Xray Mux/XUDP';
    }
    if (transport == 'tcp' &&
        (p['headerType'] ?? 'none') != 'none' &&
        (p['headerType'] ?? '').isNotEmpty) {
      return 'TCP header';
    }
    if (p['mode'] == 'multi' && server.transport == 'grpc') {
      return 'gRPC multiMode';
    }
    if (!const ['', 'xtls-rprx-vision'].contains(p['flow'] ?? '')) {
      return 'flow';
    }
    if (!const ['', 'none'].contains(p['encryption'] ?? '') &&
        protocol == 'vless') {
      return 'VLESS encryption';
    }
    final fingerprint = p['fp']?.isNotEmpty == true
        ? p['fp']!
        : '${settings['defaultFingerprint'] ?? 'chrome'}';
    if (const ['tls', 'reality'].contains(server.security) &&
        !const [
          'chrome',
          'firefox',
          'safari',
          'ios',
          'android',
          'edge',
          '360',
          'qq',
          'random',
          'randomized',
        ].contains(fingerprint)) {
      return 'TLS fingerprint';
    }
    return null;
  }

  /// Maps the one FinalMask we can represent without dropping options.
  static String? hysteria2SalamanderPassword(Map<String, String> parameters) {
    final mode = (parameters['obfs'] ?? '').trim().toLowerCase();
    final password = parameters['obfs-password'] ?? parameters['obfsPassword'];
    if (mode.isNotEmpty &&
        (mode != 'salamander' || password?.isNotEmpty != true)) {
      throw const FormatException('Unsupported Hysteria2 obfuscation');
    }
    final mask = (parameters['fm'] ?? '').trim();
    if (mask.isEmpty) return mode.isEmpty ? null : password;

    final decoded = jsonDecode(mask);
    final udp = decoded is Map && decoded.length == 1 ? decoded['udp'] : null;
    final entry = udp is List && udp.length == 1 ? udp.single : null;
    final settings =
        entry is Map && entry.length == 2 && entry['type'] == 'salamander'
        ? entry['settings']
        : null;
    final maskPassword = settings is Map && settings.length == 1
        ? settings['password']
        : null;
    if (maskPassword is! String ||
        maskPassword.isEmpty ||
        (mode.isNotEmpty && maskPassword != password)) {
      throw const FormatException('Unsupported Hysteria2 FinalMask');
    }
    return maskPassword;
  }
}
