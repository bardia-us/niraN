import 'dart:convert';
import 'dart:io';

/// A packet entrance for full JSON cores, not a second DNS/routing policy.
///
/// DNS packets retain their destination and use the same SOCKS5 UDP path as
/// other UDP traffic. The custom core alone decides whether to intercept DNS,
/// resolve names, or route packets directly. No ordinary app bypass, sniffing,
/// DNS, QUIC, or domain strategy enters this config.
final class WindowsCustomTunConfigBuilder {
  const WindowsCustomTunConfigBuilder();

  String build({
    required Map<String, Object?> settings,
    required int socksPort,
    required List<String> protectedProcessPaths,
    required bool socksUdpSupported,
  }) {
    if (socksPort < 1024 || socksPort > 65535) {
      throw const FormatException('Custom TUN SOCKS port is invalid');
    }
    if (!socksUdpSupported) {
      throw const FormatException(
        'Custom TUN requires a SOCKS5 UDP-capable entrance',
      );
    }
    final mtu = settings['vpnMtu'] ?? 1500;
    if (mtu is! int || mtu < 1280 || mtu > 9000) {
      throw const FormatException('Custom TUN MTU is invalid');
    }
    final ipv6 = settings['enableIpv6'] ?? true;
    if (ipv6 is! bool) {
      throw const FormatException('Custom TUN IP family is invalid');
    }
    final addresses = [
      _address(settings['vpnInterfaceAddress'] ?? '10.10.14.1/30', ipv6: false),
      if (ipv6)
        _address(
          settings['vpnInterfaceIpv6Address'] ?? 'fdfe:dcba:9876::1/126',
          ipv6: true,
        ),
    ];
    final protected = <String>[];
    final seen = <String>{};
    for (final raw in protectedProcessPaths) {
      final path = raw.replaceAll('/', r'\');
      if (!_corePath(path)) {
        throw const FormatException(
          'Custom TUN requires exact absolute core executable paths',
        );
      }
      if (seen.add(path.toLowerCase())) protected.add(path);
    }
    if (protected.isEmpty) {
      throw const FormatException(
        'Custom TUN core process protection is required',
      );
    }
    return const JsonEncoder.withIndent('  ').convert({
      'log': {'level': 'warn', 'timestamp': false},
      'inbounds': [
        {
          'type': 'tun', 'tag': 'custom-tun-in', 'interface_name': 'niraN',
          'address': addresses, 'mtu': mtu, 'auto_route': true,
          'strict_route': true, 'stack': 'system',
          // Since sing-box 1.14. Without this, auto_route defaults to hijack
          // and silently installs the frontend's own DNS handling.
          'dns_mode': 'disabled',
        },
      ],
      'outbounds': [
        {
          'type': 'socks', 'tag': 'custom-core', 'server': '127.0.0.1',
          'server_port': socksPort, 'version': '5',
          // Omitted network enables TCP and native SOCKS5 UDP ASSOCIATE.
          // udp_over_tcp is intentionally absent: custom cores do not promise
          // sing-box's private UDP-over-TCP protocol.
        },
        {'type': 'direct', 'tag': 'core-egress'},
      ],
      'route': {
        'auto_detect_interface': true,
        'find_process': true,
        'rules': [
          {
            'process_path': protected,
            'action': 'route',
            'outbound': 'core-egress',
          },
        ],
        'final': 'custom-core',
      },
    });
  }

  String _address(Object value, {required bool ipv6}) {
    if (value is! String || value.trim() != value) {
      throw const FormatException('Custom TUN interface address is invalid');
    }
    final parts = value.split('/');
    final ip = InternetAddress.tryParse(parts.first);
    final prefix = parts.length == 2 ? int.tryParse(parts.last) : null;
    if (ip == null ||
        ip.isLoopback ||
        ip.isMulticast ||
        ip.isLinkLocal ||
        ip.rawAddress.every((byte) => byte == 0) ||
        prefix == null ||
        (ipv6
            ? ip.type != InternetAddressType.IPv6 || prefix < 1 || prefix > 128
            : ip.type != InternetAddressType.IPv4 ||
                  prefix < 1 ||
                  prefix > 32)) {
      throw const FormatException('Custom TUN interface address is invalid');
    }
    return value;
  }

  bool _corePath(String value) {
    if (!RegExp(r'^[A-Za-z]:\\').hasMatch(value) ||
        value.runes.any((c) => c < 32 || c == 127) ||
        RegExp(r'[<>:"|?*]').hasMatch(value.substring(2)) ||
        value
            .split(r'\')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      return false;
    }
    return const {
      'xray.exe',
      'sing-box.exe',
      'aether.exe',
      'psiphon-tunnel-core.exe',
    }.contains(value.split(r'\').last.toLowerCase());
  }
}
