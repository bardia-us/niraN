import 'dart:convert';
import 'dart:io';

import 'windows_custom_profile.dart';
import 'windows_custom_profile_json.dart';

/// Changes only app-owned ingress, telemetry and cache plumbing in a private
/// runtime copy. DNS, outbound graphs and route decisions remain profile-owned.
final class WindowsCustomRuntimeConfig {
  const WindowsCustomRuntimeConfig();

  String build({
    required WindowsCustomProfile profile,
    required int socksPort,
    required int httpPort,
    int? metricsPort,
    String? cacheDirectory,
  }) {
    const WindowsCustomProfileCodec().fromPrivateJson(profile.toPrivateJson());
    if (profile.kind != 'json') {
      throw const FormatException('Custom JSON profile is required');
    }
    final ports = [socksPort, httpPort, ?metricsPort];
    if (ports.any((port) => port < 1024 || port > 65535) ||
        ports.toSet().length != ports.length) {
      throw const FormatException('Custom runtime ports are invalid');
    }
    final root = WindowsProfileJson.object(
      profile.payload,
      maxBytes: WindowsCustomProfileCodec.maxPayloadBytes,
    );
    final xray = profile.engine == 'xray';
    _checkPolicy(root, xray: xray);
    final rawInputs = root['inbounds'] as List? ?? [];
    final inputs = rawInputs
        .map((v) => Map<String, dynamic>.from(v as Map))
        .toList();
    final typeKey = xray ? 'protocol' : 'type';
    final tun = inputs.where((v) => v[typeKey] == 'tun').toList();
    if (tun.length > 1) {
      throw const FormatException(
        'Multiple custom TUN entrances are ambiguous',
      );
    }
    final proxies = inputs
        .where((v) => const {'socks', 'mixed'}.contains(v[typeKey]))
        .toList();
    final http = inputs.where((v) => v[typeKey] == 'http').toList();
    final candidates = tun.isNotEmpty
        ? tun
        : proxies.isNotEmpty
        ? proxies
        : http;
    if (candidates.length > 1) {
      throw const FormatException('Custom proxy entrance is ambiguous');
    }
    if (inputs.isNotEmpty && candidates.isEmpty) {
      throw const FormatException('No supported custom entrance');
    }
    final selected = candidates.isEmpty
        ? <String, dynamic>{}
        : candidates.single;
    if (xray && selected['streamSettings'] != null) {
      throw const FormatException('Encrypted custom ingress is unsupported');
    }
    final usedTags = <String>{};
    for (final input in inputs) {
      final tag = input['tag'];
      if (tag != null &&
          (tag is! String || tag.isEmpty || !usedTags.add(tag))) {
        throw const FormatException('Invalid or duplicate custom inbound tag');
      }
    }
    // Reserve unresolved route references too, so assigning a new app tag
    // cannot accidentally activate a formerly unmatched user rule.
    final reserved = <String>{...usedTags};
    void reserve(Object? node) {
      if (node is String) reserved.add(node);
      if (node is Map) node.values.forEach(reserve);
      if (node is List) node.forEach(reserve);
    }

    reserve(root);
    String unique(String base) {
      var tag = base, suffix = 1;
      while (!reserved.add(tag)) {
        tag = '$base-${suffix++}';
      }
      return tag;
    }

    final oldTag = selected['tag'] as String?;
    final entranceTag = oldTag ?? unique('niran-custom-in');
    final httpTag = unique('niran-custom-http');
    Map<String, dynamic> entrance(int port, String tag) => xray
        ? {
            'protocol': port == socksPort ? 'socks' : 'http',
            'tag': tag,
            'listen': '127.0.0.1',
            'port': port,
            'settings': port == socksPort
                ? {'auth': 'noauth', 'udp': true}
                : <String, Object?>{},
            if (selected.containsKey('sniffing'))
              'sniffing': selected['sniffing'],
          }
        : {
            'type': 'mixed',
            'tag': tag,
            'listen': '127.0.0.1',
            'listen_port': port,
            for (final key in [
              'sniff',
              'sniff_override_destination',
              'domain_strategy',
              'udp_fragment',
              'detour',
              'sniff_timeout',
              'udp_timeout',
            ])
              if (selected.containsKey(key)) key: selected[key],
          };
    final helpers = inputs.where((v) => !identical(v, selected)).toList();
    final helperPorts = <int>{...ports};
    for (final input in helpers) {
      final listen = input['listen'],
          port = input[xray ? 'port' : 'listen_port'];
      if (!const {'127.0.0.1', '::1'}.contains(listen) ||
          port is! int ||
          port < 1 ||
          port > 65535 ||
          !helperPorts.add(port)) {
        throw const FormatException(
          'Custom helper listeners must use nonconflicting loopback ports',
        );
      }
      if (input[typeKey] == 'tun' || input['set_system_proxy'] == true) {
        throw const FormatException('Unsupported helper listener');
      }
    }
    root['inbounds'] = [
      entrance(socksPort, entranceTag),
      entrance(httpPort, httpTag),
      ...helpers,
    ];
    if (oldTag != null) {
      _expandIngressRules(
        root[xray ? 'routing' : 'route'],
        xray ? 'inboundTag' : 'inbound',
        oldTag,
        httpTag,
      );
    }
    _rejectReentry(root['outbounds'], ports.toSet(), root['dns']);
    _rejectReentry(root['endpoints'], ports.toSet(), root['dns']);
    if (xray) {
      _object(root, 'stats');
      final policy = _object(root, 'policy');
      _object(
        policy,
        'system',
      ).addAll({'statsInboundUplink': true, 'statsInboundDownlink': true});
      if (metricsPort != null) {
        root['metrics'] = {
          'tag': unique('niran-custom-metrics'),
          'listen': '127.0.0.1:$metricsPort',
        };
      }
    } else {
      if (cacheDirectory == null ||
          cacheDirectory.trim().isEmpty ||
          !_absolutePath(cacheDirectory)) {
        throw const FormatException(
          'Custom sing-box requires a private cache directory',
        );
      }
      final experimental = _object(root, 'experimental');
      _object(experimental, 'cache_file')['path'] =
          '$cacheDirectory${Platform.pathSeparator}cache.db';
    }
    return jsonEncode(root);
  }

  /// First app entrances only; helper/chained outbound counters are excluded.
  List<String> trafficInboundTags(String runtime) {
    final root = WindowsProfileJson.object(
      runtime,
      maxBytes: WindowsCustomProfileCodec.maxPayloadBytes * 2 + 4096,
    );
    return (root['inbounds'] as List)
        .take(2)
        .map((v) => (v as Map)['tag'] as String)
        .toList(growable: false);
  }

  Map<String, dynamic> _object(Map<String, dynamic> parent, String key) {
    if (!parent.containsKey(key)) return parent[key] = <String, dynamic>{};
    final child = parent[key];
    if (child is! Map<String, dynamic>) {
      throw const FormatException('Invalid custom runtime object');
    }
    return child;
  }

  bool _absolutePath(String value) =>
      value.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value);

  void _expandIngressRules(
    Object? node,
    String key,
    String oldTag,
    String newTag,
  ) {
    if (node is Map) {
      if (node.containsKey(key)) {
        final value = node[key];
        if (value is String) {
          final tags = key == 'inboundTag' ? value.split(',') : [value];
          if (tags.contains(oldTag)) node[key] = [...tags, newTag];
        } else if (value is List && value.contains(oldTag)) {
          node[key] = [...value, newTag];
        } else if (value is! List) {
          throw const FormatException(
            'Invalid custom inbound routing reference',
          );
        }
      }
      node.values.toList().forEach(
        (v) => _expandIngressRules(v, key, oldTag, newTag),
      );
    } else if (node is List) {
      for (var v in node) {
        _expandIngressRules(v, key, oldTag, newTag);
      }
    }
  }

  void _checkPolicy(Map<String, dynamic> root, {required bool xray}) {
    if (xray && (root.containsKey('api') || root.containsKey('metrics'))) {
      throw const FormatException(
        'Custom control and metrics listeners are app-owned',
      );
    }
    if (!xray) {
      for (final key in [
        'services',
        'certificate_providers',
        'network_namespaces',
      ]) {
        if (_active(root[key])) {
          throw const FormatException('Unsupported custom service');
        }
      }
      final experimental = root['experimental'];
      if (experimental != null && experimental is! Map) {
        throw const FormatException('Invalid custom experimental options');
      }
      if (experimental is Map &&
          const [
            'clash_api',
            'v2ray_api',
            'debug',
          ].any(experimental.containsKey)) {
        throw const FormatException('Custom control APIs are unsupported');
      }
      for (final endpoint in root['endpoints'] as List? ?? []) {
        if ((endpoint as Map)['type'] != 'wireguard' ||
            endpoint['system'] == true ||
            (endpoint['listen_port'] ?? 0) != 0) {
          throw const FormatException(
            'Only userspace client WireGuard endpoints are supported',
          );
        }
      }
    }
    final log = root['log'];
    if (log != null && log is! Map) {
      throw const FormatException('Invalid custom log settings');
    }
    if (log is Map) {
      for (final key in xray ? ['access', 'error'] : ['output']) {
        if (log[key] != null && !const {'', 'none'}.contains(log[key])) {
          throw const FormatException('Custom log files are unsupported');
        }
      }
    }
    void walk(Object? node, String parent) {
      if (node is Map) {
        if (node['type'] == 'tor') {
          throw const FormatException('Custom executables are unsupported');
        }
        for (final entry in node.entries) {
          final key = entry.key as String, child = entry.value;
          final normalized = key.toLowerCase().replaceAll('_', '');
          if (_active(child)) {
            final networkPath =
                key == 'path' &&
                (parent == 'transport' ||
                    const {
                      'http',
                      'https',
                      'h3',
                      'httpupgrade',
                      'ws',
                    }.contains(node['type']));
            final matchOnly = const {
              'process_path',
              'process_path_regex',
            }.contains(key);
            if (const {
                  'certificatefile',
                  'keyfile',
                  'secretfile',
                  'keylog',
                  'keylogfile',
                  'masterkeylog',
                  'configfile',
                  'assetdirectory',
                  'geodatadir',
                  'command',
                  'args',
                  'environ',
                  'environment',
                  'acme',
                  'externalui',
                  'externalcontroller',
                  'presharedkeyfile',
                  'sshhostkey',
                  'extraargs',
                  'torrc',
                }.contains(normalized) ||
                !xray &&
                    !networkPath &&
                    !matchOnly &&
                    !(parent == 'experimental' &&
                        key == 'cache_file' &&
                        child is Map) &&
                    (const {
                          'path',
                          'directory',
                          'file',
                          'dhcp_lease_files',
                        }.contains(key) ||
                        key.endsWith('_path') ||
                        key.endsWith('_file') ||
                        key.endsWith('_directory'))) {
              // The runtime owns the cache path, but no source file paths are accepted.
              throw const FormatException(
                'Custom local file or executable access is unsupported',
              );
            }
          }
          if (child is String &&
              (child.startsWith('file:') ||
                  child.startsWith('ext:') ||
                  child.startsWith('ext-ip:'))) {
            throw const FormatException(
              'Custom local file access is unsupported',
            );
          }
          walk(child, key);
        }
      } else if (node is List) {
        for (final child in node) {
          walk(child, parent);
        }
      }
    }

    walk(root, '');
  }

  bool _active(Object? value) =>
      value != null &&
      value != false &&
      value != '' &&
      !(value is List && value.isEmpty) &&
      !(value is Map && value.isEmpty);

  void _rejectReentry(Object? node, Set<int> ports, Object? dns) {
    bool loopback(String host, Set<String> seen) {
      final value = host
          .toLowerCase()
          .replaceAll(RegExp(r'\.$'), '')
          .replaceAll('[', '')
          .replaceAll(']', '');
      if (value == 'localhost' ||
          value == '::1' ||
          value == '::ffff:127.0.0.1' ||
          value.startsWith('127.')) {
        return true;
      }
      if (!seen.add(value)) return false;
      final hosts = dns is Map ? dns['hosts'] : null;
      if (hosts is! Map) return false;
      for (final entry in hosts.entries) {
        final key = (entry.key as String).toLowerCase();
        final target = key.startsWith('full:')
            ? key.substring(5)
            : key.startsWith('domain:')
            ? key.substring(7)
            : key;
        if (value == target ||
            key.startsWith('domain:') && value.endsWith('.$target')) {
          final aliases = entry.value is List
              ? entry.value as List
              : [entry.value];
          if (aliases.whereType<String>().any(
            (alias) => loopback(alias, seen),
          )) {
            return true;
          }
        }
      }
      return false;
    }

    void walk(Object? value) {
      if (value is Map) {
        final address = value['address'] ?? value['server'];
        final port = value['port'] ?? value['server_port'];
        if (address is String &&
            ports.contains(port) &&
            loopback(address, {})) {
          throw const FormatException(
            'Custom outbound reenters an app listener',
          );
        }
        final redirect = value['redirect'];
        if (redirect is String) {
          final at = redirect.lastIndexOf(':');
          if (at > 0 &&
              ports.contains(int.tryParse(redirect.substring(at + 1))) &&
              loopback(redirect.substring(0, at), {})) {
            throw const FormatException(
              'Custom redirect reenters an app listener',
            );
          }
        }
        value.values.forEach(walk);
      } else if (value is List) {
        value.forEach(walk);
      }
    }

    walk(node);
  }
}
