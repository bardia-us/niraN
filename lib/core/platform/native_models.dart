import 'package:flutter/material.dart';

int? _int(dynamic value) =>
    value is num ? value.toInt() : int.tryParse('$value');

class ServerInfo {
  const ServerInfo({
    required this.id,
    required this.name,
    required this.country,
    required this.protocol,
    required this.transport,
    required this.security,
    required this.port,
    required this.selected,
    required this.status,
    this.profileKind = 'uri',
    this.origin = 'subscription',
    this.infoAllowed = true,
    this.canEditTls = true,
    this.psiphon = false,
    this.psiphonRegion = 'auto',
    this.aetherProtocol = '',
    this.sni = '',
    this.fingerprint = '',
    this.alpn = '',
    this.echConfigList = '',
    this.echOutbound = '',
    this.cipherSuites = '',
    this.finalMask = '',
    this.allowInsecure = false,
    this.credentialLabel = '',
    this.credentialMasked = '',
    this.realityPublicKeyMasked = '',
    this.shortIdMasked = '',
    this.ping,
  });

  factory ServerInfo.fromMap(Map<dynamic, dynamic> map) => ServerInfo(
    profileKind:
        '${map['profileKind'] ?? (map['customKind'] == 'aether'
                ? 'aether'
                : map['isCustom'] == true
                ? map['engine']
                : 'uri')}',
    origin: '${map['origin'] ?? 'subscription'}',
    infoAllowed: map['infoAllowed'] != false && map['isCustom'] != true,
    canEditTls: map['canEditTls'] != false && map['isCustom'] != true,
    psiphon:
        map['psiphon'] == true ||
        (map['psiphon'] is String && map['psiphon'] != 'off'),
    psiphonRegion: '${map['psiphonRegion'] ?? 'auto'}',
    aetherProtocol: '${map['aetherProtocol'] ?? ''}',
    id: '${map['id'] ?? ''}',
    name: '${map['name'] ?? 'Server'}',
    country: '${map['country'] ?? ''}',
    protocol: '${map['protocol'] ?? ''}',
    transport: '${map['transport'] ?? ''}',
    security: '${map['security'] ?? ''}',
    port: _int(map['port']) ?? 0,
    sni: '${map['sni'] ?? ''}',
    fingerprint: '${map['fingerprint'] ?? ''}',
    alpn: '${map['alpn'] ?? ''}',
    echConfigList: '${map['echConfigList'] ?? ''}',
    echOutbound: '${map['echOutbound'] ?? ''}',
    cipherSuites: '${map['cipherSuites'] ?? ''}',
    finalMask: '${map['finalMask'] ?? ''}',
    allowInsecure: map['allowInsecure'] == true,
    credentialLabel: '${map['credentialLabel'] ?? ''}',
    credentialMasked: '${map['credentialMasked'] ?? ''}',
    realityPublicKeyMasked: '${map['realityPublicKeyMasked'] ?? ''}',
    shortIdMasked: '${map['shortIdMasked'] ?? ''}',
    ping: _int(map['ping']),
    selected: map['selected'] == true,
    status: '${map['status'] ?? 'idle'}',
  );

  final String profileKind;
  final String origin;
  final bool infoAllowed;
  final bool canEditTls;
  final bool psiphon;
  final String psiphonRegion;
  final String aetherProtocol;
  bool get isAether => profileKind == 'aether';
  bool get isCustom => profileKind != 'uri';
  final String id;
  final String name;
  final String country;
  final String protocol;
  final String transport;
  final String security;
  final int port;
  final String sni;
  final String fingerprint;
  final String alpn;
  final String echConfigList;
  final String echOutbound;
  final String cipherSuites;
  final String finalMask;
  final bool allowInsecure;
  final String credentialLabel;
  final String credentialMasked;
  final String realityPublicKeyMasked;
  final String shortIdMasked;
  final int? ping;
  final bool selected;
  final String status;

  String get aetherDescription {
    final label = switch (aetherProtocol) {
      'wg' => 'WireGuard / WARP',
      'masque' => 'MASQUE',
      'gool' => 'WARP-in-WARP',
      'mim' => 'MASQUE-in-MASQUE',
      'wg-over-masque' => 'WireGuard over MASQUE',
      'psiphon' => 'Psiphon',
      _ => 'Aether',
    };
    return psiphon && aetherProtocol != 'psiphon' ? '$label · Psiphon' : label;
  }

  String displayCountry([ConnectionInfo? connection]) {
    if (!isAether || !psiphon) return country;
    bool valid(String value) => RegExp(r'^[A-Z]{2}$').hasMatch(value);
    final configured = psiphonRegion.trim().toUpperCase();
    if (valid(configured)) return configured;
    final observed = connection?.publicCountry?.trim().toUpperCase() ?? '';
    return connection?.isConnected == true &&
            connection?.serverId == id &&
            connection?.publicIpChecked == true &&
            (connection?.publicIp?.trim().isNotEmpty ?? false) &&
            valid(observed)
        ? observed
        : '';
  }

  ServerInfo copyWith({
    int? ping,
    bool? selected,
    String? status,
    bool clearPing = false,
  }) => ServerInfo(
    profileKind: profileKind,
    origin: origin,
    infoAllowed: infoAllowed,
    canEditTls: canEditTls,
    psiphon: psiphon,
    psiphonRegion: psiphonRegion,
    aetherProtocol: aetherProtocol,
    id: id,
    name: name,
    country: country,
    protocol: protocol,
    transport: transport,
    security: security,
    port: port,
    sni: sni,
    fingerprint: fingerprint,
    alpn: alpn,
    echConfigList: echConfigList,
    echOutbound: echOutbound,
    cipherSuites: cipherSuites,
    finalMask: finalMask,
    allowInsecure: allowInsecure,
    credentialLabel: credentialLabel,
    credentialMasked: credentialMasked,
    realityPublicKeyMasked: realityPublicKeyMasked,
    shortIdMasked: shortIdMasked,
    ping: clearPing ? null : ping ?? this.ping,
    selected: selected ?? this.selected,
    status: status ?? this.status,
  );
}

class ConnectionInfo {
  const ConnectionInfo({
    this.state = 'disconnected',
    this.serverId,
    this.serverName,
    this.publicIp,
    this.aetherEndpoint,
    this.aetherInnerEndpoint,
    this.publicCountry,
    this.publicCity,
    this.publicIpChecked = false,
    this.error,
  });

  factory ConnectionInfo.fromMap(Map<dynamic, dynamic> map) => ConnectionInfo(
    state: '${map['state'] ?? 'disconnected'}',
    serverId: map['serverId']?.toString(),
    serverName: map['serverName']?.toString(),
    publicIp: map['publicIp']?.toString(),
    aetherEndpoint: map['aetherEndpoint']?.toString(),
    aetherInnerEndpoint: map['aetherInnerEndpoint']?.toString(),
    publicCountry: map['publicCountry']?.toString(),
    publicCity: map['publicCity']?.toString(),
    publicIpChecked: map['publicIpChecked'] == true,
    error: map['error']?.toString(),
  );

  final String state;
  final String? serverId;
  final String? serverName;
  final String? publicIp;
  final String? aetherEndpoint;
  final String? aetherInnerEndpoint;
  final String? publicCountry;
  final String? publicCity;
  final bool publicIpChecked;
  final String? error;

  bool get isConnected => state == 'connected';
  bool get isBusy => const {
    'preparing',
    'connecting',
    'restarting',
    'switching',
    'reconnecting',
    'stopping',
  }.contains(state);
  bool get canConnect => !isConnected && !isBusy;
}

class SubscriptionUsage {
  const SubscriptionUsage({
    this.upload,
    this.download,
    this.used,
    this.total,
    this.remaining,
    this.expire,
    this.unlimited = false,
    this.expired = false,
  });

  factory SubscriptionUsage.fromMap(Map<dynamic, dynamic> map) =>
      SubscriptionUsage(
        upload: _int(map['upload']),
        download: _int(map['download']),
        used: _int(map['used']),
        total: _int(map['total']),
        remaining: _int(map['remaining']),
        expire: _int(map['expire']),
        unlimited: map['unlimited'] == true,
        expired: map['expired'] == true,
      );

  final int? upload;
  final int? download;
  final int? used;
  final int? total;
  final int? remaining;
  final int? expire;
  final bool unlimited;
  final bool expired;
}

/// Bytes measured by niraN's selected proxy Core, since local tracking began.
/// Null means unobserved; subscription-provider and Windows-adapter totals are
/// deliberately not substituted for missing Core counters.
class TrafficUsage {
  const TrafficUsage({
    this.available = false,
    this.serverId,
    this.localDay,
    this.sessionUpload,
    this.sessionDownload,
    this.lifetimeUpload,
    this.lifetimeDownload,
    this.todayUpload,
    this.todayDownload,
    this.aggregateTodayUpload,
    this.aggregateTodayDownload,
    this.aggregateMonthUpload,
    this.aggregateMonthDownload,
    this.uploadBytesPerSecond,
    this.downloadBytesPerSecond,
    this.unavailableReason,
  });

  factory TrafficUsage.fromMap(Map<dynamic, dynamic> map) => TrafficUsage(
    available: map['available'] == true,
    serverId: map['serverId']?.toString(),
    localDay: map['localDay']?.toString(),
    sessionUpload: _int(map['sessionUpload']),
    sessionDownload: _int(map['sessionDownload']),
    lifetimeUpload: _int(map['lifetimeUpload']),
    lifetimeDownload: _int(map['lifetimeDownload']),
    todayUpload: _int(map['todayUpload']),
    todayDownload: _int(map['todayDownload']),
    aggregateTodayUpload: _int(map['aggregateTodayUpload']),
    aggregateTodayDownload: _int(map['aggregateTodayDownload']),
    aggregateMonthUpload: _int(map['aggregateMonthUpload']),
    aggregateMonthDownload: _int(map['aggregateMonthDownload']),
    uploadBytesPerSecond: (map['uploadBytesPerSecond'] as num?)?.toDouble(),
    downloadBytesPerSecond: (map['downloadBytesPerSecond'] as num?)?.toDouble(),
    unavailableReason: map['unavailableReason']?.toString(),
  );

  final bool available;
  final String? serverId;
  final String? localDay;
  final int? sessionUpload;
  final int? sessionDownload;
  final int? lifetimeUpload;
  final int? lifetimeDownload;
  final int? todayUpload;
  final int? todayDownload;
  final int? aggregateTodayUpload;
  final int? aggregateTodayDownload;
  final int? aggregateMonthUpload;
  final int? aggregateMonthDownload;
  final double? uploadBytesPerSecond;
  final double? downloadBytesPerSecond;
  final String? unavailableReason;

  Map<String, Object?> toMap() => {
    'available': available,
    'serverId': serverId,
    'localDay': localDay,
    'sessionUpload': sessionUpload,
    'sessionDownload': sessionDownload,
    'lifetimeUpload': lifetimeUpload,
    'lifetimeDownload': lifetimeDownload,
    'todayUpload': todayUpload,
    'todayDownload': todayDownload,
    'aggregateTodayUpload': aggregateTodayUpload,
    'aggregateTodayDownload': aggregateTodayDownload,
    'aggregateMonthUpload': aggregateMonthUpload,
    'aggregateMonthDownload': aggregateMonthDownload,
    'uploadBytesPerSecond': uploadBytesPerSecond,
    'downloadBytesPerSecond': downloadBytesPerSecond,
    'unavailableReason': unavailableReason,
  };
}

class NativeSettings {
  const NativeSettings({
    this.connectionMode = 'proxy',
    this.systemProxyEnabled = false,
    this.systemProxyState = 'clear',
    this.tunEnabled = false,
    this.routingMode = 'bypassIran',
    this.bypassIran = true,
    this.localBypassMode = 'auto',
    this.customRulesEnabled = false,
    this.coreByProtocol = const {},
    this.customDomains = '',
    this.customIps = '',
    this.enableLocalDns = true,
    this.enableFakeDns = false,
    this.remoteDns = 'https://dns.google/dns-query',
    this.directDnsEnabled = false,
    this.directDnsAddress = '178.22.122.100',
    this.vpnDns = '1.1.1.1',
    this.vpnInterfaceAddress = '10.10.14.1/30',
    this.vpnInterfaceIpv6Address = 'fdfe:dcba:9876::1/126',
    this.localSocksPort = 10808,
    this.localHttpPort = 10809,
    this.enableUdp = true,
    this.allowLanConnections = false,
    this.localListenAddress = '0.0.0.0',
    this.realPingConcurrency = 16,
    this.realDelayUrl = 'https://www.gstatic.com/generate_204',
    this.realDelayTimeoutSeconds = 8,
    this.domainStrategy = 'AsIs',
    this.sniffingEnabled = true,
    this.sniffingType = 'http,tls,quic',
    this.routeOnly = false,
    this.blockQuic = false,
    this.muxEnabled = false,
    this.muxConcurrency = 8,
    this.muxXudpConcurrency = 16,
    this.muxQuicHandling = 'reject',
    this.xrayLogLevel = 'warning',
    this.fragmentEnabled = false,
    this.fragmentPackets = 'tlshello',
    this.fragmentLength = '100-200',
    this.fragmentInterval = '10-20',
    this.fragmentMaxSplit = '0',
    this.domesticDns = '223.5.5.5',
    this.dnsQueryStrategy = 'Auto',
    this.dnsParallelQuery = false,
    this.dnsServeStale = false,
    this.directTargetStrategy = 'AsIs',
    this.proxyTargetStrategy = 'AsIs',
    this.proxyDialStrategy = 'Auto',
    this.happyEyeballs = false,
    this.defaultFingerprint = 'chrome',
    this.defaultUserAgent = '',
    this.enableIpv6 = true,
    this.preferIpv6 = false,
    this.vpnMtu = 1500,
    this.autoUpdate = true,
    this.updateIntervalHours = 12,
    this.themeMode = 'system',
    this.accentColor = 'purple',
    this.darkStyle = 'graphite',
    this.sidebarRight = false,
    this.navigationPosition = '',
    this.soundEffects = true,
    this.soundStyle = 'notification',
    this.homeLayout = '',
    this.homeUsageSide = 'right',
    this.homeControlOrder = 'systemProxy,clearProxy,tun',
    this.language = 'en',
    this.performanceMode = false,
    this.performanceModePrompted = false,
    this.showRecentLogsOnHome = true,
    this.subscriptionServersCollapsed = false,
    this.aetherServersCollapsed = false,
    this.startWithWindows = false,
    this.ipCheckUrl = 'https://api.ip.sb/geoip',
    this.telegramUrlConfigured = true,
    this.telegramContact = '',
  });

  factory NativeSettings.fromMap(Map<dynamic, dynamic> map) => NativeSettings(
    connectionMode: '${map['connectionMode'] ?? 'proxy'}',
    systemProxyEnabled: map['systemProxyEnabled'] == true,
    systemProxyState:
        '${map['systemProxyState'] ?? (map['systemProxyEnabled'] == true ? 'niran' : 'clear')}',
    tunEnabled:
        map['tunEnabled'] == true ||
        (!map.containsKey('tunEnabled') && map['connectionMode'] == 'vpn'),
    routingMode: '${map['routingMode'] ?? 'bypassIran'}',
    bypassIran: map['bypassIran'] is bool
        ? map['bypassIran'] as bool
        : (map['routingMode'] ?? 'bypassIran') == 'bypassIran',
    customRulesEnabled: map['customRulesEnabled'] is bool
        ? map['customRulesEnabled'] as bool
        : map['routingMode'] == 'custom',
    coreByProtocol:
        (map['coreByProtocol'] as Map?)?.map((k, v) => MapEntry('$k', '$v')) ??
        const {},
    customDomains: '${map['customDomains'] ?? ''}',
    customIps: '${map['customIps'] ?? ''}',
    enableLocalDns: map['enableLocalDns'] != false,
    enableFakeDns: map['enableFakeDns'] == true,
    remoteDns: '${map['remoteDns'] ?? 'https://dns.google/dns-query'}',
    directDnsEnabled: map['directDnsEnabled'] == true,
    directDnsAddress: '${map['directDnsAddress'] ?? '178.22.122.100'}',
    vpnDns: '${map['vpnDns'] ?? '1.1.1.1'}',
    vpnInterfaceAddress: '${map['vpnInterfaceAddress'] ?? '10.10.14.1/30'}',
    vpnInterfaceIpv6Address:
        '${map['vpnInterfaceIpv6Address'] ?? 'fdfe:dcba:9876::1/126'}',
    localSocksPort: _int(map['localSocksPort']) ?? 10808,
    localHttpPort: _int(map['localHttpPort']) ?? 10809,
    enableUdp: map['enableUdp'] != false,
    allowLanConnections: map['allowLanConnections'] == true,
    localListenAddress: '${map['localListenAddress'] ?? '0.0.0.0'}',
    realPingConcurrency: _int(map['realPingConcurrency']) ?? 16,
    realDelayUrl:
        '${map['realDelayUrl'] ?? 'https://www.gstatic.com/generate_204'}',
    realDelayTimeoutSeconds: _int(map['realDelayTimeoutSeconds']) ?? 8,
    domainStrategy: '${map['domainStrategy'] ?? 'AsIs'}',
    sniffingEnabled: map['sniffingEnabled'] != false,
    sniffingType: '${map['sniffingType'] ?? 'http,tls,quic'}',
    routeOnly: map['routeOnly'] == true,
    blockQuic: map['blockQuic'] == true,
    muxEnabled: map['muxEnabled'] == true,
    muxConcurrency: _int(map['muxConcurrency']) ?? 8,
    muxXudpConcurrency: _int(map['muxXudpConcurrency']) ?? 16,
    muxQuicHandling: '${map['muxQuicHandling'] ?? 'reject'}',
    xrayLogLevel: '${map['xrayLogLevel'] ?? 'warning'}',
    fragmentEnabled: map['fragmentEnabled'] == true,
    fragmentPackets: '${map['fragmentPackets'] ?? 'tlshello'}',
    fragmentLength: '${map['fragmentLength'] ?? '100-200'}',
    fragmentInterval: '${map['fragmentInterval'] ?? '10-20'}',
    fragmentMaxSplit: '${map['fragmentMaxSplit'] ?? '0'}',
    domesticDns: '${map['domesticDns'] ?? '223.5.5.5'}',
    dnsQueryStrategy: '${map['dnsQueryStrategy'] ?? 'Auto'}',
    dnsParallelQuery: map['dnsParallelQuery'] == true,
    dnsServeStale: map['dnsServeStale'] == true,
    directTargetStrategy: '${map['directTargetStrategy'] ?? 'AsIs'}',
    proxyTargetStrategy: '${map['proxyTargetStrategy'] ?? 'AsIs'}',
    proxyDialStrategy: '${map['proxyDialStrategy'] ?? 'Auto'}',
    happyEyeballs: map['happyEyeballs'] == true,
    defaultFingerprint: '${map['defaultFingerprint'] ?? 'chrome'}',
    defaultUserAgent: '${map['defaultUserAgent'] ?? ''}',
    enableIpv6: map['enableIpv6'] != false,
    preferIpv6: map['preferIpv6'] == true,
    vpnMtu: _int(map['vpnMtu']) ?? 1500,
    autoUpdate: map['autoUpdate'] != false,
    updateIntervalHours: _int(map['updateIntervalHours']) ?? 12,
    themeMode: '${map['themeMode'] ?? 'system'}',
    accentColor: '${map['accentColor'] ?? 'purple'}',
    darkStyle: '${map['darkStyle'] ?? 'graphite'}',
    sidebarRight: map['sidebarRight'] == true,
    localBypassMode: '${map['localBypassMode'] ?? 'auto'}',
    navigationPosition: '${map['navigationPosition'] ?? ''}',
    soundEffects: map['soundEffects'] != false,
    soundStyle: map['soundStyle'] == 'classic' ? 'classic' : 'notification',
    homeLayout: map['homeLayout'] is String ? map['homeLayout'] as String : '',
    homeUsageSide: map['homeUsageSide'] == 'left' ? 'left' : 'right',
    homeControlOrder:
        '${map['homeControlOrder'] ?? 'systemProxy,clearProxy,tun'}',
    language: '${map['language'] ?? 'en'}',
    performanceMode: map['performanceMode'] == true,
    performanceModePrompted: map['performanceModePrompted'] == true,
    showRecentLogsOnHome: map['showRecentLogsOnHome'] != false,
    subscriptionServersCollapsed: map['subscriptionServersCollapsed'] == true,
    aetherServersCollapsed: map['aetherServersCollapsed'] == true,
    startWithWindows: map['startWithWindows'] == true,
    ipCheckUrl: '${map['ipCheckUrl'] ?? 'https://api.ip.sb/geoip'}',
    telegramUrlConfigured: map['telegramUrlConfigured'] != false,
    telegramContact: '${map['telegramContact'] ?? ''}',
  );

  final String connectionMode;
  final bool systemProxyEnabled;
  final String systemProxyState;
  final bool tunEnabled;
  final String routingMode;
  final bool bypassIran;
  final bool customRulesEnabled;
  final Map<String, String> coreByProtocol;
  final String customDomains;
  final String customIps;
  final bool enableLocalDns;
  final bool enableFakeDns;
  final String remoteDns;
  final bool directDnsEnabled;
  final String directDnsAddress;
  final String vpnDns;
  final String vpnInterfaceAddress;
  final String vpnInterfaceIpv6Address;
  final int localSocksPort;
  final int localHttpPort;
  final bool enableUdp;
  final bool allowLanConnections;
  final String localListenAddress;
  final int realPingConcurrency;
  final String realDelayUrl;
  final int realDelayTimeoutSeconds;
  final String domainStrategy;
  final bool sniffingEnabled;
  final String sniffingType;
  final bool routeOnly;
  final bool blockQuic;
  final bool muxEnabled;
  final int muxConcurrency;
  final int muxXudpConcurrency;
  final String muxQuicHandling;
  final String xrayLogLevel;
  final bool fragmentEnabled;
  final String fragmentPackets;
  final String fragmentLength;
  final String fragmentInterval;
  final String fragmentMaxSplit;
  final String domesticDns;
  final String dnsQueryStrategy;
  final bool dnsParallelQuery;
  final bool dnsServeStale;
  final String directTargetStrategy;
  final String proxyTargetStrategy;
  final String proxyDialStrategy;
  final bool happyEyeballs;
  final String defaultFingerprint;
  final String defaultUserAgent;
  final bool enableIpv6;
  final bool preferIpv6;
  final int vpnMtu;
  final bool autoUpdate;
  final int updateIntervalHours;
  final String themeMode;
  final String accentColor;
  final String darkStyle;
  final bool sidebarRight;
  final String localBypassMode;
  final String navigationPosition;
  String get resolvedNavigationPosition => navigationPosition == 'top'
      ? 'bottom'
      : const ['left', 'right', 'bottom'].contains(navigationPosition)
      ? navigationPosition
      : sidebarRight
      ? 'right'
      : 'left';
  final bool soundEffects;
  final String soundStyle;
  final String homeLayout;
  final String homeUsageSide;
  final String homeControlOrder;

  List<String> get orderedHomeControls {
    const valid = ['systemProxy', 'clearProxy', 'tun'];
    final values = homeControlOrder.split(',');
    return values.length == 3 &&
            values.toSet().length == 3 &&
            values.every(valid.contains)
        ? values
        : valid;
  }

  final String language;
  final bool performanceMode;
  final bool performanceModePrompted;
  final bool showRecentLogsOnHome;
  final bool subscriptionServersCollapsed;
  final bool aetherServersCollapsed;
  final bool startWithWindows;
  final String ipCheckUrl;
  final bool telegramUrlConfigured;
  final String telegramContact;

  bool get isTunEnabled => tunEnabled || connectionMode == 'vpn';

  NativeSettings withUpdates(Map<String, Object?> values) {
    String stringValue(String key, String current) =>
        values.containsKey(key) ? '${values[key]}' : current;
    bool boolValue(String key, bool current) =>
        values[key] is bool ? values[key]! as bool : current;
    int intValue(String key, int current) =>
        values[key] is num ? (values[key]! as num).toInt() : current;

    return NativeSettings(
      connectionMode: stringValue('connectionMode', connectionMode),
      systemProxyEnabled: boolValue('systemProxyEnabled', systemProxyEnabled),
      systemProxyState: stringValue('systemProxyState', systemProxyState),
      tunEnabled: boolValue('tunEnabled', tunEnabled),
      routingMode: stringValue('routingMode', routingMode),
      bypassIran: values.containsKey('routingMode')
          ? values['routingMode'] == 'bypassIran'
          : boolValue('bypassIran', bypassIran),
      customRulesEnabled: values.containsKey('routingMode')
          ? values['routingMode'] == 'custom'
          : boolValue('customRulesEnabled', customRulesEnabled),
      coreByProtocol: {
        ...coreByProtocol,
        ...(values['coreByProtocol'] as Map?)?.map(
              (k, v) => MapEntry('$k', '$v'),
            ) ??
            {},
      },
      customDomains: stringValue('customDomains', customDomains),
      customIps: stringValue('customIps', customIps),
      enableLocalDns: boolValue('enableLocalDns', enableLocalDns),
      enableFakeDns: boolValue('enableFakeDns', enableFakeDns),
      remoteDns: stringValue('remoteDns', remoteDns),
      directDnsEnabled: boolValue('directDnsEnabled', directDnsEnabled),
      directDnsAddress: stringValue('directDnsAddress', directDnsAddress),
      vpnDns: stringValue('vpnDns', vpnDns),
      vpnInterfaceAddress: stringValue(
        'vpnInterfaceAddress',
        vpnInterfaceAddress,
      ),
      vpnInterfaceIpv6Address: stringValue(
        'vpnInterfaceIpv6Address',
        vpnInterfaceIpv6Address,
      ),
      localSocksPort: intValue('localSocksPort', localSocksPort),
      localHttpPort: intValue('localHttpPort', localHttpPort),
      enableUdp: boolValue('enableUdp', enableUdp),
      allowLanConnections: boolValue(
        'allowLanConnections',
        allowLanConnections,
      ),
      localListenAddress: stringValue('localListenAddress', localListenAddress),
      realPingConcurrency: intValue('realPingConcurrency', realPingConcurrency),
      realDelayUrl: stringValue('realDelayUrl', realDelayUrl),
      realDelayTimeoutSeconds: intValue(
        'realDelayTimeoutSeconds',
        realDelayTimeoutSeconds,
      ),
      domainStrategy: stringValue('domainStrategy', domainStrategy),
      sniffingEnabled: boolValue('sniffingEnabled', sniffingEnabled),
      sniffingType: stringValue('sniffingType', sniffingType),
      routeOnly: boolValue('routeOnly', routeOnly),
      blockQuic: boolValue('blockQuic', blockQuic),
      muxEnabled: boolValue('muxEnabled', muxEnabled),
      muxConcurrency: intValue('muxConcurrency', muxConcurrency),
      muxXudpConcurrency: intValue('muxXudpConcurrency', muxXudpConcurrency),
      muxQuicHandling: stringValue('muxQuicHandling', muxQuicHandling),
      xrayLogLevel: stringValue('xrayLogLevel', xrayLogLevel),
      fragmentEnabled: boolValue('fragmentEnabled', fragmentEnabled),
      fragmentPackets: stringValue('fragmentPackets', fragmentPackets),
      fragmentLength: stringValue('fragmentLength', fragmentLength),
      fragmentInterval: stringValue('fragmentInterval', fragmentInterval),
      fragmentMaxSplit: stringValue('fragmentMaxSplit', fragmentMaxSplit),
      domesticDns: stringValue('domesticDns', domesticDns),
      dnsQueryStrategy: stringValue('dnsQueryStrategy', dnsQueryStrategy),
      dnsParallelQuery: boolValue('dnsParallelQuery', dnsParallelQuery),
      dnsServeStale: boolValue('dnsServeStale', dnsServeStale),
      directTargetStrategy: stringValue(
        'directTargetStrategy',
        directTargetStrategy,
      ),
      proxyTargetStrategy: stringValue(
        'proxyTargetStrategy',
        proxyTargetStrategy,
      ),
      proxyDialStrategy: stringValue('proxyDialStrategy', proxyDialStrategy),
      happyEyeballs: boolValue('happyEyeballs', happyEyeballs),
      defaultFingerprint: stringValue('defaultFingerprint', defaultFingerprint),
      defaultUserAgent: stringValue('defaultUserAgent', defaultUserAgent),
      enableIpv6: boolValue('enableIpv6', enableIpv6),
      preferIpv6: boolValue('preferIpv6', preferIpv6),
      vpnMtu: intValue('vpnMtu', vpnMtu),
      autoUpdate: boolValue('autoUpdate', autoUpdate),
      updateIntervalHours: intValue('updateIntervalHours', updateIntervalHours),
      themeMode: stringValue('themeMode', themeMode),
      accentColor: stringValue('accentColor', accentColor),
      darkStyle: stringValue('darkStyle', darkStyle),
      sidebarRight: boolValue('sidebarRight', sidebarRight),
      localBypassMode: stringValue('localBypassMode', localBypassMode),
      navigationPosition: stringValue('navigationPosition', navigationPosition),
      soundEffects: boolValue('soundEffects', soundEffects),
      soundStyle: stringValue('soundStyle', soundStyle),
      homeLayout: stringValue('homeLayout', homeLayout),
      homeUsageSide: stringValue('homeUsageSide', homeUsageSide),
      homeControlOrder: stringValue('homeControlOrder', homeControlOrder),
      language: stringValue('language', language),
      performanceMode: boolValue('performanceMode', performanceMode),
      performanceModePrompted: boolValue(
        'performanceModePrompted',
        performanceModePrompted,
      ),
      subscriptionServersCollapsed: boolValue(
        'subscriptionServersCollapsed',
        subscriptionServersCollapsed,
      ),
      aetherServersCollapsed: boolValue(
        'aetherServersCollapsed',
        aetherServersCollapsed,
      ),
      showRecentLogsOnHome: boolValue(
        'showRecentLogsOnHome',
        showRecentLogsOnHome,
      ),
      startWithWindows: boolValue('startWithWindows', startWithWindows),
      ipCheckUrl: stringValue('ipCheckUrl', ipCheckUrl),
      telegramUrlConfigured: telegramUrlConfigured,
      telegramContact: telegramContact,
    );
  }

  ThemeMode get themeModeValue => switch (themeMode) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
}

class LogEntry {
  const LogEntry(this.time, this.level, this.message);

  factory LogEntry.fromMap(Map<dynamic, dynamic> map) {
    final now = DateTime.now();
    final rawTime = _int(map['time']);
    final maximum = now.add(const Duration(days: 1)).millisecondsSinceEpoch;
    final safeTime = rawTime != null && rawTime >= 0 && rawTime <= maximum
        ? rawTime
        : now.millisecondsSinceEpoch;
    final rawLevel = '${map['level'] ?? 'info'}';
    final level = const {'info', 'warning', 'error'}.contains(rawLevel)
        ? rawLevel
        : 'info';
    final rawMessage = '${map['message'] ?? ''}';
    final message = rawMessage.length <= 1200
        ? rawMessage
        : rawMessage.substring(0, 1200);
    return LogEntry(
      DateTime.fromMillisecondsSinceEpoch(safeTime),
      level,
      message,
    );
  }

  final DateTime time;
  final String level;
  final String message;
}

class AppSnapshot {
  const AppSnapshot({
    this.servers = const [],
    this.connection = const ConnectionInfo(),
    this.usage = const SubscriptionUsage(),
    this.traffic = const TrafficUsage(),
    this.settings = const NativeSettings(),
    this.logs = const [],
    this.lastUpdated = 0,
    this.coreVersion = 'Unavailable',
    this.appVersion = '0.3.7',
    this.subscriptionConfigured = false,
    this.telegramEligible = false,
    this.subscriptionError,
    this.isRefreshing = false,
    this.isPinging = false,
    this.deletedServerCount = 0,
  });

  final List<ServerInfo> servers;
  final ConnectionInfo connection;
  final SubscriptionUsage usage;
  final TrafficUsage traffic;
  final NativeSettings settings;
  final List<LogEntry> logs;
  final int lastUpdated;
  final String coreVersion;
  final String appVersion;
  final bool subscriptionConfigured;
  final bool telegramEligible;
  final String? subscriptionError;
  final bool isRefreshing;
  final bool isPinging;
  final int deletedServerCount;

  ServerInfo? get selectedServer {
    for (final server in servers) {
      if (server.selected) return server;
    }
    return servers.isEmpty ? null : servers.first;
  }

  AppSnapshot copyWith({
    List<ServerInfo>? servers,
    ConnectionInfo? connection,
    SubscriptionUsage? usage,
    TrafficUsage? traffic,
    NativeSettings? settings,
    List<LogEntry>? logs,
    int? lastUpdated,
    String? coreVersion,
    String? appVersion,
    bool? subscriptionConfigured,
    bool? telegramEligible,
    String? subscriptionError,
    bool clearSubscriptionError = false,
    bool? isRefreshing,
    bool? isPinging,
    int? deletedServerCount,
  }) => AppSnapshot(
    servers: servers ?? this.servers,
    connection: connection ?? this.connection,
    usage: usage ?? this.usage,
    traffic: traffic ?? this.traffic,
    settings: settings ?? this.settings,
    logs: logs ?? this.logs,
    lastUpdated: lastUpdated ?? this.lastUpdated,
    coreVersion: coreVersion ?? this.coreVersion,
    appVersion: appVersion ?? this.appVersion,
    subscriptionConfigured:
        subscriptionConfigured ?? this.subscriptionConfigured,
    telegramEligible: telegramEligible ?? this.telegramEligible,
    subscriptionError: clearSubscriptionError
        ? null
        : subscriptionError ?? this.subscriptionError,
    isRefreshing: isRefreshing ?? this.isRefreshing,
    isPinging: isPinging ?? this.isPinging,
    deletedServerCount: deletedServerCount ?? this.deletedServerCount,
  );
}
