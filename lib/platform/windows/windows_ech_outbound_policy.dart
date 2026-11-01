import 'dart:convert';

import 'windows_server_record.dart';

/// A profile-owned ECH helper. Its JSON can contain credentials: never log it.
final class WindowsEchOutboundPolicy {
  static Map<String, dynamic>? validate(WindowsServerRecord server) {
    final raw = server.parameters['echOutbound'] ?? '';
    if (raw.length > 32768) {
      throw const FormatException('ECH outbound is too long');
    }
    final canonical = server.parameters['echConfigList'] ?? '';
    final ech =
        (canonical.trim().isNotEmpty
                ? canonical
                : server.parameters['ech'] ?? '')
            .trim();
    if (raw.trim().isEmpty) {
      if (ech.toLowerCase().contains('h2c://')) {
        throw const FormatException('h2c ECH requires an ECH outbound');
      }
      return null;
    }
    if (server.security.toLowerCase() != 'tls') {
      throw const FormatException('ECH outbound requires TLS');
    }
    if (ech.isEmpty) {
      throw const FormatException('ECH outbound requires echConfigList');
    }
    dynamic value;
    try {
      value = jsonDecode(raw);
    } on FormatException {
      // Do not retain jsonDecode's source: it may contain helper credentials.
      throw const FormatException('ECH outbound must be one JSON object');
    }
    if (value is! Map<String, dynamic>) {
      throw const FormatException('ECH outbound must be one JSON object');
    }
    final tag = value['tag'];
    const reserved = {
      'proxy',
      'direct',
      'blocked',
      'block',
      'dns-out',
      'fragment',
    };
    if (tag is! String ||
        tag.isEmpty ||
        tag != tag.trim() ||
        tag.length > 128 ||
        reserved.contains(tag.toLowerCase()) ||
        tag.toLowerCase().startsWith('proxy')) {
      throw const FormatException(
        'ECH outbound needs a unique non-reserved tag',
      );
    }
    final protocol = value['protocol'];
    if (protocol is! String || protocol.trim().isEmpty) {
      throw const FormatException('ECH outbound needs a protocol');
    }
    _checkReferences(value, 0);
    return value;
  }

  static void _checkReferences(Object? node, int depth) {
    if (depth > 24) {
      throw const FormatException('ECH outbound is nested too deeply');
    }
    if (node is Map) {
      for (final entry in node.entries) {
        if (entry.key == 'echOutbound') {
          throw const FormatException('Nested ECH outbound is not supported');
        }
        if (entry.key == 'dialerProxy') _checkReference(entry.value);
        if (entry.key == 'proxySettings') {
          final proxy = entry.value;
          if (proxy is! Map) {
            throw const FormatException(
              'ECH outbound proxy settings are invalid',
            );
          }
          if (proxy.containsKey('tag')) _checkReference(proxy['tag']);
        }
        _checkReferences(entry.value, depth + 1);
      }
    } else if (node is List) {
      for (final child in node) {
        _checkReferences(child, depth + 1);
      }
    }
  }

  static void _checkReference(Object? value) {
    if (value is! String || (value.isNotEmpty && value != 'direct')) {
      throw const FormatException(
        'ECH outbound has a recursive or undefined dialer',
      );
    }
  }

  static void attach(
    List<Map<String, Object?>> outbounds,
    WindowsServerRecord server, {
    String proxyTag = 'proxy',
  }) {
    final helper = validate(server);
    if (helper == null) return;
    final tag = proxyTag == 'proxy' ? helper['tag'] as String : '$proxyTag-ech';
    if (outbounds.any((outbound) => outbound['tag'] == tag)) {
      throw const FormatException(
        'ECH outbound tag conflicts with another outbound',
      );
    }
    final proxy = outbounds
        .where((outbound) => outbound['tag'] == proxyTag)
        .singleOrNull;
    final stream = proxy?['streamSettings'];
    final tls = stream is Map ? stream['tlsSettings'] : null;
    if (tls is! Map) {
      throw const FormatException('ECH outbound requires a matching TLS proxy');
    }
    tls['echSockopt'] = <String, Object?>{'dialerProxy': tag};
    helper['tag'] = tag;
    outbounds.add(helper);
  }
}
