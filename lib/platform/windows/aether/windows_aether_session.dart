import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'windows_aether_arguments.dart';
import 'windows_aether_job.dart';
import 'windows_aether_options.dart';

class WindowsAetherScanResult {
  const WindowsAetherScanResult(this.endpoint, [this.innerEndpoint]);
  final String endpoint;
  final String? innerEndpoint;
  Map<String, dynamic> toJson() => {
    'endpoint': endpoint,
    if (innerEndpoint != null) 'innerEndpoint': innerEndpoint,
  };

  static WindowsAetherScanResult? parse(String protocol, String line) {
    final pattern = switch (protocol) {
      'masque' => r'selected MASQUE gateway (\S+)',
      'wg' => r'selected WireGuard endpoint (\S+)',
      'gool' => r'using cloudflare edge (\S+) \(outer\) and (\S+) \(inner\)',
      'mim' => r'masque-in-masque ready: (\S+) \(outer\) and (\S+) \(inner\)',
      'wg-over-masque' => r'gool ready: masque (\S+) carries wireguard (\S+)',
      _ => throw ArgumentError.value(protocol),
    };
    final m = RegExp(pattern).firstMatch(line);
    if (m == null) return null;
    String normalize(String s) {
      if (!s.startsWith('[') && ':'.allMatches(s).length > 1) {
        final at = s.lastIndexOf(':');
        s = '[${s.substring(0, at)}]${s.substring(at)}';
      }
      WindowsAetherOptions.validateEndpoint(s);
      return s;
    }

    try {
      return WindowsAetherScanResult(
        normalize(m[1]!),
        m.groupCount > 1 ? normalize(m[2]!) : null,
      );
    } on FormatException {
      return null;
    }
  }
}

/// One cancellable operation or local SOCKS session. Use a separate instance and
/// profile identity for probes; it never stops or reconfigures another session.
class WindowsAetherSession {
  WindowsAetherSession({
    required this.executablePath,
    required this.stateDirectory,
    this.onEndpointSelected,
  });
  final String executablePath;
  final String stateDirectory;
  final void Function(WindowsAetherScanResult)? onEndpointSelected;
  WindowsAetherScanResult? selectedPath;
  String? _activeProtocol;

  Process? _process;
  WindowsAetherJob? _job;
  RandomAccessFile? _lock;
  int _generation = 0;
  bool _busy = false;
  Completer<void>? _settled;
  int? _lastExitCode;
  int? _socksPort;
  int? get socksPort => _socksPort;
  Future<void>? _exit;
  Future<void> get exited => _exit ?? Future<void>.value();
  final _lines = StreamController<String>.broadcast(sync: true);
  Future<void> verifyRuntime() => _verifyRuntime();

  void _check(int generation) {
    if (_generation != generation) throw const AetherCancelledException();
  }

  Future<void> _verifyRuntime() async {
    if (!Platform.isWindows) throw UnsupportedError('Aether requires Windows');
    final binary = File(executablePath);
    final manifest = File(
      '${binary.parent.path}${Platform.pathSeparator}runtime-manifest.json',
    );
    if (!await binary.exists() || !await manifest.exists()) {
      throw const FileSystemException('Verified Aether runtime is missing');
    }
    final json =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    if (json['tlsVerified'] != true ||
        json['sourceTag'] != 'v2.4.0' ||
        json['sourceCommit'] != 'd58f9d568083129ce2c767c85054021eb3ee6a38' ||
        json['securityPatch'] != 'nira-windows-https-peer-v1' ||
        json['aetherSha256'] !=
            (await sha256.bind(binary.openRead()).first).toString()) {
      throw const FileSystemException(
        'Aether runtime TLS provenance or checksum is invalid',
      );
    }
    final psiphon = File(
      '${binary.parent.path}${Platform.pathSeparator}psiphon-tunnel-core.exe',
    );
    if (!await psiphon.exists() ||
        (await sha256.bind(psiphon.openRead()).first).toString() !=
            'a6fc6094e169b61eed5fb51f7267a8ee2c648765c3e1c9a6cd88affe63ab4f29') {
      throw const FileSystemException(
        'Verified Psiphon runtime is missing or changed',
      );
    }
    final files = json['runtimeFiles'];
    if (files is! Map<String, dynamic>) {
      throw const FileSystemException(
        'Aether runtime dependencies are not verified',
      );
    }
    for (final name in [
      'aether.exe',
      'psiphon-tunnel-core.exe',
      'psiphon_servers.dat',
      'msvcp140.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
    ]) {
      final file = File('${binary.parent.path}${Platform.pathSeparator}$name');
      if (!await file.exists() ||
          files[name] !=
              (await sha256.bind(file.openRead()).first).toString()) {
        throw FileSystemException(
          'Aether runtime dependency is missing or changed: $name',
        );
      }
    }
    if (files['psiphon_servers.dat'] !=
        '7a33b4b814df670bec3765989010230a90fd0a37a1672f4138f26166f8420f1c') {
      throw const FileSystemException(
        'Psiphon bootstrap entries are not verified',
      );
    }
  }

  Future<Directory> _profile(String id, int generation) async {
    if (id.isEmpty) throw ArgumentError.value(id, 'profileId');
    final digest = sha256.convert(utf8.encode(id)).toString();
    final directory = Directory(
      '$stateDirectory${Platform.pathSeparator}$digest',
    );
    await directory.create(recursive: true);
    _check(generation);
    // Fail closed if an explicit current-user ACL cannot be installed.
    final account =
        '${Platform.environment['USERDOMAIN']}\\${Platform.environment['USERNAME']}';
    final acl = await Process.run('icacls.exe', [
      directory.path,
      '/inheritance:r',
      '/grant:r',
      '$account:(OI)(CI)F',
      '*S-1-5-18:(OI)(CI)F',
    ], runInShell: false).timeout(const Duration(seconds: 10));
    if (acl.exitCode != 0) {
      throw const FileSystemException(
        'Cannot protect Aether identity directory',
      );
    }
    _check(generation);
    _lock = await File(
      '${directory.path}${Platform.pathSeparator}operation.lock',
    ).open(mode: FileMode.append);
    try {
      await _lock!.lock(FileLock.exclusive);
    } catch (_) {
      await _lock!.close();
      _lock = null;
      throw StateError('Aether profile is already in use');
    }
    _check(generation);
    return directory;
  }

  Future<void> _begin() async {
    if (_busy || _process != null || _lock != null) {
      throw StateError('Aether session is already running');
    }
    _busy = true;
    _settled = Completer<void>();
    try {
      await _verifyRuntime();
    } catch (_) {
      _finish();
      rethrow;
    }
  }

  void _finish() {
    _busy = false;
    if (_settled != null && !_settled!.isCompleted) _settled!.complete();
  }

  static Future<bool> identityComplete(
    Directory directory,
    String protocol,
  ) async {
    for (final name in WindowsAetherArguments.keyFiles(protocol)) {
      final file = File('${directory.path}${Platform.pathSeparator}$name');
      if (!await file.exists() || await file.length() > 262144) {
        return false;
      }
      final text = await file.readAsString();
      final fields = <String, String>{};
      var multiline = false;
      for (final line in const LineSplitter().convert(text)) {
        if (!multiline) {
          final match = RegExp(
            r'^\s*(device_id|access_token|wg_private_key|wg_peer_public_key)\s*=\s*"([^"\r\n]+)"\s*$',
          ).firstMatch(line);
          if (match != null) fields.putIfAbsent(match[1]!, () => match[2]!);
        }
        if ((RegExp('"""').allMatches(line).length +
                RegExp("'''").allMatches(line).length)
            .isOdd) {
          multiline = !multiline;
        }
      }
      if (fields['device_id'] == null || fields['access_token'] == null) {
        return false;
      }
      try {
        if (base64Decode(fields['wg_private_key'] ?? '').length != 32 ||
            base64Decode(fields['wg_peer_public_key'] ?? '').length != 32) {
          return false;
        }
      } on FormatException {
        return false;
      }
    }
    return true;
  }

  Future<Directory> _recover(Directory profile) async {
    final active = Directory('${profile.path}${Platform.pathSeparator}active');
    final previous = Directory(
      '${profile.path}${Platform.pathSeparator}previous',
    );
    if (!await active.exists() && await previous.exists()) {
      await previous.rename(active.path);
    }
    return active;
  }

  Future<void> _launch(
    List<String> args,
    Directory working,
    int generation,
  ) async {
    _check(generation);
    final environment = Map<String, String>.from(Platform.environment)
      ..removeWhere(
        (key, _) =>
            key.toUpperCase().startsWith('AETHER_') ||
            key.toUpperCase() == 'RUST_LOG' ||
            key.toUpperCase().endsWith('_PROXY') ||
            ['SSL_CERT_FILE', 'SSL_CERT_DIR'].contains(key.toUpperCase()),
      );
    environment.addAll({
      'AETHER_CONFIG': '${working.path}${Platform.pathSeparator}aether.toml',
      'AETHER_MASQUE_CONFIG':
          '${working.path}${Platform.pathSeparator}aether-masque.toml',
      'AETHER_WG_CONFIG':
          '${working.path}${Platform.pathSeparator}aether-wg.toml',
      'AETHER_PSIPHON_DIR': '${working.path}${Platform.pathSeparator}psiphon',
      'AETHER_PSIPHON_SERVER_ENTRIES':
          '${File(executablePath).parent.path}${Platform.pathSeparator}psiphon_servers.dat',
      'NO_COLOR': '1',
    });
    final psiphon = File(
      '${File(executablePath).parent.path}${Platform.pathSeparator}psiphon-tunnel-core.exe',
    );
    if (await psiphon.exists()) {
      environment['AETHER_PSIPHON_BIN'] = psiphon.path;
    }
    _check(generation);
    final process = await Process.start(
      executablePath,
      args,
      workingDirectory: working.path,
      environment: environment,
      includeParentEnvironment: false,
      runInShell: false,
      mode: ProcessStartMode.normal,
    );
    _process = process;
    _lastExitCode = null;
    try {
      _job = WindowsAetherJob.attach(process.pid);
    } catch (_) {
      process.kill();
      _process = null;
      rethrow;
    }
    await process.stdin.close();
    for (final stream in [process.stdout, process.stderr]) {
      stream.transform(utf8.decoder).transform(const LineSplitter()).listen((
        line,
      ) {
        final protocol = _activeProtocol;
        if (protocol != null && identical(_process, process)) {
          final path = WindowsAetherScanResult.parse(protocol, line);
          if (path != null) {
            selectedPath = path;
            onEndpointSelected?.call(path);
          }
        }
        if (!_lines.isClosed) _lines.add(line);
      }, onError: (Object _) {});
    }
    _exit = process.exitCode.then((code) {
      if (identical(_process, process)) {
        _socksPort = null;
        _lastExitCode = code;
      }
    });
    _check(generation);
  }

  Future<void> _kill() async {
    final process = _process;
    _job?.terminate();
    _job = null;
    if (process == null) return;
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      throw StateError('Aether process did not stop');
    } finally {
      if (identical(_process, process)) _process = null;
    }
  }

  Future<Directory> _prepare(
    Directory profile,
    WindowsAetherOptions options,
    int generation, {
    bool renew = false,
  }) async {
    final active = await _recover(profile);
    if (!renew && await identityComplete(active, options.protocol)) {
      return active;
    }
    final staging = await profile.createTemp('renew-');
    try {
      // Reuse existing keys while filling missing hops; renewal replaces only
      // the requested protocol's keys and preserves every unrelated identity.
      if (await active.exists()) {
        final replaced = WindowsAetherArguments.keyFiles(
          options.protocol,
        ).toSet();
        final all = WindowsAetherOptions.protocols
            .expand(WindowsAetherArguments.keyFiles)
            .toSet();
        for (final name in all) {
          if (renew && replaced.contains(name)) continue;
          final file = File('${active.path}${Platform.pathSeparator}$name');
          if (await file.exists()) {
            await file.copy('${staging.path}${Platform.pathSeparator}$name');
          }
        }
      }
      _check(generation);
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      _check(generation);
      await _launch(
        WindowsAetherArguments.build(options, port, register: true),
        staging,
        generation,
      );
      final process = _process!;
      final result = await process.exitCode.timeout(
        Duration(seconds: options.startupTimeoutSeconds),
      );
      _check(generation);
      await _kill();
      if (result != 0 || !await identityComplete(staging, options.protocol)) {
        throw StateError(
          'Aether registration did not produce every required hop identity',
        );
      }
      _check(generation);
      final previous = Directory(
        '${profile.path}${Platform.pathSeparator}previous',
      );
      if (await previous.exists()) await previous.delete(recursive: true);
      if (await active.exists()) await active.rename(previous.path);
      try {
        await staging.rename(active.path);
      } catch (_) {
        if (await previous.exists()) await previous.rename(active.path);
        rethrow;
      }
      return active;
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  Future<void> start({
    required String profileId,
    required WindowsAetherOptions options,
    required int port,
  }) async {
    final generation = _generation;
    await _begin();
    _activeProtocol = null;
    selectedPath = null;
    try {
      final profile = await _profile(profileId, generation);
      final active = options.psiphon == 'only'
          ? await _recover(profile)
          : await _prepare(profile, options, generation);
      await active.create(recursive: true);
      _check(generation);
      // Do not accept another listener as this process becoming ready.
      for (final candidate in [
        port,
        if (options.psiphon == 'chain') port + 1,
      ]) {
        final reservation = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          candidate,
        );
        await reservation.close();
      }
      if (options.psiphon != 'only') _activeProtocol = options.protocol;
      await _launch(
        WindowsAetherArguments.build(options, port),
        active,
        generation,
      );
      final deadline = DateTime.now().add(
        Duration(seconds: options.startupTimeoutSeconds),
      );
      while (DateTime.now().isBefore(deadline)) {
        _check(generation);
        if (_process == null || _lastExitCode != null) {
          throw StateError('Aether stopped before readiness');
        }
        if (await localListenerReady(port)) {
          _check(generation);
          if (_process == null || _lastExitCode != null) {
            throw StateError('Aether stopped before readiness');
          }
          _socksPort = port;
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      throw TimeoutException('Aether SOCKS startup timed out');
    } catch (_) {
      await _kill();
      await _unlock();
      rethrow;
    } finally {
      _finish();
    }
  }

  // The native core holds this listener before tunnel discovery. A SOCKS
  // greeting can wait for internet; it is not a local process-readiness check.
  // scan() still requires actual SOCKS readiness to validate a network path.
  static Future<bool> localListenerReady(int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 300),
      );
      return true;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  static Future<bool> _socksReady(int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 300),
      );
      socket.add([5, 1, 0]);
      await socket.flush();
      final bytes = <int>[];
      await for (final chunk in socket.timeout(
        const Duration(milliseconds: 500),
      )) {
        bytes.addAll(chunk);
        if (bytes.length >= 2) return bytes[0] == 5 && bytes[1] == 0;
      }
    } catch (_) {
    } finally {
      socket?.destroy();
    }
    return false;
  }

  Future<void> prepareIdentity({
    required String profileId,
    required WindowsAetherOptions options,
  }) async {
    if (options.psiphon == 'only') return;
    final generation = _generation;
    await _begin();
    try {
      final profile = await _profile(profileId, generation);
      await _prepare(profile, options, generation);
    } finally {
      await _kill();
      await _unlock();
      _finish();
    }
  }

  Future<void> renewIdentity({
    required String profileId,
    required WindowsAetherOptions options,
  }) async {
    final generation = _generation;
    await _begin();
    try {
      final profile = await _profile(profileId, generation);
      await _prepare(profile, options, generation, renew: true);
    } finally {
      await _kill();
      await _unlock();
      _finish();
    }
  }

  Future<WindowsAetherScanResult> scan({
    required String profileId,
    required WindowsAetherOptions options,
    bool rescan = true,
  }) async {
    if (options.psiphon == 'only') {
      throw const FormatException('Psiphon-only has no WARP endpoint');
    }
    final generation = _generation;
    await _begin();
    Directory? isolated;
    try {
      // Keep the persistent profile locked, so the same WARP identity cannot
      // be used by an active session while the isolated scan runs.
      final profile = await _profile(profileId, generation);
      final active = await _prepare(profile, options, generation);
      isolated = await profile.createTemp('scan-');
      for (final name in WindowsAetherArguments.keyFiles(options.protocol)) {
        await File(
          '${active.path}${Platform.pathSeparator}$name',
        ).copy('${isolated.path}${Platform.pathSeparator}$name');
      }
      _check(generation);
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      final result = Completer<WindowsAetherScanResult>();
      WindowsAetherScanResult? endpoint;
      final subscription = _lines.stream.listen((line) {
        endpoint =
            WindowsAetherScanResult.parse(options.protocol, line) ?? endpoint;
        if (line.contains(RegExp(r'exit location \S+ rejected'))) {
          endpoint = null;
        }
        final accepted =
            options.text('exitLocation').isEmpty ||
            line.contains(RegExp(r'exit location \S+ accepted'));
        if (endpoint != null && accepted && !result.isCompleted) {
          result.complete(endpoint);
        }
      });
      try {
        await _launch(
          WindowsAetherArguments.build(options, port, scan: rescan),
          isolated,
          generation,
        );
        Future<WindowsAetherScanResult> verifiedPath() async {
          while (true) {
            _check(generation);
            if (_lastExitCode != null) {
              throw StateError('Aether path test exited before readiness');
            }
            if (await _socksReady(port)) {
              _check(generation);
              final candidate = endpoint;
              if (candidate != null) return candidate;
              final selected = options.text('endpoint');
              if (selected.isNotEmpty) return WindowsAetherScanResult(selected);
              throw StateError(
                'Aether became ready without reporting its endpoint',
              );
            }
            await Future<void>.delayed(const Duration(milliseconds: 150));
          }
        }

        final found = await Future.any<WindowsAetherScanResult>([
          rescan ? result.future : verifiedPath(),
          _process!.exitCode.then(
            (_) => throw StateError(
              'Aether scan exited before selecting an endpoint',
            ),
          ),
        ]).timeout(Duration(seconds: options.startupTimeoutSeconds));
        _check(generation);
        return found;
      } finally {
        await subscription.cancel();
      }
    } finally {
      await _kill();
      await _unlock();
      if (isolated != null && await isolated.exists()) {
        await isolated.delete(recursive: true);
      }
      _finish();
    }
  }

  Future<void> _unlock() async {
    final lock = _lock;
    _lock = null;
    if (lock != null) {
      try {
        await lock.unlock();
      } finally {
        await lock.close();
      }
    }
  }

  Future<void> stop() async {
    _generation++;
    _socksPort = null;
    await _kill();
    final settled = _settled;
    if (_busy && settled != null) {
      await settled.future.timeout(const Duration(seconds: 15));
    }
    await _unlock();
  }
}

class AetherCancelledException implements Exception {
  const AetherCancelledException();
  @override
  String toString() => 'Aether operation cancelled';
}
