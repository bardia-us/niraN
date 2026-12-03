import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart';

import '../../core/platform/platform_backend.dart';
import '../../core/desktop_feedback.dart';
import '../../core/registration/device_registration.dart';
import '../../core/startup_trace.dart';
import '../../core/update_checker.dart';
import '../../features/vpn/home_layout.dart';
import 'windows_native_host.dart';
import 'windows_custom_profile.dart';
import 'windows_custom_runtime_config.dart';
import 'windows_custom_tun_config.dart';
import 'windows_custom_preflight.dart';
import 'aether/windows_aether_endpoint_memory.dart';
import 'aether/windows_aether_options.dart';
import 'aether/windows_aether_session.dart';

import 'windows_auto_start.dart';
import 'windows_real_delay.dart';
import 'windows_remote_access.dart';
import 'windows_server_record.dart';
import 'windows_sing_box_tun_config_builder.dart';
import 'windows_subscription_parser.dart';
import 'windows_xray_config_builder.dart';
import 'windows_ech_outbound_policy.dart';
import 'windows_core_selection.dart';
import 'windows_sing_box_proxy_config_builder.dart';
import 'windows_routing_policy.dart';
import 'windows_traffic.dart';
import 'windows_access_diagnostics.dart';
import 'windows_network_diagnostics.dart';
import 'windows_connection_diagnostics.dart';

part 'windows_multicore_backend.dart';

final class WindowsPlatformBackend
    implements
        NiranPlatformBackend,
        NiranRestartableBackend,
        NiranAetherBackend,
        NiranAetherSuggestionBackend,
        NiranAetherDraftBackend {
  final _connectionDiagnostics = WindowsConnectionDiagnostics();

  Future<Map<String, Object?>> diagnoseConnection({String? requestId}) {
    final epoch = _connectionEpoch;
    final state = _connection['state']?.toString() ?? 'disconnected';
    final transitioning = _transitioning || _connectionRequestPending;
    final tun = _tunEnabled;
    final core = _activeCore;
    final aether = _aetherSession;
    final expectCore = _expectXray;
    final expectTun = _expectTunFrontend;
    final tunMayExist = _tunFrontendMayExist;
    final proxyPort = _localHttpPort;
    return _connectionDiagnostics.check(
      requestId: requestId,
      state: transitioning ? 'busy' : state,
      canCheckDirect:
          !tunMayExist && (!tun || (!transitioning && state == 'disconnected')),
      checkTunRoute: tun && !transitioning && state == 'connected',
      httpProxyPort: proxyPort,
      readCore: () async {
        if (!expectCore || (aether != null && aether.socksPort == null)) {
          return false;
        }
        final statuses = await Future.wait([
          if (core == WindowsProxyCore.singBox)
            _host.getSingBoxStatus()
          else
            _host.getXrayStatus(),
          if (expectTun) _host.getTunFrontendStatus(),
        ]);
        if (statuses.any((status) => status['running'] == false)) return false;
        return statuses.every((status) => status['running'] == true)
            ? true
            : null;
      },
      isCurrent: () =>
          epoch == _connectionEpoch &&
          state == _connection['state'] &&
          transitioning == (_transitioning || _connectionRequestPending) &&
          tun == _tunEnabled &&
          expectCore == _expectXray &&
          expectTun == _expectTunFrontend &&
          tunMayExist == _tunFrontendMayExist &&
          proxyPort == _localHttpPort,
    );
  }

  void cancelConnectionDiagnosis({String? requestId}) =>
      _connectionDiagnostics.cancel(requestId: requestId);

  final Set<String> _localAetherIds = {};
  late final _aetherEndpointMemory = WindowsAetherEndpointMemory(
    file: File('${_dataDirectory.path}/aether-endpoint-history.json'),
    protect: _host.protectData,
    unprotect: _host.unprotectData,
    recover: _recoverAtomicFile,
    write: _writeJson,
  );

  @override
  Future<Map<dynamic, dynamic>> getAetherEndpointSuggestion(
    Map<String, Object?> values,
  ) async {
    final options = WindowsAetherOptions.fromJson(values);
    final network = await _readAetherNetwork();
    if (network == null) return {'available': false};
    return _aetherEndpointMemory.suggest(options, network.kind);
  }

  bool _localAetherLoadFailure = false;
  int _localAetherPresetRevision = 2;
  WindowsAetherSession? _aetherSession;
  WindowsAetherSession? _aetherPreparation;
  List<String>? _customTrafficInputs;
  int _connectionEpoch = 0;
  bool _validatingCustomCore = false;
  bool _connectionRequestPending = false;
  Future<void>? _disconnectRequest;
  final Future<void> Function(WindowsServerRecord)? _customCorePreflight;
  final _customProbeSessions = <WindowsAetherSession>{};

  @override
  Future<Map<dynamic, dynamic>> getAetherProfile(String id) async =>
      _readAetherProfile(id);
  @override
  Future<Map<dynamic, dynamic>> saveAetherProfile({
    String? id,
    required String name,
    required Map<String, Object?> values,
  }) => _withServerMutation(() => _saveLocalAether(id, name, values));
  @override
  Future<Map<dynamic, dynamic>> prepareAetherProfile(
    String id, {
    bool rescan = false,
  }) => _prepareLocalAether(id, rescan: rescan);
  @override
  Future<Map<dynamic, dynamic>> renewAetherIdentity(String id) =>
      _prepareLocalAether(id, renew: true);
  @override
  Future<bool> cancelAetherPreparation() async {
    final session = _aetherPreparation;
    if (session == null) return false;
    await session.stop();
    return true;
  }

  @override
  Future<Map<dynamic, dynamic>> scanAetherDraft({
    required String previewId,
    required Map<String, Object?> values,
  }) => _scanAetherDraft(previewId, values);
  WindowsPlatformBackend({
    WindowsNativeHostApi? host,
    Future<void> Function(WindowsServerRecord)? customCorePreflight,
    Directory? dataDirectory,
    Future<void> Function(int port)? proxyReadinessProbe,
    Future<void> Function()? tunReadinessProbe,
    Future<void> Function(List<int> ports)? localPortPreflight,
    Future<int> Function(WindowsServerRecord server)? endpointLatencyProbe,
    Future<int> Function(int httpPort)? realDelayProbe,
    RemoteAccessController? remoteAccess,
    AutoStartController? autoStartController,
    bool autoStartCore = true,
    Future<void>? startupReady,
    bool? useSingBoxTunFrontend,
    TrafficCounterQuery? trafficCounterQuery,
  }) : _customCorePreflight = customCorePreflight,
       _host = host ?? MethodChannelWindowsNativeHost(),
       _dataDirectory = dataDirectory ?? _defaultDataDirectory(),
       _proxyReadinessProbe = proxyReadinessProbe,
       _tunReadinessProbe = tunReadinessProbe,
       _localPortPreflight = localPortPreflight,
       _endpointLatencyProbe = endpointLatencyProbe,
       _realDelayProbe = realDelayProbe,
       _remoteAccess = remoteAccess ?? windowsRemoteAccess,
       _autoStartController =
           autoStartController ?? WindowsAutoStartController(),
       _autoStartCore = autoStartCore,
       _startupReady = startupReady,
       _singBoxTunFrontendEnabled =
           useSingBoxTunFrontend ?? _defaultSingBoxTunFrontendEnabled {
    _trafficLedger = WindowsTrafficLedger(
      file: File('${_dataDirectory.path}\\traffic-ledger.json'),
    );
    _trafficMonitor = WindowsTrafficMonitor(
      ledger: _trafficLedger,
      onChanged: _emitTraffic,
    );
    _injectedTrafficQuery = trafficCounterQuery;
    if (WindowsAccessDiagnostics.enabled) {
      final networkDiagnostics = WindowsNetworkDiagnostics(
        readNetwork: () => readWindowsNetworkState(_host),
      );
      var networkCheckPending = false;
      DateTime? lastNetworkCheck;
      void recordAccessDiagnostic(AccessDiagnostic event) {
        _log(event.error == null ? 'info' : 'warning', event.line);
        if (event.error != null &&
            !networkCheckPending &&
            (lastNetworkCheck == null ||
                DateTime.now().difference(lastNetworkCheck!) >
                    const Duration(seconds: 15))) {
          networkCheckPending = true;
          // No await: checks never delay the failure/result or block a retry.
          unawaited(
            (() async {
              try {
                final ready = _startupReady;
                if (ready != null) await ready;
                final value = await networkDiagnostics.check();
                _log('info', value.line);
                lastNetworkCheck = DateTime.now();
              } finally {
                networkCheckPending = false;
              }
            })(),
          );
        }
      }

      for (final event in WindowsAccessDiagnostics.recent) {
        recordAccessDiagnostic(event);
      }
      WindowsAccessDiagnostics.events.listen(recordAccessDiagnostic);
    }
    final nativeHost = _host;
    if (nativeHost is MethodChannelWindowsNativeHost) {
      _traySubscription = nativeHost.trayActions.listen(_handleTrayAction);
    }
  }

  static const _appVersionFallback = '0.3.8+12';
  static const _maxSubscriptionBytes = 4 * 1024 * 1024;
  static const _publicIpTimeout = Duration(seconds: 12);
  static const _connectTimeout = Duration(seconds: 8);
  static const _settingsSchemaVersion = 2;
  // Use native Xray TUN for standard Xray profiles by default.
  // Keep the frontend override for support builds.
  static const _defaultSingBoxTunFrontendEnabled = bool.fromEnvironment(
    'NIRAN_SINGBOX_TUN',
    defaultValue: false,
  );

  final WindowsNativeHostApi _host;
  final Directory _dataDirectory;
  final Future<void> Function(int port)? _proxyReadinessProbe;
  final Future<void> Function()? _tunReadinessProbe;
  final Future<void> Function(List<int> ports)? _localPortPreflight;
  final Future<int> Function(WindowsServerRecord server)? _endpointLatencyProbe;
  final Future<int> Function(int httpPort)? _realDelayProbe;
  final RemoteAccessController _remoteAccess;
  final AutoStartController _autoStartController;
  final bool _autoStartCore;
  final Future<void>? _startupReady;
  final bool _singBoxTunFrontendEnabled;
  final _events = StreamController<Map<dynamic, dynamic>>.broadcast(sync: true);
  final _parser = const WindowsSubscriptionParser();
  final _configBuilder = const WindowsXrayConfigBuilder();
  final _singBoxConfigBuilder = const WindowsSingBoxProxyConfigBuilder();
  WindowsProxyCore _activeCore = WindowsProxyCore.xray;
  bool _singBoxProxyMayExist = false;
  final _tunConfigBuilder = const WindowsSingBoxTunConfigBuilder();

  List<WindowsServerRecord> _servers = [];
  WindowsSubscriptionUsage _usage = const WindowsSubscriptionUsage();
  final Set<String> _hiddenIds = {};
  final Map<String, Map<String, String>> _profileOverrides = {};
  Future<void> _stateProtectionWrites = Future<void>.value();
  final Map<bool, List<String>> _iranCidrsCache = {};
  List<String> _manualOrderIds = [];
  final List<Map<String, Object?>> _logs = [];
  final Map<String, int> _recentCoreLogs = {};
  Map<String, Object?> _settings = _defaultSettings();
  Map<String, Object?> _buildConfig = {};
  String? _selectedId;
  int _lastUpdated = 0;
  int _openCount = 0;
  int _pingGeneration = 0;
  Completer<void> _pingCancellation = Completer<void>();
  int _nextPingGeneration() {
    for (final session in _customProbeSessions) {
      unawaited(session.stop().catchError((Object _) {}));
    }
    if (!_pingCancellation.isCompleted) _pingCancellation.complete();
    _pingCancellation = Completer<void>();
    return ++_pingGeneration;
  }

  Future<void>? _activePingOperation;
  final _manualPings = <String, Future<void>>{};
  final _manualResultsDuringBatch = <String>{};
  String _coreVersion = 'Unavailable';
  String? _coreVersionMismatch;
  String _singBoxVersion = 'Unavailable';
  String? _singBoxVersionMismatch;
  String _appVersion = _appVersionFallback;
  String? _subscriptionError;
  Map<String, Object?> _connection = _disconnectedConnection();
  Timer? _monitor;
  Timer? _subscriptionTimer;
  Timer? _settingsDebounce;
  Completer<Map<dynamic, dynamic>>? _pendingSettings;
  final _pendingSettingsValues = <String, Object?>{};
  StreamSubscription<String>? _traySubscription;
  bool _initialized = false;
  bool _transitioning = false;
  bool _expectXray = false;
  bool _expectTunFrontend = false;
  bool _tunFrontendMayExist = false;
  bool _pollingXray = false;
  Future<Map<dynamic, dynamic>>? _subscriptionRefresh;
  Future<void>? _startupCompletion;
  Future<void>? _coreCheck;
  HttpClient? _publicIpClient;
  final Stopwatch _manualIpClock = Stopwatch()..start();
  int? _lastManualIpMs;
  late final WindowsTrafficLedger _trafficLedger;
  late final WindowsTrafficMonitor _trafficMonitor;
  late final TrafficCounterQuery? _injectedTrafficQuery;
  HttpClient? _trafficClient;
  Timer? _trafficMidnightTimer;
  int? _trafficMetricsPort;
  Future<void> _subscriptionCacheWrites = Future<void>.value();
  final Map<String, Future<void>> _jsonWrites = {};
  Future<void> _serverMutations = Future<void>.value();

  Future<T> _withConnectionMutation<T>(Future<T> Function() operation) {
    // Reject at admission, not after a queued transition has already finished.
    if (_transitioning ||
        _connectionRequestPending ||
        _disconnectRequest != null) {
      return Future<T>.error(_platformError('busy', 'Connection is busy'));
    }
    _connectionRequestPending = true;
    return _withServerMutation(operation).whenComplete(() {
      _connectionRequestPending = false;
    });
  }

  Future<T> _withServerMutation<T>(Future<T> Function() operation) {
    final request = _serverMutations.then((_) => operation());
    // Failed operations remain visible to their callers, without poisoning
    // subsequent server mutations. Network fetches stay outside this queue.
    _serverMutations = request.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return request;
  }

  @override
  Stream<Map<dynamic, dynamic>> get events => _events.stream;

  File get _stateFile => File('${_dataDirectory.path}\\state.json');
  File get _subscriptionFile =>
      File('${_dataDirectory.path}\\subscription-cache.json');
  File get _xrayConfigFile => File('${_dataDirectory.path}\\xray\\config.json');

  File get _tunConfigFile => File('${_dataDirectory.path}\\sing-box\\tun.json');
  List<String> get _protectedCorePaths {
    final executableDirectory = File(Platform.resolvedExecutable).parent.path;
    return [
      '$executableDirectory\\xray\\xray.exe',
      '$executableDirectory\\sing-box\\sing-box.exe',
    ];
  }

  @override
  Future<Map<dynamic, dynamic>> initialize() async {
    if (_initialized) return _bootstrap();
    StartupTrace.mark(StartupPhase.settingsStarted);
    if (_traySubscription?.isPaused == true) _traySubscription?.resume();
    await _dataDirectory.create(recursive: true);
    await Future.wait([
      _recoverAtomicFile(_stateFile),
      _recoverAtomicFile(_subscriptionFile),
    ]);
    final recoveredFuture = _host.recoverSystemProxy().catchError((
      Object error,
    ) {
      _log('warning', 'Windows proxy recovery check failed');
      return false;
    });
    await Future.wait([
      _loadState(),
      _loadSubscriptionCache(),
      _trafficLedger.load(),
      (() async {
        if (await _xrayConfigFile.exists()) await _xrayConfigFile.delete();
        if (await _tunConfigFile.exists()) await _tunConfigFile.delete();
      })(),
    ]);
    StartupTrace.mark(StartupPhase.settingsFilesLoaded);
    // State and cache load in parallel. Apply persisted edits only after both
    // complete, including recovery from a cache write followed by state failure.
    await _loadLocalAether();
    _servers = _servers.map(_applyProfileOverride).toList(growable: false);
    _buildConfig = Map<String, Object?>.from(await _host.getBuildConfig());
    _appVersion = '${_buildConfig['appVersion'] ?? _appVersionFallback}';
    _settings = {
      ..._settings,
      'telegramUrlConfigured': _telegramUrl.isNotEmpty,
      'telegramContact': '${_buildConfig['telegramContact'] ?? ''}',
    };
    _settings['connectionMode'] = 'proxy';
    _settings['enableLocalDns'] = true;
    _settings['enableFakeDns'] = false;
    final recovered = await recoveredFuture;
    await _syncSystemProxyState(emit: false);
    StartupTrace.mark(StartupPhase.settingsProxyReady);
    if (recovered) {
      _log('warning', 'Recovered Windows proxy settings after an unclean exit');
    }
    _openCount++;
    _ensureSelection();
    await _persistState();
    _initialized = true;
    StartupTrace.mark(StartupPhase.settingsReady);
    _scheduleTrafficMidnight();
    _startupCompletion ??= _completeStartup();
    return _bootstrap();
  }

  Future<void> _completeStartup() async {
    // A hidden window may stop producing raster timings. Core startup still
    // needs to run even if the user switches away before Home is drawn.
    final ready = _startupReady;
    if (ready != null) {
      await ready.timeout(const Duration(seconds: 3), onTimeout: () {});
    }
    _scheduleSubscriptionUpdates();
    StartupTrace.mark(StartupPhase.accessRefreshStarted);
    try {
      await _remoteAccess.requireAllowed();
    } on Object catch (error) {
      if (await _enforceAccessGate(error)) return;
      _log(
        'warning',
        'Startup access check unavailable; cached access retained',
      );
    }
    StartupTrace.mark(StartupPhase.accessRefreshFinished);
    try {
      await _ensureCoreCompatibility();
      if (_coreVersionMismatch != null) return;
      _ensureSelection();
      final selected = _server(_selectedId ?? '');
      if (_autoStartCore &&
          selected != null &&
          _connection['state'] == 'disconnected') {
        try {
          await _startConnection(selected);
        } on Object {
          // Home exposes Core startup errors and a retry action.
        }
      }
    } on Object catch (error) {
      _log('warning', 'Background startup task failed: ${_safeError(error)}');
    }
  }

  @override
  Future<Map<dynamic, dynamic>> refreshSubscription() {
    final active = _subscriptionRefresh;
    if (active != null) return active;
    late final Future<Map<dynamic, dynamic>> request;
    request = _refreshSubscription(emit: true).whenComplete(() {
      if (identical(_subscriptionRefresh, request)) _subscriptionRefresh = null;
    });
    _subscriptionRefresh = request;
    return request;
  }

  @override
  Future<void> checkAccessPolicy() async {
    try {
      await _remoteAccess.requireAllowed();
      clearDeviceAccessBlocked();
    } on Object catch (error) {
      await _enforceAccessGate(error);
      rethrow;
    }
  }

  Future<Map<dynamic, dynamic>> _refreshSubscription({
    required bool emit,
  }) async {
    try {
      final remote = await _remoteAccess.fetchSubscription();
      if (remote.bytes.length > _maxSubscriptionBytes) {
        throw const HttpException('Subscription response is too large');
      }
      final result = _parser.parseDetailed(utf8.decode(remote.bytes));
      if (result.records.isEmpty) {
        throw const FormatException(
          'Subscription contains no supported servers',
        );
      }
      return await _withServerMutation(
        () => _commitSubscription(remote, result, emit: emit),
      );
    } on Object catch (error) {
      await _enforceAccessGate(error);
      _subscriptionError = _subscriptionUserError(error);
      _log(
        'warning',
        'Subscription update failed: ${AccessFailure.from(error).kind}',
      );
      if (emit) _emit('subscriptionError', _subscriptionError);
      rethrow;
    }
  }

  Future<Map<dynamic, dynamic>> _commitSubscription(
    RemoteSubscription remote,
    WindowsSubscriptionParseResult result, {
    required bool emit,
  }) async {
    result.requireCompleteCustomProfiles();
    if (result.records.any(
      (s) => _localAetherIds.contains(s.id) || s.id.startsWith('custom_local_'),
    )) {
      throw const FormatException(
        'Subscription profile collides with a local identity',
      );
    }
    final previouslySelected = _server(_selectedId ?? '');
    // Capture only after the awaited fetch/parse. A failed network request
    // must not undo a reorder or selection made while it was pending.
    final before = (
      servers: _servers,
      order: _manualOrderIds,
      selected: _selectedId,
      usage: _usage,
      updated: _lastUpdated,
      hidden: Set<String>.of(_hiddenIds),
      overrides: {
        for (final entry in _profileOverrides.entries)
          entry.key: Map<String, String>.of(entry.value),
      },
    );
    void rollback() {
      _servers = before.servers;
      _manualOrderIds = before.order;
      _selectedId = before.selected;
      _usage = before.usage;
      _lastUpdated = before.updated;
      _hiddenIds
        ..clear()
        ..addAll(before.hidden);
      _profileOverrides
        ..clear()
        ..addAll(before.overrides);
    }

    var cacheCommitted = false;
    try {
      // An explicit successful refresh restores authoritative source order.
      // Keep saved/manual order on restart and on a failed refresh only.
      // The subscription is authoritative for every field, not just fp.
      // Rollback restores the complete override snapshot if commit fails.
      _profileOverrides.clear();
      result.requireCompleteCustomProfiles();
      _servers = [
        ...result.records,
        ...before.servers.where((s) => _localAetherIds.contains(s.id)),
      ];
      _manualOrderIds = [];
      if (previouslySelected != null &&
          !_servers.any((server) => server.id == _selectedId)) {
        final matches = _servers.where(
          (server) =>
              server.protocol.toLowerCase() ==
                  previouslySelected.protocol.toLowerCase() &&
              server.address.toLowerCase() ==
                  previouslySelected.address.toLowerCase() &&
              server.port == previouslySelected.port &&
              server.credential == previouslySelected.credential,
        );
        if (matches.length == 1) _selectedId = matches.single.id;
      }
      _usage = WindowsSubscriptionUsage.fromHeader(remote.usageHeader);
      _lastUpdated = DateTime.now().millisecondsSinceEpoch;
      _hiddenIds.removeWhere((id) => !_localAetherIds.contains(id));
      _subscriptionError = null;
      _ensureSelection();
      await _persistSubscriptionCache();
      cacheCommitted = true;
      await _persistState();
      _log(
        'info',
        'Subscription replaced authoritatively: ${_servers.length} supported, '
            '${result.failedEntries} malformed, ${result.unsupportedEntries} unsupported',
      );
      final data = <String, Object?>{
        'servers': _safeServers(),
        'usage': _usage.toMap(),
        'lastUpdated': _lastUpdated,
        'deletedServerCount': _deletedCount,
      };
      if (emit) _emit('subscription', data);
      return data;
    } on Object {
      // Do not expose source-order replacement when local persistence failed.
      // Publication/events happen only after both writes completed.
      rollback();
      if (cacheCommitted) {
        try {
          await _persistSubscriptionCache();
        } on Object {
          _log(
            'warning',
            'Could not restore stored subscription after failed settings commit',
          );
        }
      }
      rethrow;
    }
  }

  @override
  Future<List<dynamic>> selectServer(String id) =>
      _withConnectionMutation(() => _selectServer(id));

  Future<List<dynamic>> _selectServer(String id) async {
    if (_transitioning) {
      throw _platformError(
        'busy',
        'A connection transition is already in progress',
      );
    }
    final server = _server(id);
    if (server == null) throw _platformError('not_found', 'Server not found');
    final switching = _connection['state'] == 'connected' && _selectedId != id;
    if (switching) _preflightCoreProfile(server, _settings);
    final previousSelection = _selectedId;
    _selectedId = id;
    try {
      await _persistState();
    } on Object {
      _selectedId = previousSelection;
      rethrow;
    }
    _emitTraffic();
    final optimistic = _safeServers();
    _emit('servers', optimistic);
    _log('info', switching ? 'Server switch requested' : 'Server selected');
    if (switching) {
      try {
        await _restartWith(server, switching: true);
      } catch (_) {
        if (_connection['serverId'] != server.id &&
            const {
              'connected',
              'disconnected',
            }.contains(_connection['state'])) {
          _selectedId = previousSelection;
          await _persistState();
          _emit('servers', _safeServers());
        }
        rethrow;
      }
    } else if (_connection['state'] != 'connected') {
      try {
        await _startConnection(server);
      } on Object catch (error, stack) {
        Error.throwWithStackTrace(
          SavedSelectionConnectionFailure(_safeServers(), error),
          stack,
        );
      }
    }
    final servers = _safeServers();
    _emit('servers', servers);
    if (switching) _log('info', 'Server switched');
    return servers;
  }

  @override
  Future<List<dynamic>> reorderServers(List<String> ids) =>
      _withServerMutation(() => _reorderServers(ids));

  Future<List<dynamic>> _reorderServers(List<String> ids) async {
    final visible = _visibleServers;
    final visibleIds = visible.map((server) => server.id).toSet();
    if (ids.length != visible.length ||
        ids.toSet().length != ids.length ||
        !ids.toSet().containsAll(visibleIds)) {
      throw _platformError('invalid_order', 'Server order is invalid');
    }
    final localPositions = ids
        .map((id) => _localAetherIds.contains(id))
        .toList();
    final firstLocal = localPositions.indexOf(true);
    if (firstLocal >= 0 && localPositions.skip(firstLocal).contains(false)) {
      throw _platformError(
        'invalid_order',
        'Aether profiles must remain in their section',
      );
    }
    final byId = {for (final server in _servers) server.id: server};
    final hidden = _servers.where((server) => _hiddenIds.contains(server.id));
    final previous = _servers;
    final reordered = [for (final id in ids) byId[id]!, ...hidden];
    final previousLocal = previous
        .where((s) => _localAetherIds.contains(s.id))
        .toList();
    final reorderedLocal = reordered
        .where((s) => _localAetherIds.contains(s.id))
        .toList();
    _servers = reordered;
    if (!Iterable.generate(
      previousLocal.length,
    ).every((index) => previousLocal[index].id == reorderedLocal[index].id)) {
      try {
        await _persistLocalAether();
      } catch (_) {
        _servers = previous;
        rethrow;
      }
    }
    _manualOrderIds = List<String>.of(ids);
    await Future.wait([_persistState(), _persistSubscriptionCache()]);
    final safe = _safeServers();
    _emit('servers', safe);
    return safe;
  }

  @override
  Future<List<dynamic>> updateServerProfile(
    String id,
    Map<String, String> values,
  ) => _withServerMutation(() => _updateServerProfile(id, values));

  Future<List<dynamic>> _updateServerProfile(
    String id,
    Map<String, String> values,
  ) async {
    final index = _servers.indexWhere((server) => server.id == id);
    if (index < 0) throw _platformError('not_found', 'Server not found');
    if (_servers[index].isCustom) {
      throw _platformError(
        'custom_profile',
        'Custom profiles keep their own configuration',
      );
    }
    final finalMask = (values['fm'] ?? '').trim();
    if (finalMask.isNotEmpty) {
      final decoded = jsonDecode(finalMask);
      if (decoded is! Map) {
        throw _platformError(
          'invalid_finalmask',
          'FinalMask must be a JSON object',
        );
      }
    }
    final override = <String, String>{
      ...?_profileOverrides[id],
      for (final key in const [
        'fp',
        'cs',
        'fm',
        'sni',
        'alpn',
        'echConfigList',
        'echOutbound',
      ])
        if (values.containsKey(key))
          key: key == 'echOutbound' && values[key]!.trim().isNotEmpty
              ? values[key]!
              : values[key]!.trim(),
      // Clearing the canonical value must also clear the share-link alias.
      if (values.containsKey('echConfigList')) 'ech': '',
    };
    final parameters = Map<String, String>.from(_servers[index].parameters);
    for (final entry in override.entries) {
      if (entry.value.isEmpty) {
        parameters.remove(entry.key);
      } else {
        parameters[entry.key] = entry.value;
      }
    }
    final updated = _servers[index].copyWithParameters(parameters);
    try {
      WindowsEchOutboundPolicy.validate(updated);
    } on FormatException catch (error) {
      throw _platformError('invalid_ech_outbound', error.message);
    }
    if (_connection['state'] == 'connected' && _connection['serverId'] == id) {
      _preflightCoreProfile(updated, _settings);
    }
    final previousServer = _servers[index];
    final previousOverride = _profileOverrides[id];
    _profileOverrides[id] = override;
    _servers = [..._servers]..[index] = updated;
    try {
      await Future.wait([_persistState(), _persistSubscriptionCache()]);
    } on Object {
      _servers = [..._servers]..[index] = previousServer;
      if (previousOverride == null) {
        _profileOverrides.remove(id);
      } else {
        _profileOverrides[id] = previousOverride;
      }
      try {
        await Future.wait([_persistState(), _persistSubscriptionCache()]);
      } on Object {
        _log('warning', 'Could not restore stored profile after a failed save');
      }
      rethrow;
    }
    if (_connection['state'] == 'connected' && _connection['serverId'] == id) {
      await _restartWith(updated, switching: true);
    }
    _log('info', 'TLS profile settings updated');
    final safe = _safeServers();
    _emit('servers', safe);
    return safe;
  }

  @override
  Future<String> exportServerShareLink(String id) {
    final server = _server(id);
    if (server == null) throw _platformError('not_found', 'Server not found');
    return Future.value(_parser.exportShareLink(server));
  }

  @override
  Future<Map<dynamic, dynamic>> deleteServer(String id) =>
      _withServerMutation(() => _deleteServer(id));

  Future<Map<dynamic, dynamic>> _deleteServer(String id) async {
    if (_server(id) == null) {
      throw _platformError('not_found', 'Server not found');
    }
    if (_connection['serverId'] == id &&
        _connection['state'] != 'disconnected') {
      throw _platformError('busy', 'Disconnect this server before deleting it');
    }
    _hiddenIds.add(id);
    _ensureSelection();
    await _persistState();
    final result = <String, Object?>{
      'servers': _safeServers(),
      'deletedServerCount': _deletedCount,
    };
    _emit('servers', result['servers']);
    _log('info', 'Server hidden locally');
    return result;
  }

  @override
  Future<Map<dynamic, dynamic>> restoreDeletedServers() =>
      _withServerMutation(_restoreDeletedServers);

  Future<Map<dynamic, dynamic>> _restoreDeletedServers() async {
    final restored = _deletedCount;
    _hiddenIds.clear();
    _ensureSelection();
    await _persistState();
    final result = <String, Object?>{
      'servers': _safeServers(),
      'deletedServerCount': 0,
      'restored': restored,
    };
    _emit('servers', result['servers']);
    if (restored > 0) _log('info', 'Deleted servers restored');
    return result;
  }

  @override
  Future<void> connect(String? id) =>
      _withConnectionMutation(() => _connect(id));

  Future<void> _connect(String? id) async {
    if (_transitioning || _connection['state'] == 'connected') {
      throw _platformError(
        'busy',
        'A connection transition is already in progress',
      );
    }
    final server = _server(id ?? _selectedId ?? '');
    if (server == null) {
      throw _platformError('no_server', 'Select a server first');
    }
    if (server.rejectionReason case final reason?) {
      throw _platformError('not_connectable', reason);
    }
    _selectedId = server.id;
    await _startConnection(server);
  }

  Future<void> _startConnection(WindowsServerRecord server) async {
    if (_transitioning) {
      throw _platformError(
        'busy',
        'A connection transition is already in progress',
      );
    }
    final epoch = ++_connectionEpoch;
    final timing = Stopwatch()..start();
    _transitioning = true;
    _setConnection('preparing', server);
    try {
      _setConnection('connecting', server);
      await _startCorePipeline(server, timing);
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
      await _startTraffic(server);
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
      _setConnection('connected', server);
      _log('info', 'Connection timing: ready ${timing.elapsedMilliseconds}ms');
      _log(
        'info',
        _usesSingBoxTun
            ? 'Connected: sing-box TUN -> local Xray SOCKS -> server'
            : _tunEnabled
            ? 'Connected with native Xray TUN'
            : 'Connected with local SOCKS/HTTP proxies',
      );
      _startMonitor();
      unawaited(_updatePublicIp(server));
      if (_proxyReadinessProbe == null) {
        unawaited(_pingConnectedServer(server));
      }
    } on Object catch (error) {
      _expectXray = false;
      await _bestEffortCleanup();
      if (epoch != _connectionEpoch) {
        _setConnection('disconnected', server);
        return;
      }
      if (await _enforceAccessGate(error, cleanup: false)) rethrow;
      _setConnection('error', server, error: _connectionUserError(error));
      _log('error', 'Connection failed: ${_safeError(error)}');
      rethrow;
    } finally {
      _transitioning = false;
    }
  }

  // Choosing a proxy Core alone must never activate TUN.
  void _preflightCoreProfile(
    WindowsServerRecord server,
    Map<String, Object?> settings,
  ) {
    if (server.isCustom) {
      _validateCustomRuntime(server);
      return;
    }
    if (WindowsCoreSelection.forProtocol(settings, server.protocol) !=
        WindowsProxyCore.singBox) {
      return;
    }
    final reason = WindowsCoreSelection.singBoxUnsupportedReason(
      server,
      settings,
    );
    if (reason != null) {
      throw _platformError('unsupported_core_profile', reason);
    }
    _singBoxConfigBuilder.outbound(server, settings);
  }

  bool get _usesSingBoxTun =>
      _tunEnabled &&
      (_singBoxTunFrontendEnabled ||
          _activeCore == WindowsProxyCore.singBox ||
          _activeServer?.isCustom == true);

  Future<void> _startCorePipeline(
    WindowsServerRecord server,
    Stopwatch timing,
  ) async {
    if (server.isCustom) {
      await _startCustomPipeline(server, timing);
      return;
    }
    final epoch = _connectionEpoch;
    void checkCancelled() {
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
    }

    _customTrafficInputs = null;
    _activeCore = WindowsCoreSelection.forProtocol(_settings, server.protocol);
    if (_activeCore == WindowsProxyCore.singBox) {
      final reason = WindowsCoreSelection.singBoxUnsupportedReason(
        server,
        _settings,
      );
      if (reason != null) {
        throw _platformError('unsupported_core_profile', reason);
      }
      if (!_singBoxTunFrontendEnabled) {
        // Version query only; no TUN prerequisites or startup here.
        _singBoxVersion = await _host.getSingBoxVersion();
        final expected = '${_buildConfig['expectedSingBoxVersion'] ?? ''}'
            .trim();
        if (expected.isNotEmpty &&
            _normalizedVersion(expected) !=
                _normalizedVersion(_singBoxVersion)) {
          throw _platformError(
            'core_version_mismatch',
            'Bundled sing-box version mismatch',
          );
        }
      }
    }
    await _ensureCoreCompatibility();
    if (_activeCore == WindowsProxyCore.xray) {
      if (_coreVersionMismatch case final mismatch?) {
        throw _platformError('core_version_mismatch', mismatch);
      }
    }
    if (_usesSingBoxTun || _activeCore == WindowsProxyCore.singBox) {
      if (_singBoxVersionMismatch case final mismatch?) {
        throw _platformError('core_version_mismatch', mismatch);
      }
    }
    if (_tunEnabled) {
      if (_usesSingBoxTun) {
        await _host.validateTunFrontendPrerequisites();
      } else {
        await _host.validateTunPrerequisites();
      }
      await _stopSpeedtestForTunTransition();
    }
    _warnUnsupportedProfileFeatures(server);
    await _assertLocalProxyPortsAvailable();
    final cidrs = await _loadIranCidrs();
    final xraySettings = _usesSingBoxTun
        ? {
            ..._settings,
            'tunEnabled': false,
            'routingMode': 'global',
            'bypassIran': false,
            'customRulesEnabled': false,
            // sing-box exclusively owns TUN DNS interception and routing.
            // Keeping Xray's port-53 dns-out rule here creates a DNS loop when
            // sing-box sends its bootstrap query through the local SOCKS port.
            'enableLocalDns': false,
            'enableFakeDns': false,
            'directDnsEnabled': false,
          }
        : _settings;
    _trafficMetricsPort = _activeCore == WindowsProxyCore.xray
        ? (await _reserveTestPorts(1)).single
        : null;
    final config = _activeCore == WindowsProxyCore.singBox
        ? _singBoxConfigBuilder.build(
            server: server,
            settings: xraySettings,
            iranCidrs: cidrs,
          )
        : _configBuilder.build(
            server: server,
            settings: xraySettings,
            iranCidrs: cidrs,
            trafficMetricsPort: _trafficMetricsPort,
          );
    await _xrayConfigFile.parent.create(recursive: true);
    await _xrayConfigFile.writeAsString(config, flush: true);
    if (_usesSingBoxTun) {
      var endpointAddresses = <InternetAddress>[];
      if (InternetAddress.tryParse(server.address) == null) {
        try {
          endpointAddresses = await InternetAddress.lookup(
            server.address,
          ).timeout(const Duration(seconds: 2));
        } on SocketException {
          _log(
            'warning',
            'Could not resolve the proxy endpoint before TUN startup',
          );
        } on TimeoutException {
          _log(
            'warning',
            'Proxy endpoint resolution timed out before TUN startup',
          );
        }
      }
      checkCancelled();
      final tunConfig = _tunConfigBuilder.build(
        proxyServerAddresses: endpointAddresses,
        settings: _settings,
        xraySocksPort: _localSocksPort,
        iranCidrs: cidrs,
        protectedProcessPaths: _protectedCorePaths,
        proxyServerHost: server.address,
      );
      await _tunConfigFile.parent.create(recursive: true);
      await _tunConfigFile.writeAsString(tunConfig, flush: true);
    }

    checkCancelled();
    final coreLabel = _activeCore == WindowsProxyCore.singBox
        ? 'sing-box'
        : 'Xray';
    _log('info', 'Connection timing: $coreLabel startup requested');
    StartupTrace.mark(StartupPhase.coreStartRequested);
    if (_activeCore == WindowsProxyCore.singBox) {
      _singBoxProxyMayExist = true;
      await _host.startSingBox(_xrayConfigFile.path);
    } else {
      await _host.startXray(
        _xrayConfigFile.path,
        tunMode: _tunEnabled && !_usesSingBoxTun,
      );
    }
    checkCancelled();
    _expectXray = true;
    StartupTrace.mark(StartupPhase.coreStartFinished);
    _log(
      'info',
      'Connection timing: $coreLabel started ${timing.elapsedMilliseconds}ms',
    );
    final proxyWait = Stopwatch()..start();
    if (_usesSingBoxTun) {
      await Future.wait([
        _awaitProxyPort(_localSocksPort),
        _awaitProxyPort(_localHttpPort),
      ]);
    } else {
      await _awaitProxyPort(_localHttpPort);
    }
    _log(
      'info',
      'Connection timing: proxy ready ${proxyWait.elapsedMilliseconds}ms '
          '(total ${timing.elapsedMilliseconds}ms)',
    );
    await _deleteRuntimeConfig(_xrayConfigFile);
    if (_usesSingBoxTun) {
      final tunWait = Stopwatch()..start();
      _log('info', 'Connection timing: sing-box TUN startup requested');
      _tunFrontendMayExist = true;
      await _host.startTunFrontend(_tunConfigFile.path);
      _expectTunFrontend = true;
      await _awaitTunReady();
      _log(
        'info',
        'Connection timing: TUN ready ${tunWait.elapsedMilliseconds}ms '
            '(total ${timing.elapsedMilliseconds}ms)',
      );
      await _deleteRuntimeConfig(_tunConfigFile);
    } else if (_tunEnabled) {
      final tunWait = Stopwatch()..start();
      await _awaitTunReady(nativeXray: true, checkCancelled: checkCancelled);
      checkCancelled();
      _log(
        'info',
        'Connection timing: native Xray TUN ready ${tunWait.elapsedMilliseconds}ms '
            '(total ${timing.elapsedMilliseconds}ms)',
      );
    }
    await _applySavedSystemProxy();
  }

  Future<void> _deleteRuntimeConfig(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on Object {
      _log('warning', 'Could not remove a temporary Core configuration');
    }
  }

  String _normalizedVersion(String value) =>
      value.trim().toLowerCase().replaceFirst(RegExp(r'^v'), '');

  Future<void> _ensureCoreCompatibility() => _coreCheck ??=
      _checkCoreCompatibility().catchError((Object error, StackTrace stack) {
        // Keep successful checks cached, but allow a retry after a failed probe.
        _coreCheck = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<void> _checkCoreCompatibility() async {
    _coreVersion = await _host.getXrayVersion();
    _emit('coreVersion', _coreVersion);
    final expected = '${_buildConfig['expectedCoreVersion'] ?? ''}'.trim();
    if (expected.isNotEmpty &&
        _normalizedVersion(_coreVersion) != _normalizedVersion(expected)) {
      _coreVersionMismatch =
          'Bundled Xray Core $_coreVersion does not match expected $expected';
      _log('error', _coreVersionMismatch!);
    } else {
      _coreVersionMismatch = null;
    }
    if (_singBoxTunFrontendEnabled) {
      _singBoxVersion = await _host.getSingBoxVersion();
      final expectedSingBox = '${_buildConfig['expectedSingBoxVersion'] ?? ''}'
          .trim();
      if (expectedSingBox.isNotEmpty &&
          _normalizedVersion(_singBoxVersion) !=
              _normalizedVersion(expectedSingBox)) {
        _singBoxVersionMismatch =
            'Bundled sing-box $_singBoxVersion does not match expected '
            '$expectedSingBox';
        _log('error', _singBoxVersionMismatch!);
        return;
      }
      _singBoxVersionMismatch = null;
    }
    _log(
      'info',
      _singBoxTunFrontendEnabled
          ? 'Runtime Cores verified: Xray $_coreVersion, '
                'sing-box $_singBoxVersion'
          : 'Runtime Core verified: Xray $_coreVersion; staged sing-box TUN '
                'frontend is disabled',
    );
  }

  @override
  Future<void> disconnect() {
    final active = _disconnectRequest;
    if (active != null) return active;
    late final Future<void> request;
    request = _disconnectOnce().whenComplete(() {
      if (identical(_disconnectRequest, request)) _disconnectRequest = null;
    });
    _disconnectRequest = request;
    return request;
  }

  Future<void> _disconnectOnce() async {
    if (_transitioning) {
      // Bypass the server-mutation queue to interrupt the operation owning it.
      _connectionEpoch++;
      _setConnection('stopping', _activeServer);
      _expectXray = false;
      _expectTunFrontend = false;
      _monitor?.cancel();
      _publicIpClient?.close(force: true);
      _publicIpClient = null;
      try {
        await _stopCorePipeline();
        _connection = _disconnectedConnection();
        _emit('connectionState', _connection);
      } on Object catch (error) {
        _setConnection(
          'error',
          _activeServer,
          error: 'Disconnect cleanup failed: ${_safeError(error)}',
        );
        rethrow;
      }
      return;
    }
    _connectionEpoch++;
    _transitioning = true;
    _setConnection('stopping', _activeServer);
    _expectXray = false;
    _expectTunFrontend = false;
    _monitor?.cancel();
    _publicIpClient?.close(force: true);
    _publicIpClient = null;
    _nextPingGeneration();
    _resetTestingPings();
    try {
      await _stopCorePipeline();
      _connection = _disconnectedConnection();
      _emit('connectionState', _connection);
      _log('info', 'Disconnected; Core/TUN stopped and proxy restored');
    } on Object catch (error) {
      _setConnection(
        'error',
        _activeServer,
        error: 'Disconnect cleanup failed: ${_safeError(error)}',
      );
      rethrow;
    } finally {
      _transitioning = false;
    }
  }

  @override
  Future<void> clearSystemProxy() => _withServerMutation(() async {
    await _host.clearSystemProxy();
    _settings['systemProxyEnabled'] = false;
    await _syncSystemProxyState(emit: false);
    await _persistState();
    _emit('settings', _settings);
    _log('info', 'Windows System Proxy was cleared');
    await _modeFeedback('System Proxy', false);
  });

  @override
  Future<void> setSystemProxy() => _withServerMutation(() async {
    if (_connection['state'] != 'connected') {
      throw _platformError('not_connected', 'Connect niraN Core first');
    }
    await _awaitProxyPort(_localHttpPort);
    await _host.enableSystemProxy(_localHttpPort);
    _settings['systemProxyEnabled'] = true;
    await _syncSystemProxyState(emit: false);
    await _persistState();
    _emit('settings', _settings);
    _log('info', 'Windows System Proxy was set to niraN');
    await _modeFeedback('System Proxy', true);
  });

  @override
  Future<void> restartService() => _withConnectionMutation(_restartService);

  Future<void> _restartService() async {
    final server = _activeServer;
    if (_connection['state'] != 'connected' || server == null) {
      throw _platformError('not_connected', 'niraN is not connected');
    }
    await _restartWith(server, switching: false);
  }

  Future<void> _restartWith(
    WindowsServerRecord server, {
    required bool switching,
  }) async {
    if (_transitioning) throw _platformError('busy', 'Connection is busy');
    _preflightCoreProfile(server, _settings);
    final epoch = ++_connectionEpoch;
    _transitioning = true;
    _validatingCustomCore = server.isCustom;
    try {
      if (server.customProfile?.kind == 'aether') {
        await _newAetherSession().verifyRuntime();
      }
      if (server.customProfile?.kind == 'json') {
        await _preflightCustomNative(server);
      }
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
    } catch (_) {
      _transitioning = false;
      rethrow;
    } finally {
      _validatingCustomCore = false;
    }

    _setConnection(switching ? 'switching' : 'restarting', server);
    try {
      _publicIpClient?.close(force: true);
      _publicIpClient = null;
      _expectXray = false;
      _expectTunFrontend = false;
      _monitor?.cancel();
      _nextPingGeneration();
      _resetTestingPings();
      await _stopCorePipeline();
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
      final timing = Stopwatch()..start();
      await _startCorePipeline(server, timing);
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
      await _startTraffic(server);
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
      _setConnection('connected', server);
      _startMonitor();
      _log(
        'info',
        switching ? 'Connection switched server' : 'Connection restarted',
      );
      unawaited(_updatePublicIp(server));
      if (_proxyReadinessProbe == null) {
        unawaited(_pingConnectedServer(server));
      }
    } on Object catch (error) {
      _expectXray = false;
      await _bestEffortCleanup();
      if (epoch != _connectionEpoch) {
        _setConnection('disconnected', server);
        return;
      }
      if (await _enforceAccessGate(error, cleanup: false)) rethrow;
      _setConnection('error', server, error: _connectionUserError(error));
      rethrow;
    } finally {
      _transitioning = false;
    }
  }

  void _warnUnsupportedProfileFeatures(WindowsServerRecord server) {
    if (_activeCore != WindowsProxyCore.xray) return;
    if (_queryEnabled(server.parameters['allowInsecure']) ||
        _queryEnabled(server.parameters['insecure']) ||
        _queryEnabled(server.parameters['allow_insecure'])) {
      _log(
        'warning',
        'allowInsecure is preserved for share export but Xray '
            'does not support it; certificate verification remains enabled',
      );
    }
  }

  @override
  Future<void> pingServer(String id) => _manualPings.putIfAbsent(id, () async {
    if (_activePingOperation != null) _manualResultsDuringBatch.add(id);
    try {
      await _pingServerOnce(id);
      await _persistPingResults();
    } finally {
      _manualPings.remove(id);
    }
  });

  Future<void> _pingServerOnce(String id) async {
    final server = _server(id);
    if (server == null) throw _platformError('not_found', 'Server not found');
    final generation = _pingGeneration;
    if (_tunEnabled && _connection['state'] == 'connected') {
      await _runTunSafeLatencyBatch([server], generation, manual: true);
    } else {
      await _runRealDelayBatch([server], generation, manual: true);
    }
  }

  @override
  Future<int> tcpPingServer(String id) async {
    final server = _server(id);
    if (server == null) throw _platformError('not_found', 'Server not found');
    final injected = _endpointLatencyProbe;
    if (injected != null) {
      try {
        return await injected(
          server,
        ).timeout(const Duration(seconds: 5), onTimeout: () => -1);
      } on Object {
        return -1;
      }
    }
    return (() async {
      try {
        final addresses = await InternetAddress.lookup(
          server.address,
        ).timeout(const Duration(seconds: 3));
        if (addresses.isEmpty) return -1;
        final watch = Stopwatch()..start();
        final socket = await Socket.connect(
          addresses.first,
          server.port,
          timeout: const Duration(seconds: 4),
        );
        watch.stop();
        socket.destroy();
        return max(1, watch.elapsedMilliseconds);
      } on Object {
        return -1;
      }
    }()).timeout(const Duration(seconds: 5), onTimeout: () => -1);
  }

  @override
  Future<void> pingAll() => _runExclusivePing(() async {
    _manualResultsDuringBatch
      ..clear()
      ..addAll(_manualPings.keys);
    await _pingAllOnce();
  });

  bool _canPublishPing(WindowsServerRecord server, bool manual) =>
      manual || !_manualResultsDuringBatch.contains(server.id);

  Future<void> _pingAllOnce() async {
    final generation = _pingGeneration;
    final visible = _visibleServers;
    final candidates = [
      ...visible.where((s) => s.customProfile?.kind != 'aether'),
      ...visible.where((s) => s.customProfile?.kind == 'aether'),
    ];
    // One bounded isolated Core owns the listeners; request workers refill
    // independently instead of waiting for a whole group of slow probes.
    const batchSize = 256;
    for (final server in candidates) {
      if (!_canPublishPing(server, false)) continue;
      server
        ..pingMs = null
        ..pingStatus = 'testing';
      _emitPing(server);
    }
    if (_tunEnabled && _connection['state'] == 'connected') {
      for (
        var offset = 0;
        offset < candidates.length && generation == _pingGeneration;
        offset += batchSize
      ) {
        await _runTunSafeLatencyBatch(
          candidates.skip(offset).take(batchSize).toList(growable: false),
          generation,
        );
      }
      if (generation == _pingGeneration) _emit('pingCompleted', true);
      return;
    }
    for (
      var offset = 0;
      offset < candidates.length && generation == _pingGeneration;
      offset += batchSize
    ) {
      await _runRealDelayBatch(
        candidates.skip(offset).take(batchSize).toList(growable: false),
        generation,
      );
    }
    if (generation == _pingGeneration) _emit('pingCompleted', true);
  }

  Future<void> _runTunSafeLatencyBatch(
    List<WindowsServerRecord> servers,
    int generation, {
    bool manual = false,
  }) async {
    final expired = <int>{};
    for (final server in servers) {
      if (!_canPublishPing(server, manual)) continue;
      server
        ..pingMs = null
        ..pingStatus = 'testing';
      _emitPing(server);
    }
    await _runLatencyWorkers(
      servers.length,
      generation,
      (index) async {
        final server = servers[index];
        if (!_canPublishPing(server, manual)) return;
        final activeId = _connection['serverId']?.toString();
        final delay = server.id == activeId
            ? server.customProfile?.kind == 'aether'
                  ? await _measureActiveAetherDelay(server)
                  : await _measureRealDelay(_localHttpPort, trace: true)
            : server.isCustom
            ? await _measureCustomLatency(server, generation)
            : await tcpPingServer(server.id);
        if (generation != _pingGeneration ||
            expired.contains(index) ||
            !_canPublishPing(server, manual)) {
          return;
        }
        server
          ..pingMs = delay > 0 ? delay : null
          ..pingStatus = windowsDelayStatus(delay);
        _emitPing(server);
      },
      onTimeout: (index) {
        expired.add(index);
        final server = servers[index];
        if (generation != _pingGeneration || !_canPublishPing(server, manual)) {
          return;
        }
        server
          ..pingMs = null
          ..pingStatus = 'timeout';
        _emitPing(server);
      },
    );
  }

  Future<void> _runLatencyWorkers(
    int length,
    int generation,
    Future<void> Function(int index) run, {
    void Function(int)? onTimeout,
    int? maxWorkers,
  }) async {
    var next = 0;
    final cancelled = _pingCancellation.future;
    final concurrency =
        maxWorkers ?? _integerSetting('realPingConcurrency', 16).clamp(1, 32);
    await Future.wait([
      for (var worker = 0; worker < min(length, concurrency); worker++)
        () async {
          while (next < length && generation == _pingGeneration) {
            final index = next++;
            await Future.any<void>([
              run(index).timeout(
                _realDelayOperationTimeout,
                onTimeout: () => onTimeout?.call(index),
              ),
              cancelled,
            ]);
          }
        }(),
    ]);
  }

  Future<void> _runRealDelayBatch(
    List<WindowsServerRecord> servers,
    int generation, {
    bool manual = false,
  }) async {
    servers = servers.where((s) => _canPublishPing(s, manual)).toList();
    final custom = servers.where((s) => s.isCustom).toList();
    servers = servers.where((s) => !s.isCustom).toList();
    for (final core in WindowsProxyCore.values) {
      if (generation != _pingGeneration) return;
      final records = servers
          .where(
            (s) =>
                WindowsCoreSelection.forProtocol(_settings, s.protocol) == core,
          )
          .toList();
      final compatible = <WindowsServerRecord>[];
      for (final server in records) {
        try {
          if (core == WindowsProxyCore.singBox) {
            _singBoxConfigBuilder.outbound(
              _applyProfileOverride(server),
              _settings,
            );
          }
          compatible.add(server);
        } on Object {
          server
            ..pingMs = null
            ..pingStatus = 'failed';
          _emitPing(server);
        }
      }
      if (compatible.isNotEmpty) {
        await _runRealDelayCoreBatch(
          compatible,
          generation,
          core,
          manual: manual,
        );
      }
    }
    for (final server in custom) {
      if (generation != _pingGeneration) return;
      await _runCustomLatency(server, generation, manual: manual);
    }
  }

  Future<void> _runRealDelayCoreBatch(
    List<WindowsServerRecord> servers,
    int generation,
    WindowsProxyCore core, {
    required bool manual,
    int? recoveryWorkerBudget,
  }) async {
    if (generation != _pingGeneration) return;
    servers = servers
        .where((server) => _canPublishPing(server, manual))
        .toList();
    if (servers.isEmpty) return;

    void publish(int index, int? delay, String status) {
      final server = servers[index];
      if (generation != _pingGeneration || !_canPublishPing(server, manual)) {
        return;
      }
      server
        ..pingMs = delay
        ..pingStatus = status;
      _emitPing(server);
    }

    Directory? directory;
    String? startedConfig;
    var splitBatch = false;
    final expired = <int>{};
    for (var index = 0; index < servers.length; index++) {
      publish(index, null, 'testing');
    }
    try {
      final httpPorts = await _reserveTestPorts(servers.length);
      final records = servers.map(_applyProfileOverride).toList();
      final config = core == WindowsProxyCore.singBox
          ? _singBoxConfigBuilder.buildSpeedtest(
              servers: records,
              settings: _settings,

              httpPorts: httpPorts,
            )
          : _configBuilder.buildSpeedtest(
              servers: records,
              settings: _settings,

              httpPorts: httpPorts,
            );
      final parent = await Directory(
        '${_dataDirectory.path}/probes',
      ).create(recursive: true);
      directory = await parent.createTemp('latency-');
      final file = File('${directory.path}/config.json');
      await file.writeAsString(config, flush: true);
      if (generation != _pingGeneration) return;
      startedConfig = file.path;
      if (core == WindowsProxyCore.singBox) {
        await _host.startSpeedtestSingBox(file.path);
      } else {
        await _host.startSpeedtestXray(file.path);
      }
      await _runLatencyWorkers(
        servers.length,
        generation,
        (index) async {
          if (!_canPublishPing(servers[index], manual)) return;
          try {
            await _awaitProxyPort(
              httpPorts[index],
            ).timeout(const Duration(seconds: 4));
            if (expired.contains(index) || generation != _pingGeneration) {
              return;
            }
            final delay = await _measureRealDelay(
              httpPorts[index],
              cancelled: _pingCancellation.future,
            );
            if (!expired.contains(index)) {
              publish(
                index,
                delay > 0 ? delay : null,
                windowsDelayStatus(delay),
              );
            }
          } on TimeoutException {
            if (!expired.contains(index)) publish(index, null, 'timeout');
          } on Object {
            if (!expired.contains(index)) publish(index, null, 'failed');
          }
        },
        maxWorkers: recoveryWorkerBudget,
        onTimeout: (index) {
          expired.add(index);
          publish(index, null, 'timeout');
        },
      );
    } on Object catch (error) {
      if (generation != _pingGeneration) return;
      final invalidConfig =
          error is FormatException ||
          error is PlatformException &&
              error.code == 'xray_speedtest_start' &&
              (error.message ?? '').toLowerCase().contains(
                'exited during startup',
              );
      splitBatch = invalidConfig && servers.length > 1;
      _log('warning', 'Real-delay core startup failed: ${_safeError(error)}');
      if (!splitBatch) {
        for (var index = 0; index < servers.length; index++) {
          publish(index, null, 'failed');
        }
      }
    } finally {
      if (startedConfig != null) {
        try {
          await _host
              .stopSpeedtestXray(configPath: startedConfig)
              .timeout(const Duration(seconds: 2));
        } on Object {
          _log('warning', 'Latency core cleanup did not finish');
        }
      }
      try {
        await directory?.delete(recursive: true);
      } on Object {
        _log('warning', 'Latency config cleanup did not finish');
      }
    }
    if (splitBatch && generation == _pingGeneration) {
      final middle = servers.length ~/ 2;
      final first = servers.sublist(0, middle);
      final second = servers.sublist(middle);
      Future<void> retry(List<WindowsServerRecord> part, int budget) =>
          _runRealDelayCoreBatch(
            part,
            generation,
            core,
            manual: manual,
            recoveryWorkerBudget: budget,
          );
      final budget =
          recoveryWorkerBudget ??
          _integerSetting('realPingConcurrency', 16).clamp(1, 32);
      // Split the existing worker budget, and keep deeper recovery serial.
      if (recoveryWorkerBudget == null && budget > 1) {
        final half = budget ~/ 2;
        await Future.wait([retry(first, half), retry(second, budget - half)]);
      } else {
        await retry(first, budget);
        await retry(second, budget);
      }
    }
  }

  Future<int> _measureRealDelay(
    int httpPort, {
    bool trace = false,
    Duration? timeoutOverride,
    bool exactSuccess = false,
    Future<void>? cancelled,
  }) async {
    final injected = _realDelayProbe;
    if (injected != null) return injected(httpPort);
    final target = Uri.tryParse('${_settings['realDelayUrl'] ?? ''}');
    if (target == null || !const {'http', 'https'}.contains(target.scheme)) {
      return -1;
    }
    final configured = _integerSetting('realDelayTimeoutSeconds', 8);
    final timeout = Duration(seconds: configured.clamp(3, 15));
    return measureWindowsRealDelay(
      target: target,
      proxyPort: httpPort,
      timeout: timeoutOverride ?? timeout,
      exactSuccess: exactSuccess,
      cancelled: cancelled,
      trace: trace
          ? (phase, elapsedMs, detail) {
              _log('info', 'Latency timing: $phase ${elapsedMs}ms $detail');
            }
          : null,
    );
  }

  Duration get _realDelayOperationTimeout {
    final configured = _integerSetting('realDelayTimeoutSeconds', 8);
    // Listener startup is measured separately and gets a small bounded grace
    // period instead of racing the HTTP probe's own deadline.
    return Duration(seconds: configured.clamp(3, 15) + 2);
  }

  Future<List<int>> _reserveTestPorts(int count) async {
    final sockets = <ServerSocket>[];
    try {
      for (var index = 0; index < count; index++) {
        sockets.add(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
      }
      return sockets.map((socket) => socket.port).toList(growable: false);
    } finally {
      await Future.wait(sockets.map((socket) => socket.close()));
    }
  }

  void _emitPing(WindowsServerRecord server) => _emit('serverPing', {
    'id': server.id,
    'ping': server.pingMs,
    'status': server.pingStatus,
  });

  @override
  Future<void> cancelPing() async {
    _nextPingGeneration();
    unawaited(_host.stopSpeedtestXray());
    _resetTestingPings();
    _emit('pingCancelled', true);
  }

  Future<void> _stopSpeedtestForTunTransition() async {
    _nextPingGeneration();
    _resetTestingPings();
    try {
      await _host.stopSpeedtestXray().timeout(const Duration(seconds: 1));
    } on Object {
      // Native ownership prevents an orphan speed-test process.
    }
  }

  void _resetTestingPings() {
    for (final server in _servers.where(
      (item) => item.pingStatus == 'testing',
    )) {
      server.pingStatus = 'idle';
      _emitPing(server);
    }
  }

  Future<void> _pingConnectedServer(WindowsServerRecord server) async {
    if (server.customProfile?.kind == 'aether') {
      await _pingAetherWhenReady(server);
    } else {
      await _pingConnectedServerOnce(server);
      await _persistPingResults();
    }
  }

  Future<void> _pingAetherWhenReady(WindowsServerRecord server) async {
    final epoch = _connectionEpoch;
    final generation = _pingGeneration;
    bool isCurrent() =>
        generation == _pingGeneration &&
        _activePingOperation == null &&
        _isActiveAetherPath(server, epoch);

    try {
      final delay = await measureWindowsAetherWhenReady(
        probe: (timeout) => _measureActiveAetherDelay(server, timeout: timeout),
        isCurrent: isCurrent,
        cancelled: _pingCancellation.future,
      );
      if (!isCurrent()) return;
      server
        ..pingMs = delay > 0 ? delay : null
        ..pingStatus = windowsDelayStatus(delay);
      _emitPing(server);
    } on Object {
      if (!isCurrent()) return;
      server
        ..pingMs = null
        ..pingStatus = 'timeout';
      _emitPing(server);
    }
  }

  Future<void> _pingConnectedServerOnce(WindowsServerRecord server) async {
    if (server.pingStatus == 'testing' || _manualPings.containsKey(server.id)) {
      return;
    }
    final generation = _pingGeneration;
    server
      ..pingMs = null
      ..pingStatus = 'testing';
    _emitPing(server);
    try {
      final cancelled = _pingCancellation.future;
      Future<int> probe() =>
          _measureRealDelay(_localHttpPort, trace: true, cancelled: cancelled);
      final delay = _tunEnabled
          ? await measureWindowsTunStartupDelay(
              probe: probe,
              isCurrent: () => generation == _pingGeneration,
              cancelled: cancelled,
            )
          : await probe();
      if (generation != _pingGeneration ||
          _manualPings.containsKey(server.id) ||
          _activePingOperation != null) {
        return;
      }
      server
        ..pingMs = delay > 0 ? delay : null
        ..pingStatus = windowsDelayStatus(delay);
      _emitPing(server);
    } on Object {
      if (generation != _pingGeneration) return;
      server
        ..pingMs = null
        ..pingStatus = 'timeout';
      _emitPing(server);
    }
  }

  Future<void> _persistPingResults() async {
    try {
      await _persistSubscriptionCache();
    } on Object {
      _log('warning', 'Latency results could not be saved');
    }
  }

  Future<void> _runExclusivePing(Future<void> Function() operation) {
    final active = _activePingOperation;
    if (active != null) {
      _log('debug', 'Ignored a duplicate latency request');
      return active;
    }
    late final Future<void> request;
    request = Future<void>.sync(operation).whenComplete(() async {
      await _persistPingResults();
      if (identical(_activePingOperation, request)) {
        _activePingOperation = null;
        _manualResultsDuringBatch.clear();
      }
    });
    _activePingOperation = request;
    return request;
  }

  @override
  Future<Map<dynamic, dynamic>> updateSettings(Map<String, Object?> values) {
    final editsNetwork = values.keys.any(_restartSettingKeys.contains);
    if (!editsNetwork ||
        (_pendingSettings == null &&
            !_transitioning &&
            _connection['state'] != 'connected')) {
      final snapshot = Map<String, Object?>.of(values);
      return _withServerMutation(() => _updateSettings(snapshot));
    }

    final earlierCore = _pendingSettingsValues['coreByProtocol'];
    final incomingCore = values['coreByProtocol'];
    _pendingSettingsValues.addAll(values);
    if (earlierCore is Map && incomingCore is Map) {
      _pendingSettingsValues['coreByProtocol'] = {
        ...earlierCore,
        ...incomingCore,
      };
    }
    final batch = _pendingSettings ??= Completer<Map<dynamic, dynamic>>();
    _settingsDebounce?.cancel();
    _settingsDebounce = Timer(const Duration(milliseconds: 450), () {
      final changes = Map<String, Object?>.of(_pendingSettingsValues);
      _pendingSettingsValues.clear();
      _pendingSettings = null;
      _settingsDebounce = null;
      batch.complete(_withServerMutation(() => _updateSettings(changes)));
    });
    return batch.future;
  }

  Future<Map<dynamic, dynamic>> _updateSettings(
    Map<String, Object?> values,
  ) async {
    final previous = Map<String, Object?>.from(_settings);
    final updated = Map<String, Object?>.from(_settings);
    if (values.containsKey('coreByProtocol')) {
      try {
        updated['coreByProtocol'] = {
          ...(_settings['coreByProtocol'] as Map? ?? {}),
          ...WindowsCoreSelection.validateMapping(values['coreByProtocol']),
        };
      } on FormatException {
        throw _platformError('invalid_settings', 'Invalid core selection');
      }
    }
    if (values.containsKey('routingMode')) {
      updated['bypassIran'] = values['routingMode'] == 'bypassIran';
      updated['customRulesEnabled'] = values['routingMode'] == 'custom';
    }
    const stringKeys = {
      'routingMode',
      'customDomains',
      'customIps',
      'remoteDns',
      'directDnsAddress',
      'vpnDns',
      'vpnInterfaceAddress',
      'vpnInterfaceIpv6Address',
      'domainStrategy',
      'dnsQueryStrategy',
      'directTargetStrategy',
      'proxyTargetStrategy',
      'proxyDialStrategy',
      'themeMode',
      'accentColor',
      'darkStyle',
      'language',
      'ipCheckUrl',
      'realDelayUrl',
      'localListenAddress',
      'sniffingType',
      'xrayLogLevel',
      'fragmentPackets',
      'fragmentLength',
      'fragmentInterval',
      'fragmentMaxSplit',
      'domesticDns',
      'defaultFingerprint',
      'defaultUserAgent',
      'muxQuicHandling',
      'homeUsageSide',
      'homeControlOrder',
      'homeLayout',
      'navigationPosition',
      'localBypassMode',
      'soundStyle',
    };
    const booleanKeys = {
      'bypassIran',
      'customRulesEnabled',
      'enableLocalDns',
      'enableFakeDns',
      'directDnsEnabled',
      'dnsParallelQuery',
      'dnsServeStale',
      'happyEyeballs',
      'sniffingEnabled',
      'routeOnly',
      'blockQuic',
      'muxEnabled',
      'enableIpv6',
      'preferIpv6',
      'autoUpdate',
      'performanceMode',
      'sidebarRight',
      'soundEffects',
      'performanceModePrompted',
      'showRecentLogsOnHome',
      'subscriptionServersCollapsed',
      'aetherServersCollapsed',
      'systemProxyEnabled',
      'tunEnabled',
      'enableUdp',
      'allowLanConnections',
      'fragmentEnabled',
      'startWithWindows',
    };
    for (final entry in values.entries) {
      if (stringKeys.contains(entry.key)) {
        updated[entry.key] = '${entry.value ?? ''}'.trim();
      } else if (booleanKeys.contains(entry.key) && entry.value is bool) {
        updated[entry.key] = entry.value;
      }
    }
    updated['connectionMode'] = 'proxy';
    _validateSettingChoice(updated, 'localBypassMode', const {
      'auto',
      'bypass',
      'proxy',
    });
    if (values.containsKey('navigationPosition')) {
      _validateSettingChoice(updated, 'navigationPosition', const {
        'left',
        'right',
        'bottom',
      });
    }
    _validateSettingChoice(updated, 'routingMode', const {
      'global',
      'bypassIran',
      'custom',
    });
    _validateSettingChoice(updated, 'domainStrategy', const {
      'AsIs',
      'IPIfNonMatch',
      'IPOnDemand',
    });
    _validateSettingChoice(updated, 'dnsQueryStrategy', const {
      'Auto',
      'UseIP',
      'UseIPv4',
      'UseIPv6',
      'UseSystem',
    });
    const outboundStrategies = {
      'AsIs',
      'UseIP',
      'UseIPv4',
      'UseIPv6',
      'UseIPv4v6',
      'UseIPv6v4',
    };
    _validateSettingChoice(updated, 'directTargetStrategy', outboundStrategies);
    _validateSettingChoice(updated, 'proxyTargetStrategy', outboundStrategies);
    _validateSettingChoice(updated, 'proxyDialStrategy', {
      'Auto',
      ...outboundStrategies,
    });
    _validateSettingChoice(updated, 'themeMode', const {
      'system',
      'light',
      'dark',
    });
    _validateSettingChoice(updated, 'language', const {'en', 'fa'});
    _validateSettingChoice(updated, 'accentColor', const {
      'purple',
      'blue',
      'teal',
      'green',
      'orange',
      'rose',
    });
    _validateSettingChoice(updated, 'darkStyle', const {
      'midnight',
      'graphite',
      'oled',
    });
    _validateSettingChoice(updated, 'xrayLogLevel', const {
      'debug',
      'info',
      'warning',
      'error',
      'none',
    });
    _validateSettingChoice(updated, 'sniffingType', const {
      'http,tls',
      'http,tls,quic',
    });
    _validateSettingChoice(updated, 'muxQuicHandling', const {
      'reject',
      'allow',
      'skip',
    });
    _validateSettingChoice(updated, 'defaultFingerprint', const {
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
    });
    final listenAddress = '${updated['localListenAddress'] ?? ''}'.trim();
    if (InternetAddress.tryParse(listenAddress) == null) {
      throw _platformError(
        'invalid_settings',
        'Local listen address is invalid',
      );
    }
    final fragmentPackets = '${updated['fragmentPackets'] ?? ''}'.trim();
    final fragmentLength = '${updated['fragmentLength'] ?? ''}'.trim();
    final fragmentInterval = '${updated['fragmentInterval'] ?? ''}'.trim();
    final fragmentMaxSplit = '${updated['fragmentMaxSplit'] ?? ''}'.trim();
    if (!(fragmentPackets == 'tlshello' ||
            _validIntegerRange(fragmentPackets, minimum: 1)) ||
        !_validIntegerRange(fragmentLength, minimum: 1) ||
        !_validIntegerRange(fragmentInterval, minimum: 0) ||
        !_validIntegerRange(fragmentMaxSplit, minimum: 0, allowSingle: true)) {
      throw _platformError(
        'invalid_settings',
        'Xray fragment values are invalid',
      );
    }
    final socksPort = values['localSocksPort'];
    if (socksPort != null) {
      final port = socksPort is num ? socksPort.toInt() : -1;
      if (port < 1024 || port > 65535) {
        throw _platformError('invalid_settings', 'Local SOCKS port is invalid');
      }
      updated['localSocksPort'] = port;
    }
    final httpPort = values['localHttpPort'];
    if (httpPort != null) {
      final port = httpPort is num ? httpPort.toInt() : -1;
      if (port < 1024 || port > 65535) {
        throw _platformError('invalid_settings', 'Local HTTP port is invalid');
      }
      updated['localHttpPort'] = port;
    }
    if (updated['localSocksPort'] == updated['localHttpPort']) {
      throw _platformError(
        'invalid_settings',
        'Local SOCKS and HTTP ports must be different',
      );
    }
    final mtu = values['vpnMtu'];
    if (mtu != null) {
      final value = mtu is num ? mtu.toInt() : -1;
      if (value < 1280 || value > 9000) {
        throw _platformError('invalid_settings', 'TUN MTU is invalid');
      }
      updated['vpnMtu'] = value;
    }
    final concurrency = values['realPingConcurrency'];
    if (concurrency != null) {
      final value = concurrency is num ? concurrency.toInt() : -1;
      if (!const {4, 8, 16, 32}.contains(value)) {
        throw _platformError('invalid_settings', 'Ping concurrency is invalid');
      }
      updated['realPingConcurrency'] = value;
    }
    final muxConcurrency = values['muxConcurrency'];
    if (muxConcurrency != null) {
      final value = muxConcurrency is num ? muxConcurrency.toInt() : -1;
      if (!const {1, 4, 8, 16, 32}.contains(value)) {
        throw _platformError('invalid_settings', 'Mux concurrency is invalid');
      }
      updated['muxConcurrency'] = value;
    }
    final muxXudpConcurrency = values['muxXudpConcurrency'];
    if (muxXudpConcurrency != null) {
      final value = muxXudpConcurrency is num ? muxXudpConcurrency.toInt() : -1;
      if (value < 1 || value > 1024) {
        throw _platformError(
          'invalid_settings',
          'Mux XUDP concurrency is invalid',
        );
      }
      updated['muxXudpConcurrency'] = value;
    }
    final delayTimeout = values['realDelayTimeoutSeconds'];
    if (delayTimeout != null) {
      final value = delayTimeout is num ? delayTimeout.toInt() : -1;
      if (value < 3 || value > 30) {
        throw _platformError(
          'invalid_settings',
          'Real-delay timeout is invalid',
        );
      }
      updated['realDelayTimeoutSeconds'] = value;
    }
    final interval = values['updateIntervalHours'];
    if (interval != null) {
      final value = interval is num ? interval.toInt() : -1;
      if (!const {6, 12, 24}.contains(value)) {
        throw _platformError('invalid_settings', 'Update interval is invalid');
      }
      updated['updateIntervalHours'] = value;
    }
    final ipCheckValue = '${updated['ipCheckUrl']}'.trim();
    final ipCheck = Uri.tryParse(ipCheckValue);
    if (ipCheckValue.isNotEmpty &&
        (ipCheck == null ||
            ipCheck.scheme != 'https' ||
            ipCheck.host.isEmpty)) {
      throw _platformError('invalid_settings', 'Public IP provider is invalid');
    }
    final delayUrl = Uri.tryParse('${updated['realDelayUrl'] ?? ''}'.trim());
    if (delayUrl == null ||
        !const {'http', 'https'}.contains(delayUrl.scheme) ||
        delayUrl.host.isEmpty) {
      throw _platformError('invalid_settings', 'Real-delay URL is invalid');
    }
    for (final key in const [
      'remoteDns',
      'vpnDns',
      'domesticDns',
      'directDnsAddress',
    ]) {
      if (!_validDnsResolvers('${updated[key] ?? ''}')) {
        throw _platformError('invalid_settings', '$key value is invalid');
      }
    }
    if (!_validTunAddress(
          '${updated['vpnInterfaceAddress'] ?? ''}',
          type: InternetAddressType.IPv4,
        ) ||
        !_validTunAddress(
          '${updated['vpnInterfaceIpv6Address'] ?? ''}',
          type: InternetAddressType.IPv6,
        )) {
      throw _platformError(
        'invalid_settings',
        'TUN gateway address is invalid',
      );
    }
    final changedNetworkSetting = _restartSettingKeys.any(
      (key) => key == 'coreByProtocol'
          ? !mapEquals(previous[key] as Map?, updated[key] as Map?)
          : previous[key] != updated[key],
    );
    if (!const {'left', 'right'}.contains(updated['homeUsageSide'])) {
      throw _platformError('invalid_settings', 'Home usage side is invalid');
    }
    final homeOrder = '${updated['homeControlOrder']}'.split(',');
    if (homeOrder.length != 3 ||
        homeOrder.toSet().length != 3 ||
        !homeOrder.every(const {'systemProxy', 'clearProxy', 'tun'}.contains)) {
      throw _platformError('invalid_settings', 'Home control order is invalid');
    }
    if (values.containsKey('homeLayout') && values['homeLayout'] is! String) {
      throw _platformError('invalid_settings', 'Home layout is invalid');
    }
    final homeLayout = '${updated['homeLayout'] ?? ''}';
    if (homeLayout.isNotEmpty &&
        HomeLayout.tryDecode(
              homeLayout,
              logsVisible: updated['showRecentLogsOnHome'] != false,
            ) ==
            null) {
      throw _platformError('invalid_settings', 'Home layout is invalid');
    }
    _validateSettingChoice(updated, 'soundStyle', const {
      'notification',
      'classic',
    });
    if (mapEquals(previous, updated)) return previous;
    final enablingTun = updated['tunEnabled'] == true && !_tunEnabled;
    if (changedNetworkSetting && _connection['state'] == 'connected') {
      final server = _activeServer;
      // Reject before persistence/events or stopping a healthy Core.
      if (server != null) _preflightCoreProfile(server, updated);
    }
    if (enablingTun) {
      // Validate before changing state or stopping a healthy Core.
      await _host.validateTunPrerequisites();
    }
    if (values.containsKey('startWithWindows') &&
        previous['startWithWindows'] != updated['startWithWindows']) {
      await _autoStartController.setEnabled(
        updated['startWithWindows'] == true,
      );
    }
    _settings = updated;
    try {
      await _persistState();
    } on Object {
      _settings = {
        ...previous,
        'systemProxyState': _settings['systemProxyState'],
      };
      rethrow;
    }
    _emit('settings', _settings);
    _logSettingChanges(previous, updated, values.keys, changedNetworkSetting);
    _scheduleSubscriptionUpdates();
    if (changedNetworkSetting && _connection['state'] == 'connected') {
      final epoch = _connectionEpoch;
      try {
        await _restartService();
      } on Object {
        _settings = {
          ...previous,
          'systemProxyState': _settings['systemProxyState'],
        };
        await _persistState();
        _emit('settings', _settings);
        // Preserve the previous working connection when a restart failed
        // after Core had already been stopped.
        if (_connectionEpoch <= epoch + 1 &&
            _disconnectRequest == null &&
            _connection['state'] != 'connected' &&
            _activeServer != null) {
          try {
            await _startConnection(_activeServer!);
          } on Object catch (recoveryError) {
            _log(
              'error',
              'Could not restore the previous connection: '
                  '${_safeError(recoveryError)}',
            );
          }
        }
        rethrow;
      }
    }
    // A disconnected toggle only saves a preference; it does not activate TUN.
    if (_connection['state'] == 'connected' &&
        previous['tunEnabled'] != _settings['tunEnabled']) {
      await _modeFeedback('TUN', _settings['tunEnabled'] == true);
    } else if (_connection['state'] == 'connected' &&
        previous['systemProxyEnabled'] != _settings['systemProxyEnabled']) {
      await _modeFeedback(
        'System Proxy',
        _settings['systemProxyEnabled'] == true,
      );
    }
    return _settings;
  }

  Future<void> _modeFeedback(String mode, bool enabled) =>
      _host is! MethodChannelWindowsNativeHost
      ? Future<void>.value()
      : DesktopFeedback.show(
          notification: true,
          sound: _settings['soundEffects'] != false,
          style: _settings['soundStyle'] == 'classic'
              ? 'classic'
              : 'notification',
          message: _settings['language'] == 'fa'
              ? '$mode ${enabled ? 'فعال' : 'غیرفعال'} شد'
              : '$mode ${enabled ? 'enabled' : 'disabled'}',
        );

  @override
  Future<List<dynamic>> getLogs() async {
    await _collectCoreLogs();
    return List<dynamic>.unmodifiable(_logs);
  }

  @override
  Future<void> clearLogs() async {
    _logs.clear();
  }

  @override
  Future<void> openTelegram() async {
    if (_buildConfig.isEmpty) {
      _buildConfig = Map<String, Object?>.from(await _host.getBuildConfig());
    }
    final value = Uri.tryParse(_telegramUrl);
    if (value == null ||
        !const {'https', 'tg'}.contains(value.scheme.toLowerCase())) {
      throw _platformError(
        'not_configured',
        'Telegram channel is not configured',
      );
    }
    await _host.openExternalUrl(value.toString());
  }

  @override
  Future<void> openExternalUrl(String url) async {
    final value = Uri.tryParse(url);
    if (value == null || !isOfficialWindowsProjectUrl(value)) {
      throw _platformError(
        'invalid_url',
        'Only official niraN project and release links are allowed',
      );
    }
    await _host.openExternalUrl(value.toString());
  }

  @override
  Future<void> exitApplication() async {
    await _prepareToExit();
    await _host.exitApplication();
  }

  @override
  Future<void> restartApplication({bool asAdministrator = false}) async {
    final host = _host;
    if (host is! WindowsRestartHostApi) {
      throw UnsupportedError('The Windows host cannot restart this build');
    }
    try {
      await _prepareToExit();
      await (host as WindowsRestartHostApi).restartApplication(
        asAdministrator: asAdministrator,
      );
    } catch (_) {
      // A failed restart leaves a live application. Restore its monitoring,
      // rather than leave a connected UI with permanently stopped counters.
      _scheduleTrafficMidnight();
      final server = _activeServer;
      if (_connection['state'] == 'connected' && server != null) {
        await _startTraffic(server);
      }
      rethrow;
    }
  }

  Future<void> _prepareToExit() async {
    await _persistSubscriptionCache();
    await _trafficMonitor.stop();
    _trafficClient?.close(force: true);
    _trafficMidnightTimer?.cancel();
  }

  @override
  Future<void> recordTelegramDecision(String decision) async {
    if (decision == 'joined') {
      _settings['telegramJoined'] = true;
    }
    await _persistState();
  }

  @override
  Future<void> recordFlutterError(String message) async {
    _log('error', 'Flutter error: ${_truncate(_sanitize(message), 1200)}');
  }

  @override
  Future<void> refreshPublicIp() async {
    final server = _activeServer;
    if (_connection['state'] != 'connected' ||
        server == null ||
        _publicIpClient != null) {
      return;
    }
    final now = _manualIpClock.elapsedMilliseconds;
    if (_lastManualIpMs != null && now - _lastManualIpMs! < 5000) return;
    _lastManualIpMs = now;
    await _updatePublicIp(server);
  }

  Future<void> _updatePublicIp(WindowsServerRecord server) async {
    final endpoint = Uri.tryParse('${_settings['ipCheckUrl']}');
    if (endpoint == null) return;
    final epoch = _connectionEpoch;
    final timing = Stopwatch()..start();
    _publicIpClient?.close(force: true);
    final client = HttpClient()
      ..connectionTimeout = _publicIpTimeout
      ..findProxy = (_) => 'PROXY 127.0.0.1:$_localHttpPort';
    _publicIpClient = client;
    bool isCurrent() =>
        epoch == _connectionEpoch &&
        identical(_publicIpClient, client) &&
        _connection['serverId'] == server.id &&
        _connection['state'] == 'connected';
    try {
      for (var attempt = 0; attempt < 2 && isCurrent(); attempt++) {
        var stage = 'request_start';
        try {
          _log(
            'info',
            'IP timing: attempt ${attempt + 1} started '
                '${timing.elapsedMilliseconds}ms',
          );
          final request = await client
              .getUrl(endpoint)
              .timeout(_publicIpTimeout);
          request.headers.set(HttpHeaders.acceptHeader, 'application/json');
          stage = 'response_headers';
          final response = await request.close().timeout(_publicIpTimeout);
          _log(
            'info',
            'IP timing: headers ${timing.elapsedMilliseconds}ms '
                'status ${response.statusCode}',
          );
          if (response.statusCode < 200 || response.statusCode >= 300) {
            await response.drain<void>().timeout(_publicIpTimeout);
            throw HttpException('IP endpoint returned ${response.statusCode}');
          }
          stage = 'response_body';
          final body = await utf8.decoder
              .bind(response)
              .fold(StringBuffer(), (buffer, chunk) {
                if (buffer.length + chunk.length > 32000) {
                  throw const FormatException(
                    'IP response exceeds the size limit',
                  );
                }
                return buffer..write(chunk);
              })
              .timeout(_publicIpTimeout);
          final text = body.toString().trim();
          final decoded = text.startsWith('{') ? jsonDecode(text) : null;
          final payload = decoded is Map ? decoded : const {};
          final ip =
              (decoded is Map
                      ? (payload['ip'] ?? payload['query'])?.toString() ?? ''
                      : text)
                  .trim();
          if (InternetAddress.tryParse(ip) == null) {
            throw const FormatException('Missing or invalid public IP');
          }
          if (!isCurrent()) return;
          final countryCode =
              [
                    payload['country_code'],
                    payload['countryCode'],
                    payload['country'],
                  ]
                  .whereType<String>()
                  .map((value) => value.trim().toUpperCase())
                  .where((value) => RegExp(r'^[A-Z]{2}$').hasMatch(value))
                  .firstOrNull ??
              '';
          _connection = {
            ..._connection,
            'publicIp': ip,
            'publicCountry': countryCode,
            'publicCity': '${payload['city'] ?? ''}',
            'publicIpChecked': true,
          };
          _emit('connectionState', _connection);
          _log(
            'info',
            'Public IP verified through Xray in '
                '${timing.elapsedMilliseconds}ms',
          );
          return;
        } on Object catch (error) {
          if (!isCurrent()) return;
          _log(
            'warning',
            'IP timing: attempt ${attempt + 1} failed at $stage '
                '(${error.runtimeType})',
          );
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 350));
            continue;
          }
          rethrow;
        }
      }
    } on Object {
      if (isCurrent()) {
        _connection = {..._connection, 'publicIpChecked': true};
        _emit('connectionState', _connection);
        _log('warning', 'Public IP check failed');
      }
    } finally {
      client.close(force: true);
      if (identical(_publicIpClient, client)) _publicIpClient = null;
    }
  }

  void _startMonitor() {
    _monitor?.cancel();
    _monitor = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_pollXray());
    });
  }

  Future<void> _startTraffic(WindowsServerRecord server) async {
    _trafficClient?.close(force: true);
    _trafficClient = null;
    final port = _trafficMetricsPort;
    TrafficCounterQuery? query = _injectedTrafficQuery;
    if (query == null && _activeCore == WindowsProxyCore.xray && port != null) {
      query = () async {
        final client = HttpClient()
          ..connectionTimeout = const Duration(milliseconds: 900)
          ..findProxy = (_) => 'DIRECT';
        _trafficClient = client;
        try {
          return await queryXrayTraffic(
            client,
            port,
            inboundTags: _customTrafficInputs,
          );
        } finally {
          client.close(force: true);
          if (identical(_trafficClient, client)) _trafficClient = null;
        }
      };
    }
    try {
      await _trafficMonitor.start(
        server.id,
        query: query,
        unavailableReason: 'unsupportedCore',
      );
    } on Object {
      _trafficLedger.unavailable('counterUnavailable');
      _emitTraffic();
    }
  }

  void _emitTraffic() => _emit(
    'trafficUpdated',
    _trafficLedger.snapshot(_selectedId, DateTime.now()).toMap(),
  );

  void _scheduleTrafficMidnight() {
    _trafficMidnightTimer?.cancel();
    final now = DateTime.now();
    final midnight = DateTime(now.year, now.month, now.day + 1);
    _trafficMidnightTimer = Timer(midnight.difference(now), () {
      _emitTraffic();
      _scheduleTrafficMidnight();
    });
  }

  Future<void> _pollXray() async {
    if (_pollingXray) return;
    _pollingXray = true;
    try {
      await _collectCoreLogs();
      await _syncSystemProxyState();
      if (!_expectXray || _transitioning) return;
      final status = _activeCore == WindowsProxyCore.singBox
          ? await _host.getSingBoxStatus()
          : await _host.getXrayStatus();
      Map<dynamic, dynamic>? tunStatus;
      if (_expectTunFrontend) {
        tunStatus = await _host.getTunFrontendStatus();
      }
      final xrayRunning =
          status['running'] == true &&
          (_aetherSession == null || _aetherSession!.socksPort != null);
      final tunRunning = !_expectTunFrontend || tunStatus?['running'] == true;
      if (xrayRunning && tunRunning) return;
      _expectXray = false;
      _expectTunFrontend = false;
      _monitor?.cancel();
      Object? cleanupFailure;
      try {
        await _stopCorePipeline(sampleTraffic: false);
      } on Object catch (error) {
        cleanupFailure = error;
      }
      final exitCode = status['exitCode'];
      final tunExitCode = tunStatus?['exitCode'];
      final server = _activeServer;
      final cleanupSuffix = cleanupFailure == null
          ? ''
          : '; cleanup failed: ${_safeError(cleanupFailure)}';
      final failedCore = !xrayRunning
          ? (_activeCore == WindowsProxyCore.singBox ? 'sing-box' : 'Xray')
          : 'sing-box TUN';
      final failedExitCode = !xrayRunning ? exitCode : tunExitCode;
      _setConnection(
        'error',
        server,
        error:
            '$failedCore exited unexpectedly'
            '${failedExitCode == null || failedExitCode == -1 ? '' : ' ($failedExitCode)'}$cleanupSuffix',
      );
      _log(
        'error',
        cleanupFailure == null
            ? '$failedCore crashed; the connection pipeline was stopped'
            : '$failedCore crashed; connection cleanup was incomplete',
      );
    } on Object catch (error) {
      _log('warning', 'Xray monitor failed: ${_safeError(error)}');
    } finally {
      _pollingXray = false;
    }
  }

  Future<void> _collectCoreLogs() async {
    try {
      final xrayLines = _activeCore == WindowsProxyCore.singBox
          ? await _host.drainSingBoxLogs()
          : await _host.drainXrayLogs();
      final tunLines = _usesSingBoxTun
          ? await _host.drainTunFrontendLogs()
          : const <String>[];
      final now = DateTime.now().millisecondsSinceEpoch;
      if (_recentCoreLogs.length > 100) {
        _recentCoreLogs.removeWhere((_, seen) => now - seen > 60000);
      }
      for (final entry in [
        for (final line in xrayLines)
          (_activeCore == WindowsProxyCore.singBox ? 'sing-box' : 'Xray', line),
        for (final line in tunLines) ('sing-box', line),
      ]) {
        final (source, raw) = entry;
        final line = _sanitize(raw.trim());
        if (line.isEmpty) continue;
        final lastSeen = _recentCoreLogs[line];
        if (lastSeen != null && now - lastSeen < 10000) continue;
        _recentCoreLogs[line] = now;
        final lower = line.toLowerCase();
        _log(
          lower.contains('error') || lower.contains('failed')
              ? 'error'
              : lower.contains('warning')
              ? 'warning'
              : 'info',
          '$source: $line',
        );
      }
    } on Object {
      // Logging is best effort and must not affect the connection.
    }
  }

  Future<void> _waitForPort(int port) async {
    final deadline = DateTime.now().add(_connectTimeout);
    Object? lastError;
    while (DateTime.now().isBefore(deadline)) {
      try {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
          timeout: const Duration(milliseconds: 350),
        );
        socket.destroy();
        return;
      } on Object catch (error) {
        lastError = error;
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }
    throw TimeoutException('Xray HTTP proxy did not become ready: $lastError');
  }

  Future<void> _awaitProxyPort(int port) =>
      _proxyReadinessProbe?.call(port) ?? _waitForPort(port);

  Future<void> _stopCorePipeline({bool sampleTraffic = true}) async {
    try {
      await _trafficMonitor.stop(finalSample: sampleTraffic);
    } on Object {
      _log('warning', 'Traffic checkpoint could not be saved');
    } finally {
      _trafficClient?.close(force: true);
      _trafficClient = null;
      _trafficMetricsPort = null;
    }
    _monitor?.cancel();
    _expectXray = false;
    // Preserve frontend ownership until its stop below has run.
    Object? failure;
    try {
      await _aetherSession?.stop();
      _aetherSession = null;
    } on Object catch (error) {
      failure = error;
    }
    _customTrafficInputs = null;
    final shouldStopTunFrontend = _expectTunFrontend || _tunFrontendMayExist;
    _monitor?.cancel();
    _publicIpClient?.close(force: true);
    _publicIpClient = null;
    _nextPingGeneration();
    _resetTestingPings();
    _expectXray = false;
    _expectTunFrontend = false;
    try {
      await _host.disableSystemProxy();
    } on Object catch (error) {
      failure ??= error;
    }
    try {
      await _host.stopSpeedtestXray().timeout(const Duration(seconds: 1));
    } on Object catch (error) {
      failure ??= error;
    }
    // A selected sing-box proxy can also need this frontend. Stop the process
    // that actually started, independent of the legacy frontend feature flag.
    if (shouldStopTunFrontend) {
      try {
        await _host.stopTunFrontend().timeout(const Duration(seconds: 2));
        _tunFrontendMayExist = false;
      } on Object catch (error) {
        failure ??= error;
      }
    }
    try {
      await _host.stopXray().timeout(const Duration(seconds: 2));
    } on Object catch (error) {
      failure ??= error;
    }
    if (_singBoxProxyMayExist) {
      try {
        await _host.stopSingBox().timeout(const Duration(seconds: 2));
        _singBoxProxyMayExist = false;
      } on Object catch (error) {
        failure ??= error;
      }
    }
    await _collectCoreLogs();
    await _syncSystemProxyState();

    if (await _xrayConfigFile.exists()) {
      await _xrayConfigFile.delete();
    }
    if (await _tunConfigFile.exists()) {
      await _tunConfigFile.delete();
    }
    if (failure != null) throw failure;
  }

  Future<void> _bestEffortCleanup() async {
    try {
      await _stopCorePipeline();
    } on Object catch (error) {
      _log('warning', 'Connection cleanup failed: ${_safeError(error)}');
    }
  }

  Future<bool> _enforceAccessGate(Object error, {bool cleanup = true}) async {
    if (error is! DeviceAccessException ||
        !const {
          'blocked_by_administrator',
          'update_required',
        }.contains(error.reason)) {
      return false;
    }
    _expectXray = false;
    _expectTunFrontend = false;
    _monitor?.cancel();
    if (cleanup) await _bestEffortCleanup();
    _connection = _disconnectedConnection();
    _emit('connectionState', _connection);
    final updateRequired = error.reason == 'update_required';
    _emit(updateRequired ? 'updateRequired' : 'accessBlocked', {
      'reason': error.reason,
      'message': error.message,
    });
    _log(
      'warning',
      updateRequired
          ? 'A mandatory update was discovered; Core and proxies stopped'
          : 'Remote access was blocked; Core and proxies stopped',
    );
    return true;
  }

  Future<void> _assertLocalProxyPortsAvailable() async {
    final ports = {_localSocksPort, _localHttpPort};
    if (ports.length != 2) {
      throw _platformError(
        'port_in_use',
        'Local SOCKS and HTTP ports must be different.',
      );
    }
    final injected = _localPortPreflight;
    if (injected != null) {
      await injected(ports.toList(growable: false));
      return;
    }
    final reservations = <ServerSocket>[];
    try {
      for (final port in ports) {
        reservations.add(
          await ServerSocket.bind(
            InternetAddress.loopbackIPv4,
            port,
            shared: false,
          ),
        );
      }
    } on Object {
      throw _platformError(
        'port_in_use',
        'Local proxy port is already in use. '
            'Close v2rayN or change the niraN local port.',
      );
    } finally {
      for (final socket in reservations) {
        await socket.close();
      }
    }
  }

  void _scheduleSubscriptionUpdates() {
    _subscriptionTimer?.cancel();
    if (_settings['autoUpdate'] != true) return;
    final hours = _integerSetting('updateIntervalHours', 12);
    final interval = Duration(hours: hours);
    _subscriptionTimer = Timer.periodic(interval, (_) {
      unawaited(_refreshSubscriptionQuietly());
    });
  }

  Future<void> _refreshSubscriptionQuietly() async {
    try {
      await refreshSubscription();
    } on Object {
      // The UI receives subscriptionError while the cached list remains usable.
    }
  }

  Future<List<String>> _loadIranCidrs() async {
    if (!WindowsRoutingPolicy.bypassIran(_settings)) return const [];
    final includeIpv6 = _settings['enableIpv6'] == true;
    final cached = _iranCidrsCache[includeIpv6];
    if (cached != null) return cached;
    final values = <String>[];
    for (final asset in [
      'assets/routing/iran_ipv4.txt',
      if (includeIpv6) 'assets/routing/iran_ipv6.txt',
    ]) {
      final content = await rootBundle.loadString(asset);
      values.addAll(
        const LineSplitter()
            .convert(content)
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty && !line.startsWith('#')),
      );
    }
    return _iranCidrsCache[includeIpv6] = List.unmodifiable(values);
  }

  void _setConnection(
    String state,
    WindowsServerRecord? server, {
    String? error,
  }) {
    _connection = <String, Object?>{
      'state': state,
      'serverId': server?.id,
      'serverName': server?.name,
      'publicIp': state == 'connected' ? _connection['publicIp'] : null,
      'publicCountry': state == 'connected'
          ? _connection['publicCountry']
          : null,
      'publicCity': state == 'connected' ? _connection['publicCity'] : null,
      'publicIpChecked':
          state == 'connected' && _connection['publicIpChecked'] == true,
      'aetherEndpoint':
          state == 'connected' && server?.customProfile?.kind == 'aether'
          ? _aetherSession?.selectedPath?.endpoint
          : null,
      'aetherInnerEndpoint':
          state == 'connected' && server?.customProfile?.kind == 'aether'
          ? _aetherSession?.selectedPath?.innerEndpoint
          : null,
      'error': error,
    };
    _emit('connectionState', _connection);
  }

  Map<String, Object?> _bootstrap() => {
    'servers': _safeServers(),
    'usage': _usage.toMap(),
    'traffic': _trafficLedger.snapshot(_selectedId, DateTime.now()).toMap(),
    'lastUpdated': _lastUpdated,
    'connection': _connection,
    'settings': _settings,
    'logs': List<Map<String, Object?>>.unmodifiable(_logs),
    'coreVersion': _coreVersion,
    'appVersion': _appVersion,
    'subscriptionConfigured': true,
    'telegramEligible': _telegramEligible,
    'subscriptionError': _subscriptionError,
    'deletedServerCount': _deletedCount,
  };

  Future<void> _loadState() async {
    if (!await _stateFile.exists()) return;
    try {
      final payload = jsonDecode(await _stateFile.readAsString());
      if (payload is! Map) return;
      _selectedId = payload['selectedId']?.toString();
      _hiddenIds
        ..clear()
        ..addAll(
          (payload['hiddenIds'] as List? ?? const []).map((id) => '$id'),
        );
      _manualOrderIds = (payload['manualOrderIds'] as List? ?? const [])
          .map((id) => '$id')
          .where((id) => id.isNotEmpty)
          .toList(growable: false);
      final overrides = payload['profileOverrides'];
      if (overrides is Map) {
        _profileOverrides
          ..clear()
          ..addAll(
            overrides.map(
              (id, value) => MapEntry(
                '$id',
                value is Map
                    ? value.map((key, item) => MapEntry('$key', '$item'))
                    : <String, String>{},
              ),
            ),
          );
      }
      final settings = payload['settings'];
      final protectedOverrides = payload['protectedProfileOverrides'];
      if (protectedOverrides is String && protectedOverrides.isNotEmpty) {
        try {
          final decoded = jsonDecode(
            await _host.unprotectData(protectedOverrides),
          );
          if (decoded is! Map) {
            throw const FormatException('Invalid protected profile envelope');
          }
          for (final entry in decoded.entries) {
            final fields = entry.value;
            if (fields is Map && fields['echOutbound'] is String) {
              (_profileOverrides['${entry.key}'] ??= {})['echOutbound'] =
                  fields['echOutbound'] as String;
            }
          }
        } on Object {
          _log('warning', 'Ignored unreadable encrypted ECH profile settings');
        }
      }
      if (settings is Map) {
        final legacyTun =
            !settings.containsKey('tunEnabled') &&
            settings['connectionMode'] == 'vpn';
        _settings = {
          ..._settings,
          ...settings.map((key, value) => MapEntry('$key', value)),
          if (legacyTun) 'tunEnabled': true,
          if (!settings.containsKey('directDnsEnabled'))
            'directDnsEnabled': false,
          if (!settings.containsKey('directDnsAddress'))
            'directDnsAddress': '178.22.122.100',
          if (!settings.containsKey('fragmentMaxSplit'))
            'fragmentMaxSplit': '0',
          if (!settings.containsKey('vpnInterfaceIpv6Address'))
            'vpnInterfaceIpv6Address': 'fdfe:dcba:9876::1/126',
          if (!settings.containsKey('dnsQueryStrategy'))
            'dnsQueryStrategy': 'Auto',
          if (!settings.containsKey('dnsParallelQuery'))
            'dnsParallelQuery': false,
          if (!settings.containsKey('dnsServeStale')) 'dnsServeStale': false,
          if (!settings.containsKey('directTargetStrategy'))
            'directTargetStrategy': 'AsIs',
          if (!settings.containsKey('proxyTargetStrategy'))
            'proxyTargetStrategy': 'AsIs',
          if (!settings.containsKey('proxyDialStrategy'))
            'proxyDialStrategy': 'Auto',
          if (!settings.containsKey('happyEyeballs')) 'happyEyeballs': false,
          if (!settings.containsKey('blockQuic'))
            'blockQuic': settings['blockQuicForTcpTransports'] == true,
          if (!settings.containsKey('muxEnabled')) 'muxEnabled': false,
          if (!settings.containsKey('muxConcurrency')) 'muxConcurrency': 8,
          if (!settings.containsKey('muxXudpConcurrency'))
            'muxXudpConcurrency': 16,
          if (!settings.containsKey('muxQuicHandling'))
            'muxQuicHandling': 'reject',
        };
      }
      _settings['connectionMode'] = 'proxy';
      final homeLayout = _settings['homeLayout'];
      if (homeLayout is! String ||
          (homeLayout.isNotEmpty &&
              HomeLayout.tryDecode(
                    homeLayout,
                    logsVisible: _settings['showRecentLogsOnHome'] != false,
                  ) ==
                  null)) {
        _settings['homeLayout'] = '';
      }
      if (!const {
        'notification',
        'classic',
      }.contains(_settings['soundStyle'])) {
        _settings['soundStyle'] = 'notification';
      }
      _openCount = (payload['openCount'] as num?)?.toInt() ?? 0;
    } on Object {
      _log('warning', 'Ignored a damaged settings cache');
    }
  }

  Future<void> _loadSubscriptionCache() async {
    if (!await _subscriptionFile.exists()) return;
    try {
      final stored = jsonDecode(await _subscriptionFile.readAsString());
      final protected = stored is Map && stored['format'] == 'dpapi-v1';
      final payload = protected
          ? jsonDecode(await _host.unprotectData('${stored['payload'] ?? ''}'))
          : stored;
      if (payload is! Map) return;
      _servers = (payload['servers'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (item) => WindowsServerRecord.fromJson(
              item.map((key, value) => MapEntry('$key', value)),
            ),
          )
          .toList(growable: false);
      final usage = payload['usage'];
      if (usage is Map) {
        _usage = WindowsSubscriptionUsage.fromJson(
          usage.map((key, value) => MapEntry('$key', value)),
        );
      }
      _lastUpdated = (payload['lastUpdated'] as num?)?.toInt() ?? 0;
      if (!protected) await _persistSubscriptionCache();
    } on Object {
      _servers = [];
      _log('warning', 'Ignored a damaged subscription cache');
    }
  }

  Future<void> _persistState() {
    // Snapshot before awaiting DPAPI; preserve call order even if encryption
    // finishes later. A helper may carry credentials and must not enter the
    // ordinary settings JSON in clear text.
    final helpers = {
      for (final entry in _profileOverrides.entries)
        if ((entry.value['echOutbound'] ?? '').trim().isNotEmpty)
          entry.key: {'echOutbound': entry.value['echOutbound']!},
    };
    final snapshot = <String, Object?>{
      'settingsSchemaVersion': _settingsSchemaVersion,
      'selectedId': _selectedId,
      'hiddenIds': _hiddenIds.toList(growable: false),
      'profileOverrides': {
        for (final entry in _profileOverrides.entries)
          entry.key: {
            for (final field in entry.value.entries)
              if (field.key != 'echOutbound') field.key: field.value,
          },
      },
      'manualOrderIds': List<String>.of(_manualOrderIds),
      'settings': Map<String, Object?>.from(_settings),
      'openCount': _openCount,
    };
    final request = _stateProtectionWrites.catchError((Object _) {}).then((
      _,
    ) async {
      if (helpers.isNotEmpty) {
        snapshot['protectedProfileOverrides'] = await _host.protectData(
          jsonEncode(helpers),
        );
      }
      await _writeJson(_stateFile, snapshot);
    });
    _stateProtectionWrites = request;
    return request;
  }

  Future<void> _persistSubscriptionCache() {
    final plain = jsonEncode({
      'servers': _servers
          .where((server) => !_localAetherIds.contains(server.id))
          .map((server) => server.toPrivateJson())
          .toList(),
      'usage': _usage.toJson(),
      'lastUpdated': _lastUpdated,
    });
    final request = _subscriptionCacheWrites.catchError((Object _) {}).then((
      _,
    ) async {
      final protected = await _host.protectData(plain);
      await _writeJson(_subscriptionFile, {
        'format': 'dpapi-v1',
        'payload': protected,
      });
    });
    _subscriptionCacheWrites = request;
    return request;
  }

  Future<void> _writeJson(File target, Object value) {
    // Reorder, refresh and settings can write the same state concurrently.
    // Capture now, then serialize each file's tmp/bak/rename lifecycle.
    final encoded = jsonEncode(value);
    final previous = _jsonWrites[target.path] ?? Future<void>.value();
    final request = previous
        .catchError((Object _) {})
        .then((_) => _writeJsonOnce(target, encoded));
    _jsonWrites[target.path] = request;
    return request;
  }

  Future<void> _writeJsonOnce(File target, String encoded) async {
    await target.parent.create(recursive: true);
    final temporary = File('${target.path}.tmp');
    final backup = File('${target.path}.bak');
    await temporary.writeAsString(encoded, flush: true);
    if (await backup.exists()) await backup.delete();
    if (await target.exists()) await target.rename(backup.path);
    try {
      await temporary.rename(target.path);
      if (await backup.exists()) await backup.delete();
    } on Object {
      if (!await target.exists() && await backup.exists()) {
        await backup.rename(target.path);
      }
      rethrow;
    }
  }

  Future<void> _recoverAtomicFile(File target) async {
    final backup = File('${target.path}.bak');
    if (!await target.exists() && await backup.exists()) {
      await backup.rename(target.path);
    } else if (await target.exists() && await backup.exists()) {
      await backup.delete();
    }
  }

  void _ensureSelection() {
    if (_selectedId == null || _server(_selectedId!) == null) {
      _selectedId = _visibleServers.firstOrNull?.id;
    }
  }

  WindowsServerRecord? _server(String id) {
    for (final server in _servers) {
      if (server.id == id && !_hiddenIds.contains(id)) return server;
    }
    return null;
  }

  WindowsServerRecord _applyProfileOverride(WindowsServerRecord server) {
    if (server.isCustom) return server;
    final override = _profileOverrides[server.id];
    if (override == null) return server;
    final parameters = Map<String, String>.from(server.parameters);
    for (final entry in override.entries) {
      if (entry.value.isEmpty) {
        parameters.remove(entry.key);
      } else {
        parameters[entry.key] = entry.value;
      }
    }
    return server.copyWithParameters(parameters);
  }

  WindowsServerRecord? get _activeServer {
    final id = _connection['serverId']?.toString() ?? _selectedId;
    return id == null ? null : _server(id);
  }

  List<WindowsServerRecord> get _visibleServers =>
      _servers.where((server) => !_hiddenIds.contains(server.id)).toList();

  List<Map<String, Object?>> _safeServers() => _visibleServers
      .map((server) {
        final options = server.customProfile?.kind == 'aether'
            ? WindowsAetherOptions.parse(server.customProfile!.payload)
            : null;
        final psiphon = options?.toJson()['psiphon'];
        final region = options?.text('psiphonRegion') ?? '';
        return {
          ...server.safeMetadata(_selectedId),
          'origin': _localAetherIds.contains(server.id)
              ? 'local'
              : 'subscription',
          'infoAllowed': !server.isCustom,
          if (options != null) ...{
            'aetherProtocol': psiphon == 'only' ? 'psiphon' : options.protocol,
            'psiphon': psiphon != 'off',
            'psiphonRegion': region,
            'country': psiphon != 'off' ? region : server.country,
          },
        };
      })
      .toList(growable: false);
  int get _deletedCount =>
      _servers.where((server) => _hiddenIds.contains(server.id)).length;

  String get _telegramUrl => '${_buildConfig['telegramUrl'] ?? ''}'.trim();

  bool get _telegramEligible {
    return _telegramUrl.isNotEmpty && _settings['telegramJoined'] != true;
  }

  void _validateSettingChoice(
    Map<String, Object?> values,
    String key,
    Set<String> allowed,
  ) {
    if (!allowed.contains('${values[key]}')) {
      throw _platformError('invalid_settings', '$key value is invalid');
    }
  }

  int _integerSetting(String key, int fallback) =>
      _settings[key] is num ? (_settings[key]! as num).toInt() : fallback;

  Future<void> _awaitTunReady({
    bool nativeXray = false,
    void Function()? checkCancelled,
  }) async {
    final probe = _tunReadinessProbe;
    if (probe != null) return probe();
    if (_proxyReadinessProbe != null) return;
    final configured = '${_settings['vpnInterfaceAddress'] ?? ''}'.trim();
    final address = configured.split('/').first;
    // Wintun can take up to 15 seconds to finish device creation.
    final budget = Duration(seconds: nativeXray ? 18 : 4);
    final elapsed = Stopwatch()..start();
    while (elapsed.elapsed < budget) {
      checkCancelled?.call();
      if (nativeXray) {
        final status = await _host.getXrayStatus().timeout(
          const Duration(seconds: 1),
        );
        checkCancelled?.call();
        if (status['running'] == false) break;
      }
      try {
        final interfaces = await NetworkInterface.list(
          includeLoopback: false,
          type: InternetAddressType.any,
        );
        if (interfaces.any(
          (item) =>
              (!nativeXray && item.name.toLowerCase() == 'niran') ||
              item.addresses.any((candidate) => candidate.address == address),
        )) {
          return;
        }
      } on Object {
        // The next bounded probe may observe the adapter after route setup.
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    checkCancelled?.call();
    if (nativeXray) {
      final logs = await _host.drainXrayLogs().timeout(
        const Duration(seconds: 1),
        onTimeout: () => const [],
      );
      if (logs.any((line) {
        final lower = line.toLowerCase();
        return lower.contains('failed to setup adapter') ||
            lower.contains('timed out waiting for device query');
      })) {
        throw _platformError(
          'tun_adapter',
          'Windows Wintun adapter setup failed before TUN became ready.',
        );
      }
    }
    throw _platformError('tun_startup', 'TUN interface did not become ready');
  }

  bool get _systemProxyEnabled => _settings['systemProxyEnabled'] == true;

  Future<void> _applySavedSystemProxy() async {
    if (_systemProxyEnabled) await _host.enableSystemProxy(_localHttpPort);
    await _syncSystemProxyState();
  }

  bool get _tunEnabled => _settings['tunEnabled'] == true;
  int get _localSocksPort => _integerSetting(
    'localSocksPort',
    WindowsXrayConfigBuilder.defaultSocksPort,
  );
  int get _localHttpPort => _integerSetting(
    'localHttpPort',
    WindowsXrayConfigBuilder.defaultHttpPort,
  );

  void _emit(String type, Object? data) {
    if (!_events.isClosed) _events.add({'type': type, 'data': data});
  }

  void _log(String level, String message) {
    final entry = <String, Object?>{
      'time': DateTime.now().millisecondsSinceEpoch,
      'level': level,
      'message': _truncate(_sanitize(message), 1200),
    };
    _logs.add(entry);
    if (_logs.length > 250) _logs.removeRange(0, _logs.length - 250);
    _emit('logEntry', entry);
  }

  void _logSettingChanges(
    Map<String, Object?> previous,
    Map<String, Object?> updated,
    Iterable<String> requested,
    bool changedNetworkSetting,
  ) {
    final changed = requested
        .where((key) => previous[key] != updated[key])
        .where(
          (key) => !const {
            'customDomains',
            'customIps',
            'remoteDns',
            'domesticDns',
            'vpnDns',
            'defaultUserAgent',
            'ipCheckUrl',
            'realDelayUrl',
          }.contains(key),
        )
        .toList(growable: false);
    if (changed.isNotEmpty) {
      _log('info', 'Settings changed: ${changed.join(', ')}');
    }
    if (changedNetworkSetting && _connection['state'] == 'connected') {
      _log('info', 'Core configuration refresh queued');
    }
  }

  void _handleTrayAction(String action) {
    unawaited(() async {
      try {
        switch (action) {
          case 'setProxy':
            await setSystemProxy();
          case 'clearProxy':
            await clearSystemProxy();
          case 'toggleTun':
            final desired = _pendingSettingsValues['tunEnabled'] as bool?;
            await updateSettings({'tunEnabled': !(desired ?? _tunEnabled)});
        }
      } on Object catch (error) {
        _log('error', 'Tray action failed: ${_safeError(error)}');
      }
    }());
  }

  Future<void> _syncSystemProxyState({bool emit = true}) async {
    try {
      final actual = await _host.getSystemProxyState(_localHttpPort);
      final safe = const {'niran', 'clear', 'other'}.contains(actual)
          ? actual
          : 'other';
      final changed = _settings['systemProxyState'] != safe;
      _settings['systemProxyState'] = safe;
      if (changed && emit) _emit('settings', _settings);
    } on Object catch (error) {
      _settings['systemProxyState'] = 'other';
      _log(
        'warning',
        'Could not read Windows proxy state: ${_safeError(error)}',
      );
      if (emit) _emit('settings', _settings);
    }
  }

  String _sanitize(String input) => input
      .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), 'endpoint')
      .replaceAll(
        RegExp(
          r'(vless|vmess|trojan|ss|socks5?|hy2|hysteria2)://\S+',
          caseSensitive: false,
        ),
        'configuration',
      )
      .replaceAll(RegExp(r'[0-9a-fA-F]{8}-[0-9a-fA-F-]{27,}'), 'identifier')
      .replaceAll(
        RegExp(
          r'(["\x27]?(?:password|credential|uuid|subscription(?:url)?|id)["\x27]?\s*[:=]\s*)[^,\s}\]]+',
          caseSensitive: false,
        ),
        r'$1[redacted]',
      );

  String _safeError(Object error) {
    if (error is PlatformException && error.message != null) {
      return _truncate(_sanitize(error.message!), 240);
    }
    final value = _sanitize('$error');
    return _truncate(value, 240);
  }

  String _connectionUserError(Object error) {
    if (error is PlatformException && error.code == 'port_in_use') {
      return 'A local proxy port is already in use. Check the local ports.';
    }
    if (error is PlatformException && error.code == 'core_version') {
      return 'Could not verify the bundled Core. Try Retry Core.';
    }
    if (error is PlatformException && error.code == 'tun_adapter') {
      return 'Windows could not create the Wintun adapter.';
    }
    final details = _safeError(error).toLowerCase();
    if (_tunEnabled &&
        (details.contains('unable to set route') ||
            details.contains('route setup'))) {
      return 'TUN route setup failed. Run niraN as administrator and check network settings.';
    }
    if (_tunEnabled &&
        (details.contains('tun') || details.contains('wintun'))) {
      return 'TUN could not start. Check administrator permission and TUN settings.';
    }
    if (details.contains('xhttp extra')) {
      return 'XHTTP Extra is invalid. Please check the profile settings.';
    }
    if (details.contains('dns')) {
      return 'The DNS configuration is invalid. Please check DNS settings.';
    }
    if (details.contains('fragment')) {
      return 'The Fragment configuration is invalid. Please check its values.';
    }
    if (details.contains('mtu')) {
      return 'The VPN MTU is invalid. Please check TUN settings.';
    }
    if (error is TimeoutException ||
        details.contains('timeout') ||
        details.contains('timed out')) {
      return 'Connection timed out. Check the server or your network.';
    }
    return 'Could not connect. Check the selected server and settings.';
  }

  String _subscriptionUserError(Object error) {
    final details = _safeError(error).toLowerCase();
    if (error is TimeoutException ||
        details.contains('timeout') ||
        details.contains('timed out')) {
      return 'Subscription update timed out. Check your internet connection and try again.';
    }
    if (error is SocketException ||
        details.contains('failed host lookup') ||
        details.contains('connection refused') ||
        details.contains('network is unreachable')) {
      return 'The subscription server could not be reached. Try another network or turn on a VPN and retry.';
    }
    if (error is FormatException) {
      return 'The subscription response is invalid. Check the link or contact the subscription provider.';
    }
    if (error is DeviceAccessException) {
      return error.reason == 'blocked_by_administrator'
          ? 'This device has been blocked by the administrator.'
          : error.reason == 'update_required'
          ? 'A newer niraN version is required.'
          : 'Device verification failed. Check your connection and retry.';
    }
    return 'Subscription update failed. Check your connection and try again.';
  }

  String _truncate(String value, int limit) =>
      value.length <= limit ? value : value.substring(0, limit);

  bool _validDnsResolvers(String raw) {
    final values = raw
        .split(RegExp(r'[,\n]'))
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty);
    if (values.isEmpty) return false;
    return values.every((value) {
      if (InternetAddress.tryParse(value) != null) return true;
      final uri = Uri.tryParse(value);
      if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) {
        return true;
      }
      return RegExp(
        r'^(?=.{1,253}$)(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$',
      ).hasMatch(value);
    });
  }

  bool _validTunAddress(String raw, {required InternetAddressType type}) {
    final parts = raw.trim().split('/');
    if (parts.length != 2) return false;
    final address = InternetAddress.tryParse(parts.first);
    final prefix = int.tryParse(parts.last);
    if (address == null || address.type != type || prefix == null) return false;
    return type == InternetAddressType.IPv4
        ? prefix >= 16 && prefix <= 30
        : prefix >= 1 && prefix <= 126;
  }

  bool _validIntegerRange(
    String value, {
    required int minimum,
    bool allowSingle = false,
  }) {
    final match = RegExp(
      allowSingle ? r'^(\d+)(?:-(\d+))?$' : r'^(\d+)-(\d+)$',
    ).firstMatch(value);
    if (match == null) return false;
    final from = int.tryParse(match.group(1) ?? '');
    final to = int.tryParse(match.group(2) ?? match.group(1) ?? '');
    return from != null && to != null && from >= minimum && to >= from;
  }

  PlatformException _platformError(String code, String message) =>
      PlatformException(code: code, message: message);

  static Directory _defaultDataDirectory() {
    final root = Platform.environment['LOCALAPPDATA'];
    if (root == null || root.trim().isEmpty) {
      return Directory('${Directory.systemTemp.path}\\niraN');
    }
    return Directory('$root\\niraN');
  }

  static Map<String, Object?> _defaultSettings() => {
    'connectionMode': 'proxy',
    'systemProxyEnabled': false,
    'systemProxyState': 'other',
    'tunEnabled': false,
    'routingMode': 'bypassIran',
    'localBypassMode': 'auto',
    'coreByProtocol': <String, String>{},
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
    'localSocksPort': WindowsXrayConfigBuilder.defaultSocksPort,
    'localHttpPort': WindowsXrayConfigBuilder.defaultHttpPort,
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
    'blockQuic': false,
    'muxEnabled': false,
    'muxConcurrency': 8,
    'muxXudpConcurrency': 16,
    'muxQuicHandling': 'reject',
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
    'darkStyle': 'graphite',
    'sidebarRight': false,
    'soundEffects': true,
    'soundStyle': 'notification',
    'homeLayout': '',
    'language': 'en',
    'performanceMode': false,
    'performanceModePrompted': false,
    'showRecentLogsOnHome': true,
    'subscriptionServersCollapsed': false,
    'aetherServersCollapsed': false,
    'homeUsageSide': 'right',
    'homeControlOrder': 'systemProxy,clearProxy,tun',
    'startWithWindows': false,
    'ipCheckUrl': 'https://api.ip.sb/geoip',
    'telegramUrlConfigured': false,
    'telegramContact': '',
  };

  static Map<String, Object?> _disconnectedConnection() => {
    'state': 'disconnected',
    'serverId': null,
    'serverName': null,
    'publicIp': null,
    'publicCountry': null,
    'publicCity': null,
    'publicIpChecked': false,
    'error': null,
  };

  static bool _queryEnabled(String? value) =>
      const {'1', 'true', 'yes', 'on'}.contains(value?.trim().toLowerCase());

  static const _restartSettingKeys = {
    'localBypassMode',
    'coreByProtocol',
    'systemProxyEnabled',
    'bypassIran',
    'customRulesEnabled',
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
}
