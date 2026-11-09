import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/native_models.dart';
import '../../core/platform/nirang_native.dart';
import '../../core/platform/platform_backend.dart';
import '../../core/registration/device_registration.dart';
import '../../core/desktop_feedback.dart';
import '../../core/startup_trace.dart';
import '../../platform/windows/windows_access_diagnostics.dart';

final appControllerProvider = AsyncNotifierProvider<AppController, AppSnapshot>(
  AppController.new,
);

// main overrides once with the boot preference. Settings never hot-swap GPUs.
final performanceModeProvider = Provider<bool>((ref) => false);

class AppController extends AsyncNotifier<AppSnapshot> {
  AppController({
    Future<List<dynamic>> Function(String id)? selectServerOperation,
    Future<void> Function()? disconnectOperation,
  }) : _selectServerOperation =
           selectServerOperation ?? NirangNative.selectServer,
       _disconnectOperation = disconnectOperation ?? NirangNative.disconnect;

  final Future<List<dynamic>> Function(String id) _selectServerOperation;
  final Future<void> Function() _disconnectOperation;
  StreamSubscription<Map<dynamic, dynamic>>? _events;
  Future<void>? _logsRefresh;
  Future<void>? _subscriptionRefresh;
  Future<int>? _tcpPingOperation;
  final Map<String, Future<void>> _activeActions = {};
  final Map<String, DateTime> _lastActionStarted = {};
  int _settingsRevision = 0;

  @override
  Future<AppSnapshot> build() async {
    _events = NirangNative.events.listen(
      _handleEvent,
      onError: (Object error, StackTrace stack) {
        _set((value) => value.copyWith(subscriptionError: _errorText(error)));
      },
    );
    ref.onDispose(() => _events?.cancel());
    final bootstrap = await NirangNative.initialize();
    final snapshot = _parseBootstrap(bootstrap);
    StartupTrace.mark(StartupPhase.controllerReady);
    return snapshot;
  }

  AppSnapshot? get _current => state.asData?.value;

  void _set(AppSnapshot Function(AppSnapshot value) update) {
    final current = _current;
    if (current != null) state = AsyncData(update(current));
  }

  Future<void> refreshSubscription() async {
    final active = _subscriptionRefresh;
    if (active != null) return active;
    late final Future<void> request;
    request = _refreshSubscriptionOnce().whenComplete(() {
      if (identical(_subscriptionRefresh, request)) _subscriptionRefresh = null;
    });
    _subscriptionRefresh = request;
    return request;
  }

  Future<void> checkAccessPolicy() => NirangNative.checkAccessPolicy();

  Future<void> refreshPublicIp() => _runExclusiveAction(
    'publicIp',
    NirangNative.refreshPublicIp,
    cooldown: const Duration(seconds: 5),
  );

  Future<void> _refreshSubscriptionOnce() async {
    _set(
      (value) =>
          value.copyWith(isRefreshing: true, clearSubscriptionError: true),
    );
    try {
      final data = await NirangNative.refreshSubscription();
      _set(
        (value) => value.copyWith(
          servers: _servers(data['servers']),
          usage: SubscriptionUsage.fromMap(_map(data['usage'])),
          lastUpdated: _number(data['lastUpdated']),
          deletedServerCount: _number(data['deletedServerCount']),
        ),
      );
    } catch (error) {
      _set((value) => value.copyWith(subscriptionError: _errorText(error)));
      throw AccessFailure.from(error).subscriptionException;
    } finally {
      _set((value) => value.copyWith(isRefreshing: false));
    }
  }

  Future<void> selectServer(String id) async {
    final connection = _current?.connection;
    if (connection != null && (connection.isConnected || connection.isBusy)) {
      return _runExclusiveAction('connection', () => _selectServerOnce(id));
    }
    return _selectServerOnce(id);
  }

  Future<void> _selectServerOnce(String id) async {
    final previous = _current?.servers ?? const <ServerInfo>[];
    _set(
      (value) => value.copyWith(
        servers: [
          for (final server in value.servers)
            server.copyWith(selected: server.id == id),
        ],
      ),
    );
    try {
      // Acknowledge the selected row while Core switching continues separately.
      if (previous.any((server) => server.id == id && !server.selected)) {
        unawaited(
          DesktopFeedback.show(
            sound: _current?.settings.soundEffects ?? true,
            style: _current?.settings.soundStyle ?? 'notification',
          ),
        );
      }
      final servers = await _selectServerOperation(id);
      _set((value) => value.copyWith(servers: _servers(servers)));
    } on SavedSelectionConnectionFailure catch (failure, stack) {
      _set((value) => value.copyWith(servers: _servers(failure.servers)));
      Error.throwWithStackTrace(failure.cause, stack);
    } catch (_) {
      _set((value) => value.copyWith(servers: previous));
      rethrow;
    }
  }

  Future<void> reorderServers(int oldIndex, int newIndex) async {
    final previous = _current?.servers ?? const <ServerInfo>[];
    if (oldIndex < 0 || oldIndex >= previous.length) return;
    final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
    if (target < 0 || target >= previous.length || target == oldIndex) return;
    final reordered = List<ServerInfo>.of(previous);
    final item = reordered.removeAt(oldIndex);
    reordered.insert(target, item);
    _set((value) => value.copyWith(servers: List.unmodifiable(reordered)));
    try {
      final servers = await NirangNative.reorderServers(
        reordered.map((server) => server.id).toList(growable: false),
      );
      _set((value) => value.copyWith(servers: _servers(servers)));
    } catch (_) {
      _set((value) => value.copyWith(servers: previous));
      rethrow;
    }
  }

  Future<void> updateServerProfile(
    String id,
    Map<String, String> values,
  ) async {
    final servers = await NirangNative.updateServerProfile(id, values);
    _set((value) => value.copyWith(servers: _servers(servers)));
  }

  Future<String> exportServerShareLink(String id) =>
      NirangNative.exportServerShareLink(id);

  Future<void> deleteServer(String id) async {
    final data = await NirangNative.deleteServer(id);
    _set(
      (value) => value.copyWith(
        servers: _servers(data['servers']),
        deletedServerCount: _number(data['deletedServerCount']),
      ),
    );
  }

  Future<int> restoreDeletedServers() async {
    final data = await NirangNative.restoreDeletedServers();
    _set(
      (value) => value.copyWith(
        servers: _servers(data['servers']),
        deletedServerCount: _number(data['deletedServerCount']),
      ),
    );
    return _number(data['restored']);
  }

  Future<void> connect() => _runExclusiveAction(
    'connection',
    () => NirangNative.connect(_current?.selectedServer?.id),
  );
  Future<void> disconnect() =>
      _runExclusiveAction('disconnect', _disconnectOperation);
  Future<void> restartService() =>
      _runExclusiveAction('connection', NirangNative.restartService);

  Future<void> pingServer(String id) =>
      _runExclusiveAction('ping', () => _pingServerOnce(id));

  Future<void> _pingServerOnce(String id) async {
    _set((value) => value.copyWith(isPinging: true));
    try {
      await NirangNative.pingServer(id);
    } finally {
      // The native future completes only after the latency operation has
      // finished. Do not rely solely on the optional completion event: event
      // delivery can be interrupted while the operation itself succeeds.
      _set((value) => value.copyWith(isPinging: false));
    }
  }

  Future<int> tcpPingServer(String id) {
    final active = _tcpPingOperation;
    if (active != null) return active;
    late final Future<int> request;
    request = NirangNative.tcpPingServer(id).whenComplete(() {
      if (identical(_tcpPingOperation, request)) _tcpPingOperation = null;
    });
    _tcpPingOperation = request;
    return request;
  }

  Future<void> pingAll() => _runExclusiveAction('ping', _pingAllOnce);

  Future<void> _pingAllOnce() async {
    _set((value) => value.copyWith(isPinging: true));
    try {
      await NirangNative.pingAll();
    } finally {
      // Always release the UI latch on success, cancellation, timeout, or
      // error, including the case where pingCompleted is never delivered.
      _set((value) => value.copyWith(isPinging: false));
    }
  }

  Future<void> tcpPingAll() => _runExclusiveAction('ping', _tcpPingAllOnce);

  Future<void> _tcpPingAllOnce() async {
    final servers = _current?.servers ?? const <ServerInfo>[];
    if (servers.isEmpty) return;
    _set((value) => value.copyWith(isPinging: true));
    try {
      final results = <String, int>{};
      const batchSize = 8;
      for (var start = 0; start < servers.length; start += batchSize) {
        final end = (start + batchSize).clamp(0, servers.length);
        final batch = servers.sublist(start, end);
        await Future.wait([
          for (final server in batch)
            NirangNative.tcpPingServer(
              server.id,
            ).then((value) => results[server.id] = value),
        ]);
      }
      _set(
        (value) => value.copyWith(
          servers: [
            for (final server in value.servers)
              server.copyWith(
                ping: results[server.id],
                clearPing: (results[server.id] ?? -1) <= 0,
                status: (results[server.id] ?? -1) > 0 ? 'success' : 'timeout',
              ),
          ],
        ),
      );
    } finally {
      _set((value) => value.copyWith(isPinging: false));
    }
  }

  Future<void> sortServersByTestResults() async {
    final current = _current?.servers ?? const <ServerInfo>[];
    final indexed = current.indexed.toList(growable: false);
    final sorted = [...indexed]
      ..sort((a, b) {
        final aPing = a.$2.ping;
        final bPing = b.$2.ping;
        if (aPing == null && bPing == null) return a.$1.compareTo(b.$1);
        if (aPing == null) return 1;
        if (bPing == null) return -1;
        final compared = aPing.compareTo(bPing);
        return compared != 0 ? compared : a.$1.compareTo(b.$1);
      });
    final ids = sorted.map((entry) => entry.$2.id).toList(growable: false);
    final servers = await NirangNative.reorderServers(ids);
    _set((value) => value.copyWith(servers: _servers(servers)));
  }

  Future<void> cancelPing() =>
      _runExclusiveAction('pingCancel', _cancelPingOnce);

  Future<void> _cancelPingOnce() async {
    await NirangNative.cancelPing();
    _set((value) => value.copyWith(isPinging: false));
  }

  Future<void> clearSystemProxy() =>
      _runExclusiveAction('systemProxy', NirangNative.clearSystemProxy);

  Future<void> setSystemProxy() =>
      _runExclusiveAction('systemProxy', NirangNative.setSystemProxy);

  Future<void> updateSettings(Map<String, Object?> values) {
    if (values.keys.any(_networkSettingKeys.contains)) {
      return _runExclusiveAction(
        'connection',
        () => _updateSettingsOnce(values),
      );
    }
    return _updateSettingsOnce(values);
  }

  Future<void> _updateSettingsOnce(Map<String, Object?> values) async {
    final previous = _current?.settings ?? const NativeSettings();
    final revision = ++_settingsRevision;
    _set((value) => value.copyWith(settings: previous.withUpdates(values)));
    try {
      final map = await NirangNative.updateSettings(values);
      if (revision == _settingsRevision) {
        _set((value) => value.copyWith(settings: NativeSettings.fromMap(map)));
      }
    } catch (_) {
      if (revision == _settingsRevision) {
        _set((value) => value.copyWith(settings: previous));
      }
      rethrow;
    }
  }

  Future<void> _runExclusiveAction(
    String key,
    Future<void> Function() operation, {
    Duration cooldown = const Duration(milliseconds: 600),
  }) {
    final active = _activeActions[key];
    if (active != null) return active;
    final now = DateTime.now();
    final lastStarted = _lastActionStarted[key];
    if (lastStarted != null && now.difference(lastStarted) < cooldown) {
      return Future<void>.value();
    }
    _lastActionStarted[key] = now;
    late final Future<void> request;
    request = Future<void>.sync(operation).whenComplete(() {
      if (identical(_activeActions[key], request)) _activeActions.remove(key);
    });
    _activeActions[key] = request;
    return request;
  }

  Future<void> resetSettings() => updateSettings(const {
    'systemProxyEnabled': true,
    'tunEnabled': false,
    'routingMode': 'bypassIran',
    'customDomains': '',
    'customIps': '',
    'enableLocalDns': true,
    'enableFakeDns': false,
    'remoteDns': 'https://dns.google/dns-query',
    'directDnsEnabled': false,
    'directDnsAddress': '178.22.122.100',
    'vpnDns': '1.1.1.1',
    'vpnInterfaceAddress': '10.10.14.1/30',
    'vpnInterfaceIpv6Address': 'fdfe:dcba:9876::1/126',
    'localSocksPort': 10808,
    'localHttpPort': 10809,
    'enableUdp': true,
    'allowLanConnections': false,
    'localListenAddress': '0.0.0.0',
    'realPingConcurrency': 16,
    'realDelayUrl': 'https://www.gstatic.com/generate_204',
    'realDelayTimeoutSeconds': 8,
    'domainStrategy': 'AsIs',
    'sniffingEnabled': true,
    'sniffingType': 'http,tls,quic',
    'routeOnly': false,
    'xrayLogLevel': 'warning',
    'fragmentEnabled': false,
    'fragmentPackets': 'tlshello',
    'fragmentLength': '100-200',
    'fragmentInterval': '10-20',
    'fragmentMaxSplit': '0',
    'domesticDns': '223.5.5.5',
    'dnsQueryStrategy': 'Auto',
    'dnsParallelQuery': false,
    'dnsServeStale': false,
    'directTargetStrategy': 'AsIs',
    'proxyTargetStrategy': 'AsIs',
    'proxyDialStrategy': 'Auto',
    'happyEyeballs': false,
    'defaultFingerprint': 'chrome',
    'defaultUserAgent': '',
    'enableIpv6': true,
    'preferIpv6': false,
    'vpnMtu': 1500,
    'autoUpdate': true,
    'updateIntervalHours': 12,
    'themeMode': 'system',
    'accentColor': 'purple',
    'darkStyle': 'midnight',
    'sidebarRight': false,
    'soundEffects': true,
    'language': 'en',
    'performanceMode': false,
    'performanceModePrompted': false,
    'showRecentLogsOnHome': true,
    'startWithWindows': false,
    'ipCheckUrl': 'https://api.ip.sb/geoip',
  });

  Future<void> refreshLogs() {
    final running = _logsRefresh;
    if (running != null) return running;
    late final Future<void> request;
    request =
        (() async {
          try {
            final logs = await NirangNative.getLogs();
            _set((value) => value.copyWith(logs: _logs(logs)));
          } catch (_) {
            // Keep the last valid log snapshot if the activity is being recreated.
          }
        })().whenComplete(() {
          if (identical(_logsRefresh, request)) _logsRefresh = null;
        });
    _logsRefresh = request;
    return request;
  }

  Future<void> clearLogs() async {
    await NirangNative.clearLogs();
    _set((value) => value.copyWith(logs: const []));
  }

  Future<void> openTelegram() => NirangNative.openTelegram();
  Future<void> openExternalUrl(Uri url) =>
      NirangNative.openExternalUrl(url.toString());
  Future<void> exitApplication() => NirangNative.exitApplication();
  Future<void> restartApplication() => NirangNative.restartApplication();

  Future<void> recordTelegramDecision(String decision) async {
    await NirangNative.recordTelegramDecision(decision);
    _set((value) => value.copyWith(telegramEligible: false));
  }

  void _handleEvent(Map<dynamic, dynamic> event) {
    final type = '${event['type'] ?? ''}';
    final data = event['data'];
    switch (type) {
      case 'connectionState':
        _set(
          (value) =>
              value.copyWith(connection: ConnectionInfo.fromMap(_map(data))),
        );
      case 'servers':
        _set((value) => value.copyWith(servers: _servers(data)));
      case 'serverPing':
        final update = _map(data);
        final id = '${update['id'] ?? ''}';
        _set(
          (value) => value.copyWith(
            servers: [
              for (final server in value.servers)
                if (server.id == id)
                  server.copyWith(
                    ping: _nullableNumber(update['ping']),
                    status: '${update['status'] ?? 'idle'}',
                  )
                else
                  server,
            ],
          ),
        );
      case 'subscription':
        final update = _map(data);
        _set(
          (value) => value.copyWith(
            servers: _servers(update['servers']),
            usage: SubscriptionUsage.fromMap(_map(update['usage'])),
            lastUpdated: _number(update['lastUpdated']),
            deletedServerCount: _number(update['deletedServerCount']),
          ),
        );
      case 'settings':
        _set(
          (value) =>
              value.copyWith(settings: NativeSettings.fromMap(_map(data))),
        );
      case 'trafficUpdated':
        _set(
          (value) => value.copyWith(traffic: TrafficUsage.fromMap(_map(data))),
        );
      case 'logEntry':
        try {
          final entry = LogEntry.fromMap(_map(data));
          _set(
            (value) => value.copyWith(
              logs: List.unmodifiable(
                [
                  ...value.logs,
                  entry,
                ].skip(value.logs.length >= 250 ? value.logs.length - 249 : 0),
              ),
            ),
          );
        } catch (_) {
          // Ignore malformed native log events.
        }
      case 'coreVersion':
        _set((value) => value.copyWith(coreVersion: '$data'));
      case 'subscriptionError':
        _set((value) => value.copyWith(subscriptionError: '$data'));
      case 'accessBlocked':
        final details = _map(data);
        markDeviceAccessBlocked('${details['message'] ?? ''}');
      case 'updateRequired':
        final details = _map(data);
        markDeviceUpdateRequired('${details['message'] ?? ''}');
      case 'pingCompleted':
      case 'pingCancelled':
        _set((value) => value.copyWith(isPinging: false));
    }
  }

  AppSnapshot _parseBootstrap(Map<dynamic, dynamic> map) => AppSnapshot(
    servers: _servers(map['servers']),
    connection: ConnectionInfo.fromMap(_map(map['connection'])),
    usage: SubscriptionUsage.fromMap(_map(map['usage'])),
    traffic: TrafficUsage.fromMap(_map(map['traffic'])),
    settings: NativeSettings.fromMap(_map(map['settings'])),
    logs: _logs(map['logs'] as List<dynamic>? ?? const []),
    lastUpdated: _number(map['lastUpdated']),
    coreVersion: '${map['coreVersion'] ?? 'Unavailable'}',
    appVersion: '${map['appVersion'] ?? '0.3.8+12'}',
    subscriptionConfigured: map['subscriptionConfigured'] == true,
    telegramEligible: map['telegramEligible'] == true,
    subscriptionError: map['subscriptionError']?.toString(),
    deletedServerCount: _number(map['deletedServerCount']),
  );
}

const _networkSettingKeys = <String>{
  'localBypassMode',
  'tunEnabled',
  'routingMode',
  'customDomains',
  'customIps',
  'enableLocalDns',
  'enableFakeDns',
  'directDnsEnabled',
  'remoteDns',
  'directDnsAddress',
  'vpnDns',
  'vpnInterfaceAddress',
  'vpnInterfaceIpv6Address',
  'localSocksPort',
  'localHttpPort',
  'vpnMtu',
  'domainStrategy',
  'sniffingEnabled',
  'routeOnly',
  'blockQuic',
  'muxEnabled',
  'muxConcurrency',
  'muxXudpConcurrency',
  'muxQuicHandling',
  'enableIpv6',
  'preferIpv6',
  'enableUdp',
  'allowLanConnections',
  'localListenAddress',
  'sniffingType',
  'xrayLogLevel',
  'fragmentEnabled',
  'fragmentPackets',
  'fragmentLength',
  'fragmentInterval',
  'fragmentMaxSplit',
  'domesticDns',
  'dnsQueryStrategy',
  'dnsParallelQuery',
  'dnsServeStale',
  'directTargetStrategy',
  'proxyTargetStrategy',
  'proxyDialStrategy',
  'happyEyeballs',
  'defaultFingerprint',
  'defaultUserAgent',
};

Map<dynamic, dynamic> _map(dynamic value) => value is Map ? value : const {};
int _number(dynamic value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;
int? _nullableNumber(dynamic value) => value == null ? null : _number(value);
List<ServerInfo> _servers(dynamic value) => value is List
    ? value.whereType<Map>().map(ServerInfo.fromMap).toList(growable: false)
    : const [];
List<LogEntry> _logs(List<dynamic> value) {
  final result = <LogEntry>[];
  for (final item in value.whereType<Map>().take(250)) {
    try {
      result.add(LogEntry.fromMap(item));
    } catch (_) {
      // A malformed native entry must not take down the entire log viewer.
    }
  }
  return List.unmodifiable(result);
}

String _errorText(Object error) => error
    .toString()
    .replaceFirst(RegExp(r'^PlatformException\([^,]+,\s*'), '')
    .split(',')
    .first;
