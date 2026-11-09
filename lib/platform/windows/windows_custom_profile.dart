import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'aether/windows_aether_options.dart';
import 'windows_custom_profile_json.dart';

/// The payload is private connection data. Only safe flags belong in UI metadata.
final class WindowsCustomProfile {
  const WindowsCustomProfile._({
    required this.id,
    required this.name,
    required this.engine,
    required this.payload,
    required this.kind,
  });
  final String id;
  final String name;
  final String kind;
  final String engine;
  final String payload;

  Map<String, dynamic> toPrivateJson() => {
    'version': 1,
    'id': id,
    'name': name,
    'kind': kind,
    'engine': engine,
    'payload': payload,
  };

  bool sameContent(WindowsCustomProfile other) =>
      id == other.id &&
      name == other.name &&
      kind == other.kind &&
      engine == other.engine &&
      payload == other.payload;
}

final class WindowsCustomProfileCodec {
  const WindowsCustomProfileCodec();
  static const prefix = 'nira-profile://v1/';
  static const maxPayloadBytes = 256 * 1024;
  static const maxEnvelopeBytes = 512 * 1024;
  static const _keys = {'version', 'id', 'name', 'kind', 'engine', 'payload'};

  WindowsCustomProfile decode(String wire) {
    if (!wire.startsWith(prefix) ||
        wire.length > prefix.length + (maxEnvelopeBytes * 4 ~/ 3 + 4)) {
      throw const FormatException('Invalid custom profile envelope');
    }
    final encoded = wire.substring(prefix.length);
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(encoded)) {
      throw const FormatException('Invalid custom profile encoding');
    }
    late String text;
    try {
      final bytes = base64Url.decode(base64Url.normalize(encoded));
      if (base64Url.encode(bytes).replaceAll('=', '') != encoded) {
        throw const FormatException('Invalid custom profile encoding');
      }
      text = utf8.decode(bytes, allowMalformed: false);
    } on Object {
      throw const FormatException('Invalid custom profile encoding');
    }
    return fromPrivateJson(
      WindowsProfileJson.object(text, maxBytes: maxEnvelopeBytes),
    );
  }

  String encode(WindowsCustomProfile profile) {
    // Revalidate at the export boundary; the payload is never reconstructed.
    final json = fromPrivateJson(profile.toPrivateJson()).toPrivateJson();
    if (profile.kind == 'aether') {
      final values = WindowsAetherOptions.parse(profile.payload).toJson();
      if (values.containsKey('endpointHistory')) {
        // Local editor memory is not a connection setting for older clients.
        values.remove('endpointHistory');
        json['payload'] = jsonEncode(values);
      }
    }
    final bytes = utf8.encode(jsonEncode(json));
    if (bytes.length > maxEnvelopeBytes) {
      throw const FormatException('Custom profile envelope is too large');
    }
    return '$prefix${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  WindowsCustomProfile fromPrivateJson(Map<String, dynamic> json) {
    if (json['version'] is! int ||
        json['version'] != 1 ||
        json.keys.any((key) => !_keys.contains(key))) {
      throw const FormatException('Unsupported custom profile envelope');
    }
    String field(String key) {
      final value = json[key];
      if (value is! String) {
        throw const FormatException('Missing custom profile field');
      }
      return value;
    }

    final id = field('id'), name = field('name'), kind = field('kind');
    final engine = field('engine'), payload = field('payload');
    if (!RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(id) ||
        name.trim().isEmpty ||
        utf8.encode(name).length > 300 ||
        name.runes.any((c) => c < 32 || c == 127)) {
      throw const FormatException('Invalid custom profile identity');
    }
    final config = WindowsProfileJson.object(
      payload,
      maxBytes: maxPayloadBytes,
    );
    if (kind == 'aether') {
      if (engine != 'aether') {
        throw const FormatException(
          'Custom profile engine does not match its configuration',
        );
      }
      try {
        WindowsAetherOptions.parse(payload);
      } on Object {
        throw const FormatException('Invalid Aether settings');
      }
    } else if (kind != 'json' || engine != detectEngine(config)) {
      throw const FormatException(
        'Custom profile engine does not match its configuration',
      );
    }
    return WindowsCustomProfile._(
      id: id,
      name: name,
      kind: kind,
      engine: engine,
      payload: payload,
    );
  }

  WindowsCustomProfile fromJsonPayload(
    String payload, {
    String? id,
    required String name,
  }) {
    final engine = detectEngine(
      WindowsProfileJson.object(payload, maxBytes: maxPayloadBytes),
    );
    return fromPrivateJson({
      'version': 1,
      'id': id ?? _id(name, payload),
      'name': name,
      'kind': 'json',
      'engine': engine,
      'payload': payload,
    });
  }

  WindowsCustomProfile fromAetherPayload(
    String payload, {
    String? id,
    required String name,
  }) => fromPrivateJson({
    'version': 1,
    'id': id ?? _id(name, payload),
    'name': name,
    'kind': 'aether',
    'engine': 'aether',
    'payload': payload,
  });

  WindowsCustomProfile fromAetherUri(String raw, {String? id, String? name}) {
    if (raw.length > 16384) {
      throw const FormatException('Aether link is too large');
    }
    final uri = Uri.parse(raw);
    if (uri.scheme != 'aether' ||
        uri.hasAuthority && uri.authority.isNotEmpty ||
        uri.path.isNotEmpty) {
      throw const FormatException('Invalid Aether link');
    }
    const allowed = {
      'protocol',
      'scan',
      'ip',
      'transport',
      'outer',
      'psiphon',
      'psiphon_mode',
    };
    final params = <String, String>{};
    for (final entry
        in uri.query.split('&').where((entry) => entry.isNotEmpty)) {
      final index = entry.indexOf('=');
      if (index < 0) throw const FormatException('Invalid Aether option');
      final key = Uri.decodeComponent(entry.substring(0, index));
      if (!allowed.contains(key) || params.containsKey(key)) {
        throw const FormatException('Unknown or repeated Aether option');
      }
      params[key] = Uri.decodeComponent(entry.substring(index + 1));
    }
    final mode = switch (params['protocol'] ?? 'masque') {
      'masque' => 'masque',
      'wg' || 'wireguard' => 'wg',
      'wg-over-masque' || 'wireguard-over-masque' => 'wg-over-masque',
      'gool' || 'wiw' || 'warp-in-warp' => 'gool',
      'mim' => 'mim',
      _ => throw const FormatException('Unsupported Aether protocol'),
    };
    final config = {
      'protocol': mode,
      'scan': params['scan'] ?? 'balanced',
      'ipFamily': params['ip'] ?? 'v4',
      'carrier': params['transport'] ?? 'h3',
      'psiphon': params['psiphon'] ?? 'chain',
      'psiphonMode': params['psiphon_mode'] ?? 'auto',
      if (params.containsKey('outer'))
        (const {'gool', 'mim', 'wg-over-masque'}.contains(mode)
                ? 'outerEndpoint'
                : 'endpoint'):
            params['outer']!,
    };
    final label =
        name ??
        (uri.fragment.trim().isEmpty
            ? 'Aether · Psiphon'
            : Uri.decodeComponent(uri.fragment));
    return fromAetherPayload(jsonEncode(config), id: id, name: label);
  }

  String detectEngine(Map<String, dynamic> config) {
    var xray = false, sing = false, count = 0;
    for (final key in ['outbounds', 'endpoints']) {
      if (!config.containsKey(key)) continue;
      final nodes = config[key];
      if (nodes is! List) {
        throw const FormatException('Invalid custom profile connections');
      }
      for (final node in nodes) {
        if (node is! Map) {
          throw const FormatException('Invalid custom profile connection');
        }
        final protocol = node['protocol'], type = node['type'];
        if (key == 'outbounds' &&
            protocol is String &&
            protocol.trim().isNotEmpty &&
            !node.containsKey('type')) {
          xray = true;
        } else if (type is String &&
            type.trim().isNotEmpty &&
            !node.containsKey('protocol')) {
          sing = true;
        } else {
          throw const FormatException('Unknown custom profile engine');
        }
        count++;
      }
    }
    if (count == 0 || xray == sing) {
      throw const FormatException('Ambiguous or empty custom profile engine');
    }
    if (config.containsKey('inbounds')) {
      final nodes = config['inbounds'];
      if (nodes is! List) {
        throw const FormatException('Invalid custom profile inbounds');
      }
      for (final node in nodes) {
        if (node is! Map ||
            (xray
                ? node['protocol'] is! String || node.containsKey('type')
                : node['type'] is! String || node.containsKey('protocol'))) {
          throw const FormatException('Mixed custom profile engines');
        }
      }
    }
    return xray ? 'xray' : 'sing-box';
  }

  String _id(String name, String payload) => sha256
      .convert(utf8.encode('$name\n$payload'))
      .toString()
      .substring(0, 24);
}
