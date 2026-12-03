part of 'windows_platform_backend.dart';

extension _WindowsMulticoreBackend on WindowsPlatformBackend {
  Future<({String kind, String token})?> _readAetherNetwork() async {
    try {
      final state = await readWindowsNetworkState(
        _host,
      ).timeout(const Duration(seconds: 2));
      final kind = state['aetherNetworkKind'];
      final token = state['aetherNetworkToken'];
      if (kind is String &&
          const {'wifi', 'mobile', 'ethernet'}.contains(kind) &&
          token is String &&
          token.isNotEmpty) {
        return (kind: kind, token: token);
      }
    } on Object {
      // A suggestion requires a usable underlying network category.
    }
    return null;
  }

  bool _isActiveAetherPath(WindowsServerRecord server, int epoch) =>
      epoch == _connectionEpoch &&
      _connection['serverId'] == server.id &&
      _connection['state'] == 'connected' &&
      _aetherSession?.socksPort != null;

  Future<void> _recordAetherEndpoint(
    WindowsServerRecord server,
    int epoch,
    WindowsAetherScanResult path,
    Future<({String kind, String token})?> expectedNetwork,
  ) async {
    if (!_isActiveAetherPath(server, epoch)) return;
    try {
      final expected = await expectedNetwork;
      if (expected == null ||
          expected != await _readAetherNetwork() ||
          !_isActiveAetherPath(server, epoch) ||
          !identical(path, _aetherSession?.selectedPath)) {
        return;
      }
      final options = WindowsAetherOptions.parse(server.customProfile!.payload);
      await _aetherEndpointMemory.record(options, expected.kind, path);
    } on Object {
      _log('warning', 'Aether endpoint history could not be updated');
    }
  }

  Future<int> _measureActiveAetherDelay(
    WindowsServerRecord server, {
    Duration? timeout,
  }) async {
    final epoch = _connectionEpoch;
    final generation = _pingGeneration;
    if (!_isActiveAetherPath(server, epoch)) return -1;
    final path = _aetherSession?.selectedPath;
    final target = Uri.tryParse('${_settings['realDelayUrl'] ?? ''}');
    final network = path != null && target?.scheme == 'https'
        ? _readAetherNetwork()
        : null;
    final delay = await _measureRealDelay(
      _localHttpPort,
      trace: true,
      timeoutOverride: timeout,
      exactSuccess: true,
      cancelled: _pingCancellation.future,
    );
    if (generation != _pingGeneration || !_isActiveAetherPath(server, epoch)) {
      return -1;
    }
    if (delay > 0 && path != null && network != null) {
      unawaited(_recordAetherEndpoint(server, epoch, path, network));
    }
    return delay;
  }

  File get _localAetherFile =>
      File('${_dataDirectory.path}/aether-profiles.json');
  String get _aetherExecutable =>
      '${File(Platform.resolvedExecutable).parent.path}/aether/aether.exe';
  WindowsAetherSession _newAetherSession({
    bool probe = false,
    void Function(WindowsAetherScanResult)? onEndpointSelected,
  }) => WindowsAetherSession(
    executablePath: _aetherExecutable,
    onEndpointSelected: onEndpointSelected,
    stateDirectory:
        '${_dataDirectory.path}/aether/${probe ? 'probes' : 'sessions'}',
  );
  WindowsServerRecord _customRecord(WindowsCustomProfile p) =>
      WindowsServerRecord(
        id: 'custom_${p.id}',
        name: p.name,
        country: '',
        protocol: p.engine,
        address: '',
        port: 0,
        credential: '',
        transport: p.kind,
        security: 'custom',
        parameters: const {},
        customProfile: p,
      );
  List<WindowsServerRecord> _builtInAetherProfiles({bool legacy = false}) {
    final options = {
      'protocol': legacy ? 'wg-over-masque' : 'masque',
      'scan': 'balanced',
      'ipFamily': 'v4',
      'carrier': 'h2',
      if (legacy) 'outerEndpoint': '162.159.199.65:443',
      'psiphonMode': 'auto',
      'psiphonRegion': '',
    };
    const codec = WindowsCustomProfileCodec();
    WindowsServerRecord record(
      String id,
      String name,
      Map<String, Object?> values,
    ) => _customRecord(
      codec.fromAetherPayload(jsonEncode(values), id: id, name: name),
    );
    return [
      record('local_builtin_psiphon', 'Aether · Psiphon', {
        ...options,
        'psiphon': 'chain',
      }),
      record('local_builtin_plain', 'Aether', {...options, 'psiphon': 'off'}),
      if (!legacy)
        record('local_builtin_wireguard', 'WireGuard', {
          'protocol': 'wg',
          'carrier': 'udp',
          'psiphon': 'off',
        }),
    ];
  }

  Future<void> _loadLocalAether() async {
    await _recoverAtomicFile(_localAetherFile);
    if (!await _localAetherFile.exists()) {
      if (!await File(_aetherExecutable).exists()) return;
      final defaults = _builtInAetherProfiles();
      _localAetherIds.addAll(defaults.map((s) => s.id));
      _servers = [..._servers, ...defaults];
      try {
        await _persistLocalAether();
      } on Object {
        _servers.removeWhere((s) => _localAetherIds.contains(s.id));
        _localAetherIds.clear();
        _log('warning', 'Default Aether profiles could not be saved');
      }
      return;
    }
    try {
      if (await _localAetherFile.length() > 4 * 1024 * 1024) {
        throw const FormatException('Local Aether store is too large');
      }
      final stored = jsonDecode(await _localAetherFile.readAsString()) as Map;
      final data =
          jsonDecode(await _host.unprotectData(stored['payload'] as String))
              as List;
      final records = data
          .map(
            (v) => _customRecord(
              const WindowsCustomProfileCodec().fromPrivateJson(
                Map<String, dynamic>.from(v as Map),
              ),
            ),
          )
          .toList();
      if (records.map((r) => r.id).toSet().length != records.length ||
          records.any((r) => !r.id.startsWith('custom_local_'))) {
        throw const FormatException('Invalid local profile IDs');
      }
      if (records.any((r) => r.customProfile?.kind != 'aether')) {
        throw const FormatException('Invalid local Aether store');
      }
      _localAetherIds.addAll(records.map((r) => r.id));
      _servers = [
        ..._servers.where((s) => !_localAetherIds.contains(s.id)),
        ...records,
      ];
      if (stored['builtinsRevision'] != 2) {
        final previous = _servers;
        final defaults = _builtInAetherProfiles();
        final legacy = {
          for (final record in _builtInAetherProfiles(legacy: true))
            record.id: record.customProfile!,
        };
        final replacements = {for (final record in defaults) record.id: record};
        final wireguard = defaults.last;
        final addWireguard =
            records.length < 100 && !_localAetherIds.contains(wireguard.id);
        _servers = [
          for (final server in previous)
            if (legacy[server.id] case final original?
                when server.customProfile?.sameContent(original) == true)
              replacements[server.id]!
            else
              server,
          if (addWireguard) wireguard,
        ];
        if (addWireguard) _localAetherIds.add(wireguard.id);
        try {
          await _persistLocalAether();
        } on Object {
          _servers = previous;
          if (addWireguard) _localAetherIds.remove(wireguard.id);
          _localAetherPresetRevision = 1;
          _log('warning', 'Default Aether update could not be saved');
        }
      }
    } on Object {
      _localAetherLoadFailure = true;
      _log(
        'warning',
        'Local Aether profiles could not be loaded; original encrypted file retained',
      );
    }
  }

  Future<void> _persistLocalAether() async {
    if (_localAetherLoadFailure) {
      throw const FileSystemException(
        'Recover the existing local Aether store before saving new profiles',
      );
    }
    final profiles = _servers
        .where((s) => _localAetherIds.contains(s.id))
        .map((s) => s.customProfile!.toPrivateJson())
        .toList();
    await _writeJson(_localAetherFile, {
      'format': 'dpapi-v1',
      'builtinsRevision': _localAetherPresetRevision,
      'payload': await _host.protectData(jsonEncode(profiles)),
    });
  }

  Map<dynamic, dynamic> _readAetherProfile(String id) {
    final p = _server(id)?.customProfile;
    if (p == null || p.kind != 'aether') {
      throw _platformError('invalid_profile', 'Select an Aether profile');
    }
    return {
      'name': p.name,
      'values': WindowsAetherOptions.parse(p.payload).toJson(),
      'origin': _localAetherIds.contains(id) ? 'local' : 'subscription',
      if (_connection['state'] == 'connected' &&
          _connection['serverId'] == id &&
          _aetherSession?.selectedPath != null)
        'activePath': _aetherSession!.selectedPath!.toJson(),
    };
  }

  Future<Map<dynamic, dynamic>> _saveLocalAether(
    String? id,
    String name,
    Map<String, Object?> values,
  ) async {
    if (id != null && !_localAetherIds.contains(id)) {
      throw _platformError(
        'read_only',
        'Copy subscription Aether before editing',
      );
    }
    if (_transitioning) {
      throw _platformError('busy', 'Wait for the current connection operation');
    }
    if (id == null && _localAetherIds.length >= 100) {
      throw _platformError(
        'profile_limit',
        'At most 100 personal Aether profiles are supported',
      );
    }
    final options = WindowsAetherOptions.fromJson(
      Map<String, dynamic>.from(values),
    );
    if (id != null &&
        _connection['serverId'] == id &&
        _connection['state'] == 'connected') {
      await _newAetherSession().verifyRuntime();
    }
    final previous = id == null ? null : _server(id);
    final profile = const WindowsCustomProfileCodec().fromAetherPayload(
      jsonEncode(options.toJson()),
      id:
          previous?.customProfile?.id ??
          'local_${DateTime.now().microsecondsSinceEpoch}',
      name: name,
    );
    final record = _customRecord(profile);
    final oldServers = List<WindowsServerRecord>.from(_servers);
    final oldIds = Set<String>.from(_localAetherIds);
    final changed =
        previous != null && previous.customProfile!.payload != profile.payload;
    _servers = [
      for (final s in _servers) s.id == record.id ? record : s,
      if (previous == null) record,
    ];
    _localAetherIds.add(record.id);
    try {
      await _persistLocalAether();
    } catch (_) {
      _servers = oldServers;
      _localAetherIds
        ..clear()
        ..addAll(oldIds);
      rethrow;
    }
    final result = {'servers': _safeServers(), 'id': record.id};
    _emit('servers', _safeServers());
    if (changed &&
        _connection['serverId'] == record.id &&
        _connection['state'] == 'connected') {
      await _restartWith(record, switching: false);
    }
    return result;
  }

  Future<Map<dynamic, dynamic>> _scanAetherDraft(
    String id,
    Map<String, Object?> values,
  ) async {
    if (_aetherPreparation != null || _transitioning) {
      throw _platformError('busy', 'An Aether operation is already running');
    }
    if (id.isEmpty || id.length > 200) {
      throw const FormatException('Invalid preview identity');
    }
    final options = WindowsAetherOptions.fromJson(
      Map<String, dynamic>.from(values),
    );
    if (options.psiphon == 'only') {
      throw const FormatException('Psiphon-only has no WARP endpoint');
    }
    // Independent private identity: do not lock/copy/replace a live profile key.
    final session = WindowsAetherSession(
      executablePath: _aetherExecutable,
      stateDirectory: '${_dataDirectory.path}/aether/previews',
    );
    _aetherPreparation = session;
    try {
      final result = await session.scan(
        profileId: id,
        options: options,
        rescan: true,
      );
      return {'state': 'prepared', 'scan': result.toJson()};
    } finally {
      try {
        await session.stop();
      } finally {
        if (identical(_aetherPreparation, session)) _aetherPreparation = null;
      }
    }
  }

  Future<Map<dynamic, dynamic>> _prepareLocalAether(
    String id, {
    bool rescan = false,
    bool renew = false,
  }) async {
    if (_aetherPreparation != null || _transitioning) {
      throw _platformError('busy', 'An Aether operation is already running');
    }
    final profile = _server(id)?.customProfile;
    if (profile?.kind != 'aether') {
      throw _platformError('invalid_profile', 'Select an Aether profile');
    }
    if (renew &&
        _connection['serverId'] == id &&
        _connection['state'] == 'connected') {
      throw _platformError(
        'busy',
        'Disconnect this profile before renewing its identity',
      );
    }
    final session = _newAetherSession();
    _aetherPreparation = session;
    try {
      final options = WindowsAetherOptions.parse(profile!.payload);
      if (renew) {
        await session.renewIdentity(profileId: id, options: options);
      } else {
        await session.prepareIdentity(profileId: id, options: options);
        if (options.psiphon == 'only') return {'state': 'prepared'};
        final result = await session.scan(
          profileId: id,
          options: options,
          rescan: rescan,
        );
        return {
          'state': 'prepared',
          'scan': {
            'endpoint': result.endpoint,
            if (result.innerEndpoint != null)
              'innerEndpoint': result.innerEndpoint,
          },
        };
      }
      return {'state': 'prepared'};
    } finally {
      await session.stop();
      if (identical(session, _aetherPreparation)) _aetherPreparation = null;
    }
  }

  Future<void> _preflightCustomNative(WindowsServerRecord server) async {
    final previous = _validatingCustomCore;
    _validatingCustomCore = true;
    try {
      final injected = _customCorePreflight;
      if (injected != null) {
        await injected(server);
        return;
      }
      await preflightWindowsCustomProfile(
        profile: server.customProfile!,
        socksPort: _localSocksPort,
        httpPort: _localHttpPort,
        executableDirectory: File(Platform.resolvedExecutable).parent.path,
        privateDirectory: _dataDirectory.path,
      );
    } finally {
      _validatingCustomCore = previous;
    }
  }

  void _validateCustomRuntime(WindowsServerRecord server) {
    final profile = server.customProfile!;
    if (profile.kind == 'aether') {
      WindowsAetherOptions.parse(profile.payload);
      return;
    }
    const WindowsCustomRuntimeConfig().build(
      profile: profile,
      socksPort: _localSocksPort,
      httpPort: _localHttpPort,
      cacheDirectory: '${_dataDirectory.path}/custom-cache/${server.id}',
    );
  }

  Future<void> _startCustomPipeline(
    WindowsServerRecord server,
    Stopwatch timing,
  ) async {
    final epoch = _connectionEpoch;
    void check() {
      if (epoch != _connectionEpoch) {
        throw _platformError('cancelled', 'Connection cancelled');
      }
    }

    _validateCustomRuntime(server);
    if (server.customProfile?.kind == 'json') {
      await _preflightCustomNative(server);
    }
    await _ensureCoreCompatibility();
    check();
    await _assertLocalProxyPortsAvailable();
    final profile = server.customProfile!;
    _activeCore = profile.engine == 'sing-box'
        ? WindowsProxyCore.singBox
        : WindowsProxyCore.xray;
    final mismatch = _activeCore == WindowsProxyCore.xray
        ? _coreVersionMismatch
        : _singBoxVersionMismatch;
    if (mismatch != null) {
      throw _platformError('core_version_mismatch', mismatch);
    }
    if (_tunEnabled) {
      if (_singBoxVersionMismatch != null) {
        throw _platformError('core_version_mismatch', _singBoxVersionMismatch!);
      }
      await _host.validateTunFrontendPrerequisites();
      await _stopSpeedtestForTunTransition();
    }
    _customTrafficInputs = null;
    _trafficMetricsPort = _activeCore == WindowsProxyCore.xray
        ? (await _reserveTestPorts(1)).single
        : null;
    late String config;
    if (profile.kind == 'aether') {
      final session = _newAetherSession(
        onEndpointSelected: (path) {
          if (epoch != _connectionEpoch ||
              _connection['serverId'] != server.id) {
            return;
          }
          _connection = {
            ..._connection,
            'aetherEndpoint': path.endpoint,
            'aetherInnerEndpoint': path.innerEndpoint,
          };
          _emit('connectionState', _connection);
        },
      );
      _aetherSession = session;
      final upstream = (await _reserveTestPorts(1)).single;
      await session.start(
        profileId: server.id,
        options: WindowsAetherOptions.parse(profile.payload),
        port: upstream,
      );
      check();
      // The ordinary Xray wrapper owns local HTTP/SOCKS, input counters and TUN integration.
      final proxy = WindowsServerRecord(
        id: server.id,
        name: server.name,
        country: '',
        protocol: 'socks',
        address: '127.0.0.1',
        port: session.socksPort!,
        credential: '',
        transport: 'tcp',
        security: 'none',
        parameters: const {},
      );
      config = _configBuilder.build(
        server: proxy,
        settings: {
          ..._settings,
          'tunEnabled': false,
          'routingMode': 'global',
          'bypassIran': false,
          'customRulesEnabled': false,
          'enableLocalDns': false,
          'enableFakeDns': false,
          'directDnsEnabled': false,
        },
        iranCidrs: const [],
        trafficMetricsPort: _trafficMetricsPort,
      );
    } else {
      config = const WindowsCustomRuntimeConfig().build(
        profile: profile,
        socksPort: _localSocksPort,
        httpPort: _localHttpPort,
        metricsPort: _trafficMetricsPort,
        cacheDirectory: '${_dataDirectory.path}/custom-cache/${server.id}',
      );
      if (profile.engine == 'xray') {
        _customTrafficInputs = const WindowsCustomRuntimeConfig()
            .trafficInboundTags(config);
      }
    }
    await _xrayConfigFile.parent.create(recursive: true);
    await _xrayConfigFile.writeAsString(config, flush: true);
    check();
    if (_activeCore == WindowsProxyCore.singBox) {
      _singBoxProxyMayExist = true;
      await _host.startSingBox(_xrayConfigFile.path);
    } else {
      await _host.startXray(_xrayConfigFile.path, tunMode: false);
    }
    check();
    _expectXray = true;
    await Future.wait([
      _awaitProxyPort(_localSocksPort),
      _awaitProxyPort(_localHttpPort),
    ]);
    check();
    await _deleteRuntimeConfig(_xrayConfigFile);
    if (_tunEnabled) {
      final config = const WindowsCustomTunConfigBuilder().build(
        settings: _settings,
        socksPort: _localSocksPort,
        socksUdpSupported: true,
        protectedProcessPaths: [
          ..._protectedCorePaths,
          _aetherExecutable,
          '${File(_aetherExecutable).parent.path}/psiphon-tunnel-core.exe',
        ],
      );
      await _tunConfigFile.parent.create(recursive: true);
      await _tunConfigFile.writeAsString(config, flush: true);
      _tunFrontendMayExist = true;
      await _host.startTunFrontend(_tunConfigFile.path);
      _expectTunFrontend = true;
      await _awaitTunReady();
      check();
      await _deleteRuntimeConfig(_tunConfigFile);
    }
    await _applySavedSystemProxy();
  }

  Future<void> _runCustomLatency(
    WindowsServerRecord server,
    int generation, {
    required bool manual,
  }) async {
    if (!_canPublishPing(server, manual)) return;
    server
      ..pingMs = null
      ..pingStatus = 'testing';
    _emitPing(server);
    final value = await _measureCustomLatency(server, generation);
    if (generation != _pingGeneration || !_canPublishPing(server, manual)) {
      return;
    }
    server
      ..pingMs = value > 0 ? value : null
      ..pingStatus = windowsDelayStatus(value);
    _emitPing(server);
  }

  Future<int> _measureCustomLatency(
    WindowsServerRecord server,
    int generation,
  ) async {
    if (generation != _pingGeneration) return -1;
    Directory? directory;
    WindowsAetherSession? session;
    String? testConfigPath;
    try {
      // Measure the path the user is already connected to. Starting another
      // WARP/Psiphon session here changes the path and may contend for identity.
      if (_connection['state'] == 'connected' &&
          _connection['serverId'] == server.id) {
        return await (server.customProfile?.kind == 'aether'
            ? _measureActiveAetherDelay(server)
            : _measureRealDelay(_localHttpPort, trace: true));
      }
      final ports = await _reserveTestPorts(3);
      final profile = server.customProfile!;
      final parent = await Directory(
        '${_dataDirectory.path}/probes',
      ).create(recursive: true);
      directory = await parent.createTemp('custom-');
      if (generation != _pingGeneration) return -1;
      late String config;
      if (profile.kind == 'aether') {
        session = _newAetherSession(probe: true);
        _customProbeSessions.add(session);
        await session.start(
          profileId: server.id,
          options: WindowsAetherOptions.parse(profile.payload),
          port: ports[2],
        );
        if (generation != _pingGeneration) return -1;
        final proxy = WindowsServerRecord(
          id: server.id,
          name: server.name,
          country: '',
          protocol: 'socks',
          address: '127.0.0.1',
          port: session.socksPort!,
          credential: '',
          transport: 'tcp',
          security: 'none',
          parameters: const {},
        );
        config = _configBuilder.buildSpeedtest(
          servers: [proxy],
          settings: _settings,
          socksPorts: [ports[0]],
          httpPorts: [ports[1]],
        );
      } else {
        config = const WindowsCustomRuntimeConfig().build(
          profile: profile,
          socksPort: ports[0],
          httpPort: ports[1],
          cacheDirectory: directory.path,
        );
      }
      final file = File('${directory.path}/config.json');
      await file.writeAsString(config, flush: true);
      if (generation != _pingGeneration) return -1;
      testConfigPath = file.path;
      if (profile.engine == 'sing-box') {
        await _host.startSpeedtestSingBox(file.path);
      } else {
        await _host.startSpeedtestXray(file.path);
      }
      await _awaitProxyPort(ports[1]);
      if (generation != _pingGeneration) return -1;
      return await _measureRealDelay(ports[1]);
    } on Object catch (error) {
      _log('warning', 'Custom latency probe failed (${error.runtimeType})');
      return -1;
    } finally {
      try {
        await session?.stop();
      } on Object {
        _log('warning', 'Custom latency tunnel cleanup failed');
      }
      _customProbeSessions.remove(session);
      if (testConfigPath != null) {
        try {
          await _host.stopSpeedtestXray(configPath: testConfigPath);
        } on Object {
          _log('warning', 'Custom latency core cleanup failed');
        }
      }
      if (directory != null) {
        try {
          await directory.delete(recursive: true);
        } on Object {
          // Closed native processes can briefly retain their config/cache.
        }
      }
    }
  }
}
