import 'dart:convert';
import 'dart:io';

/// Closed, non-secret profile settings. Private WARP keys never enter this map.
class WindowsAetherOptions {
  WindowsAetherOptions._(this._values);
  final Map<String, dynamic> _values;

  static const protocols = ['masque', 'wg', 'gool', 'mim', 'wg-over-masque'];
  static const _fields = {
    'protocol',
    'endpointHistory',
    'mode',
    'carrier',
    'scan',
    'ipFamily',
    'endpoint',
    'outerEndpoint',
    'innerEndpoint',
    'keepalive',
    'dns',
    'startupTimeoutSeconds',
    'exitLocation',
    'obfuscation',
    'masqueSni',
    'fragment',
    'fragmentSize',
    'fragmentDelay',
    'ech',
    'echDns',
    'echDomain',
    'fingerprint',
    'psiphon',
    'psiphonMode',
    'psiphonRegion',
    'psiphonCdnIps',
    'psiphonCdnSni',
    'psiphonCdnSets',
    'registrationApi',
    'registrationSni',
    'registrationHost',
  };
  static WindowsAetherOptions parse(String source) {
    if (source.length > 32768) {
      throw const FormatException('Aether profile is too large');
    }
    final value = jsonDecode(source);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Expected Aether object');
    }
    return WindowsAetherOptions.fromJson(value);
  }

  factory WindowsAetherOptions.fromJson(Map<String, dynamic> input) {
    final values = Map<String, dynamic>.from(input);
    final legacy = values.containsKey('mode');
    for (final key in values.keys) {
      if (!_fields.contains(key)) {
        throw FormatException('Unsupported Aether setting: $key');
      }
    }
    final history = values['endpointHistory'];
    if (history != null) {
      if (history is! Map || history.length > protocols.length) {
        throw const FormatException('Invalid endpoint history');
      }
      final checked = <String, Map<String, String>>{};
      for (final entry in history.entries) {
        if (!protocols.contains(entry.key) || entry.value is! Map) {
          throw const FormatException('Invalid endpoint history mode');
        }
        final addresses = Map<String, dynamic>.from(entry.value as Map);
        if (addresses.keys.any(
          (key) => !const {
            'endpoint',
            'outerEndpoint',
            'innerEndpoint',
          }.contains(key),
        )) {
          throw const FormatException('Invalid endpoint history field');
        }
        if (addresses.values.any((v) => v is! String)) {
          throw const FormatException('Invalid endpoint history address');
        }
        WindowsAetherOptions.fromJson({'protocol': entry.key, ...addresses});
        checked[entry.key as String] = addresses.map(
          (k, v) => MapEntry(k, v as String),
        );
      }
      values['endpointHistory'] = checked;
    }
    const aliases = {
      'wireguard': 'wg',
      'warp-in-warp': 'gool',
      'masque-in-masque': 'mim',
      'wireguard-over-masque': 'wg-over-masque',
    };
    final raw = values.remove('mode') ?? values['protocol'] ?? 'masque';
    if (legacy &&
        input['protocol'] != null &&
        (aliases[input['protocol']] ?? input['protocol']) !=
            (aliases[raw] ?? raw)) {
      throw const FormatException(
        'Conflicting Aether protocol and legacy mode',
      );
    }
    values['protocol'] = aliases[raw] ?? raw;
    void choice(String key, List<String> allowed, String fallback) {
      values[key] ??= fallback;
      if (!allowed.contains(values[key])) {
        throw FormatException('Invalid Aether $key');
      }
    }

    choice('protocol', protocols, 'masque');
    final overMasque = [
      'masque',
      'mim',
      'wg-over-masque',
    ].contains(values['protocol']);
    // Legacy Android represents WireGuard UDP with h3. Normalize at import.
    if (!overMasque &&
        (values['carrier'] == null || values['carrier'] == 'h3')) {
      values['carrier'] = 'udp';
    }
    choice(
      'carrier',
      overMasque ? ['h2', 'h3'] : ['udp'],
      overMasque ? 'h3' : 'udp',
    );
    if (values['scan'] == 'stealth') values['scan'] = 'verified';
    choice('scan', [
      'turbo',
      'balanced',
      'thorough',
      'verified',
      'ironclad',
    ], 'balanced');
    if (values['ipFamily'] == 'dual') values['ipFamily'] = 'both';
    choice('ipFamily', ['v4', 'v6', 'both'], 'v4');
    choice('obfuscation', [
      'auto',
      'off',
      'light',
      'firewall',
      'balanced',
      'gfw',
      'aggressive',
    ], 'auto');
    choice('psiphon', ['off', 'chain', 'reverse', 'only'], 'off');
    choice('psiphonMode', ['auto', 'cdn', 'direct'], 'auto');
    choice('fingerprint', [
      'native',
      'chrome',
      'chrome-120',
      'firefox',
      'semi-python',
      'go',
    ], 'native');
    if (!overMasque && values['fingerprint'] != 'native') {
      throw const FormatException('TLS fingerprint requires MASQUE');
    }
    if (values['psiphon'] == 'reverse' && !overMasque) {
      throw const FormatException('Reverse Psiphon requires MASQUE');
    }
    for (final key in ['fragment', 'ech']) {
      values[key] ??= false;
      if (values[key] is! bool) throw FormatException('Invalid Aether $key');
      if (!overMasque && values[key] == true) {
        throw FormatException('$key requires MASQUE');
      }
    }
    if (values['fragment'] == true &&
        values['carrier'] != 'h2' &&
        values['psiphon'] != 'reverse') {
      throw const FormatException('TLS fragmentation requires HTTP/2');
    }
    for (final key in values.keys.toList()) {
      if (key == 'endpointHistory') continue; // Validated structured metadata above.
      if ([
        'fragment',
        'ech',
        'keepalive',
        'startupTimeoutSeconds',
      ].contains(key)) {
        continue;
      }
      final value = values[key];
      if (value == null) {
        values.remove(key);
        continue;
      }
      if (value is! String ||
          value.length > 4096 ||
          value.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
          value.trimLeft().startsWith('-')) {
        throw FormatException('Invalid Aether $key');
      }
      values[key] = value.trim();
    }
    for (final key in ['endpoint', 'outerEndpoint', 'innerEndpoint']) {
      if ((values[key] as String? ?? '').isNotEmpty) {
        validateEndpoint(values[key]);
      }
    }
    final twoHops = [
      'gool',
      'mim',
      'wg-over-masque',
    ].contains(values['protocol']);
    if (legacy &&
        twoHops &&
        (values['endpoint'] ?? '') != '' &&
        (values['outerEndpoint'] ?? '') == '') {
      values['outerEndpoint'] = values.remove('endpoint');
    }
    if (!twoHops &&
        [
          'outerEndpoint',
          'innerEndpoint',
        ].any((key) => (values[key] ?? '') != '')) {
      throw const FormatException('Hop endpoints require a two-hop protocol');
    }
    if (twoHops && (values['endpoint'] ?? '') != '') {
      throw const FormatException('Use separate outer and inner endpoints');
    }
    if (['gool', 'mim'].contains(values['protocol']) &&
        (values['outerEndpoint'] ?? '') != '' &&
        (values['innerEndpoint'] ?? '') != '' &&
        base64Encode(
              InternetAddress.tryParse(
                Uri.parse('udp://${values['outerEndpoint']}').host,
              )!.rawAddress,
            ) ==
            base64Encode(
              InternetAddress.tryParse(
                Uri.parse('udp://${values['innerEndpoint']}').host,
              )!.rawAddress,
            )) {
      throw const FormatException('The two hop endpoints must differ');
    }
    for (final key in ['fragmentSize', 'fragmentDelay']) {
      final value = values[key] as String?;
      if (value == null || value.isEmpty) continue;
      final match = RegExp(r'^(\d+)(?:-(\d+))?$').firstMatch(value);
      final max = key == 'fragmentSize' ? 16384 : 60000;
      if (match == null) throw FormatException('Invalid $key range');
      final lo = int.parse(match[1]!);
      final hi = int.parse(match[2] ?? match[1]!);
      if (lo < 1 || hi < lo || hi > max) {
        throw FormatException('Invalid $key range');
      }
    }
    final region = values['psiphonRegion'] as String? ?? '';
    if (region.isNotEmpty && !RegExp(r'^[A-Za-z]{2}$').hasMatch(region)) {
      throw const FormatException('Invalid Psiphon region');
    }
    values['psiphonRegion'] = region.toUpperCase();
    final exit = values['exitLocation'] as String? ?? '';
    if (exit.isNotEmpty &&
        !RegExp(r'^!?[A-Za-z]{2}(?:,[A-Za-z]{2})*$').hasMatch(exit)) {
      throw const FormatException('Invalid exit location rule');
    }
    if (exit.isNotEmpty) values['exitLocation'] = exit.toUpperCase();
    values['keepalive'] ??= 5;
    values['startupTimeoutSeconds'] ??= 90;
    for (final key in ['keepalive', 'startupTimeoutSeconds']) {
      final value = values[key];
      if (value is! int ||
          value < (key == 'keepalive' ? 0 : 5) ||
          value > (key == 'keepalive' ? 65535 : 300)) {
        throw FormatException('Invalid Aether $key');
      }
    }
    return WindowsAetherOptions._(Map.unmodifiable(values));
  }

  static void validateEndpoint(String value) {
    final uri = Uri.tryParse('udp://$value');
    if (uri == null ||
        uri.host.isEmpty ||
        !uri.hasPort ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        uri.path.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('Expected endpoint IPv4:port or [IPv6]:port');
    }
    if (InternetAddress.tryParse(uri.host) == null) {
      throw const FormatException(
        'Endpoint must contain an IPv4 or IPv6 address',
      );
    }
  }

  String get protocol => _values['protocol'] as String;
  bool get overMasque => ['masque', 'mim', 'wg-over-masque'].contains(protocol);
  String get carrier => _values['carrier'] as String;
  String get psiphon => _values['psiphon'] as String;
  String text(String key, [String fallback = '']) =>
      _values[key] as String? ?? fallback;
  bool enabled(String key) => _values[key] == true;
  int get startupTimeoutSeconds => _values['startupTimeoutSeconds'] as int;
  Map<String, dynamic> toJson() => Map.from(_values);
}
