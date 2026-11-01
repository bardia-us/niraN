import 'windows_aether_options.dart';
import 'windows_aether_fingerprints.dart';

class WindowsAetherArguments {
  static List<String> build(
    WindowsAetherOptions o,
    int port, {
    bool scan = false,
    bool register = false,
  }) {
    if (port < 1 || port > 65534) throw ArgumentError.value(port, 'port');
    final psiphon = (scan || register) && o.psiphon != 'reverse'
        ? 'off'
        : o.psiphon;
    final h2 = o.overMasque && (o.carrier == 'h2' || psiphon == 'reverse');
    final args = <String>[
      '--bind',
      '127.0.0.1:${psiphon == 'chain' ? port + 1 : port}',
    ];
    void add(String flag, String value) {
      if (value.isNotEmpty) args.addAll([flag, value]);
    }

    if (psiphon != 'only') {
      add('--protocol', o.protocol == 'wg-over-masque' ? 'gool' : o.protocol);
      if (o.protocol == 'gool') args.add('--gool-classic');
      add('--scan', o.text('scan'));
      add('--ip', o.text('ipFamily'));
      add('--dns', o.text('dns'));
      add('--exit-loc', o.text('exitLocation'));
      add('--keepalive', '${o.toJson()['keepalive']}');
      if (!h2 && o.text('obfuscation') != 'auto') {
        add('--noize', o.text('obfuscation'));
      }
      if (o.overMasque) {
        args.add('--tls-verify');
        add('--masque-sni', o.text('masqueSni', 'www.cloudflare.com'));
        if (h2) args.add('--h2');
        if (h2 && o.enabled('fragment')) {
          args.add('--fragment');
          add('--fragment-size', o.text('fragmentSize'));
          add('--fragment-delay', o.text('fragmentDelay'));
        }
        if (o.enabled('ech')) {
          add('--ech', 'auto');
          add('--ech-dns', o.text('echDns', 'udp://1.1.1.1'));
          add('--ech-domain', o.text('echDomain', 'cloudflare-ech.com'));
        }
        args.addAll(
          windowsAetherFingerprints[o.text('fingerprint')] ?? const [],
        );
      }
      if (!register) {
        if (o.protocol == 'wg-over-masque') {
          if (!scan) add('--peer', o.text('outerEndpoint'));
          add('--gool-peer', o.text('innerEndpoint'));
        } else if (o.protocol == 'gool' || o.protocol == 'mim') {
          final prefix = o.protocol == 'mim' ? '--mim' : '--wiw';
          if (scan ||
              (o.text('outerEndpoint').isEmpty &&
                  o.text('innerEndpoint').isEmpty)) {
            args.add('$prefix-scan');
          } else {
            add('$prefix-outer', o.text('outerEndpoint'));
            add('$prefix-inner', o.text('innerEndpoint'));
          }
        } else if (!scan) {
          add('--peer', o.text('endpoint'));
        }
        args.add(scan ? '--no-quick-reconnect' : '--quick-reconnect');
      }
    }
    if (register) {
      add(
        '--register',
        o.protocol == 'gool'
            ? 'gool-classic'
            : o.protocol == 'wg-over-masque'
            ? 'gool'
            : o.protocol,
      );
      add('--api-address', o.text('registrationApi'));
      add('--api-sni', o.text('registrationSni'));
      add('--api-host', o.text('registrationHost'));
    }
    if (psiphon != 'off') {
      args.add(psiphon == 'chain' ? '--psiphon' : '--psiphon-$psiphon');
      add('--psiphon-bind', '127.0.0.1:${psiphon == 'reverse' ? 0 : port}');
      add('--psiphon-mode', o.text('psiphonMode'));
      add('--psiphon-region', o.text('psiphonRegion'));
      if (o.text('psiphonMode') != 'direct') {
        add('--psiphon-cdn-ips', o.text('psiphonCdnIps'));
        if (o.text('psiphonCdnIps').isNotEmpty) {
          add('--psiphon-cdn-sni', o.text('psiphonCdnSni'));
        }
        add('--psiphon-cdn-sets', o.text('psiphonCdnSets'));
      }
    }
    add('--log-level', 'info');
    return args;
  }

  static List<String> keyFiles(String protocol) => switch (protocol) {
    'wg' => ['aether-wg.toml'],
    'gool' => ['aether-wg.toml', 'aether-wg-secondary.toml'],
    'mim' => ['aether-masque.toml', 'aether-masque-secondary.toml'],
    'wg-over-masque' => ['aether-masque.toml', 'aether-masque-gool.toml'],
    'masque' => ['aether-masque.toml'],
    _ => throw ArgumentError.value(protocol),
  };
}
