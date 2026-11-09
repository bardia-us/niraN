import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../core/registration/device_registration.dart';
import 'windows_device_registration.dart';
import 'windows_native_host.dart';
import 'windows_access_diagnostics.dart';

const _schemaVersion = 5;
const _consentVersion = 3;
const _endpoint = 'https://neovip.ir/apiniraN/api.php';

final windowsRemoteAccess = WindowsRemoteAccessService(
  infoProvider: WindowsDeviceRegistrationInfoProvider(),
  dataProtector: NativeWindowsDataProtector(),
);

abstract interface class WindowsDataProtector {
  Future<String> protect(String value);
  Future<String> unprotect(String value);
}

final class NativeWindowsDataProtector implements WindowsDataProtector {
  NativeWindowsDataProtector({WindowsNativeHostApi? host})
    : _host = host ?? MethodChannelWindowsNativeHost();

  final WindowsNativeHostApi _host;

  @override
  Future<String> protect(String value) => _host.protectData(value);

  @override
  Future<String> unprotect(String value) => _host.unprotectData(value);
}

final class RegistryResponse {
  const RegistryResponse({
    required this.statusCode,
    required this.bytes,
    required this.json,
    required this.usageHeader,
  });

  final int statusCode;
  final List<int> bytes;
  final Map<String, Object?>? json;
  final String? usageHeader;
}

abstract interface class WindowsRegistryTransport {
  Future<RegistryResponse> send(
    Map<String, Object?> payload, {
    String? token,
    int maximumBytes = 8192,
  });
}

final class HttpsWindowsRegistryTransport implements WindowsRegistryTransport {
  HttpsWindowsRegistryTransport({
    Uri? endpoint,
    this.timeout = const Duration(seconds: 10),
  }) : endpoint = endpoint ?? Uri.parse(_endpoint) {
    if (this.endpoint.scheme != 'https' ||
        this.endpoint.toString() != _endpoint) {
      throw ArgumentError(
        'Registry endpoint must be the official niraN HTTPS API',
      );
    }
  }

  final Uri endpoint;
  final Duration timeout;

  @override
  Future<RegistryResponse> send(
    Map<String, Object?> payload, {
    String? token,
    int maximumBytes = 8192,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    final clock = Stopwatch()..start();
    final operation = '${payload['action']}';
    String stage = 'request';
    int? httpStatus;
    WindowsAccessDiagnostics.record(AccessDiagnostic(operation, stage));
    try {
      return await (() async {
        final request = await client.postUrl(endpoint);
        request
          ..followRedirects = false
          ..headers.contentType = ContentType.json
          ..headers.set(
            HttpHeaders.acceptHeader,
            'application/json, text/plain',
          )
          ..headers.set(
            HttpHeaders.userAgentHeader,
            'niraN-device-access/${payload['app_version'] ?? '0.4.1'}',
          );
        if (payload['action'] == 'subscription') {
          request.headers.set('X-Nira-Profile-Version', '1');
        }
        if (token != null) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        request.write(jsonEncode(payload));
        final response = await request.close();
        httpStatus = response.statusCode;
        stage = 'headers';
        WindowsAccessDiagnostics.record(
          AccessDiagnostic(
            operation,
            stage,
            status: httpStatus,
            elapsedMs: clock.elapsedMilliseconds,
          ),
        );
        final output = BytesBuilder(copy: false);
        await for (final chunk in response) {
          output.add(chunk);
          if (output.length > maximumBytes) {
            throw const HttpException('Registry response is too large');
          }
        }
        final bytes = output.takeBytes();
        stage = 'complete';
        WindowsAccessDiagnostics.record(
          AccessDiagnostic(
            operation,
            stage,
            status: httpStatus,
            elapsedMs: clock.elapsedMilliseconds,
            byteCount: bytes.length,
          ),
        );
        Map<String, Object?>? json;
        if (response.headers.contentType?.mimeType == 'application/json' ||
            response.statusCode < 200 ||
            response.statusCode >= 300) {
          final decoded = jsonDecode(utf8.decode(bytes));
          if (decoded is Map) {
            json = decoded.map((key, value) => MapEntry('$key', value));
          }
        }
        return RegistryResponse(
          statusCode: response.statusCode,
          bytes: bytes,
          json: json,
          usageHeader: response.headers.value('subscription-userinfo'),
        );
      })().timeout(timeout);
    } on Object catch (error) {
      WindowsAccessDiagnostics.record(
        AccessDiagnostic(
          operation,
          'failed',
          error: error,
          status: httpStatus,
          elapsedMs: clock.elapsedMilliseconds,
        ),
      );
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}

final class WindowsRemoteAccessService
    implements DeviceRegistrationCoordinator, RemoteAccessController {
  WindowsRemoteAccessService({
    required DeviceRegistrationInfoProvider infoProvider,
    required WindowsDataProtector dataProtector,
    WindowsRegistryTransport? transport,
    Directory? dataDirectory,
    DateTime Function()? clock,
    Random? random,
  }) : _infoProvider = infoProvider,
       _dataProtector = dataProtector,
       _transport = transport ?? HttpsWindowsRegistryTransport(),
       _dataDirectory = dataDirectory ?? _defaultDataDirectory(),
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure();

  final DeviceRegistrationInfoProvider _infoProvider;
  final WindowsDataProtector _dataProtector;
  final WindowsRegistryTransport _transport;
  final Directory _dataDirectory;
  final DateTime Function() _clock;
  final Random _random;
  Map<String, Object?>? _record;
  Future<void>? _operation;
  bool _loaded = false;

  File get _file => File(
    '${_dataDirectory.path}${Platform.pathSeparator}device-registration.json',
  );

  @override
  Future<bool> initialize() async {
    await _load();
    final accepted =
        _record?['consent_accepted'] == true &&
        _record?['consent_version'] == _consentVersion;
    if (accepted && _record?['remote_access_state'] == 'blocked') {
      throw const DeviceAccessException(
        'blocked_by_administrator',
        'This Windows device has been blocked by the administrator',
      );
    }
    if (accepted && _record?['remote_access_state'] == 'outdated') {
      throw DeviceAccessException(
        'update_required',
        'niraN must be updated to ${_record?['minimum_version'] ?? '0.3.1'} or newer',
      );
    }
    return accepted;
  }

  /// Only a previously successful, credentialed registration may open cached UI.
  /// Network operations still call requireAllowed; the backend refreshes the gate.
  bool get hasCachedAllowedAccess =>
      _record?['consent_accepted'] == true &&
      _record?['consent_version'] == _consentVersion &&
      _record?['remote_access_state'] == 'allowed' &&
      _token != null;

  @override
  Future<void> accept() async {
    await _load();
    final now = _now();
    _record = {
      ...?_record,
      'schema_version': _schemaVersion,
      'consent_accepted': true,
      'consent_version': _consentVersion,
      'installation_id': '${_record?['installation_id'] ?? _uuidV4()}',
      'first_seen': '${_record?['first_seen'] ?? now}',
      'last_seen': now,
      'remote_access_state': 'unknown',
    };
    await _persist();
    await _register();
  }

  @override
  Future<void> exitApplication() => _infoProvider.exitApplication();

  @override
  Future<void> requireAllowed() async {
    await _load();
    if (_record?['consent_accepted'] != true ||
        _record?['consent_version'] != _consentVersion) {
      throw const DeviceAccessException(
        'consent_required',
        'Device registration consent is required',
      );
    }
    final active = _operation;
    if (active != null) return active;
    final operation = _token == null
        ? _register()
        : (() async {
            await _refreshRuntimeVersion();
            await _status();
          })();
    _operation = operation;
    try {
      await operation;
    } on Object catch (error) {
      WindowsAccessDiagnostics.record(
        AccessDiagnostic('status', 'local', error: error),
      );
      rethrow;
    } finally {
      if (identical(_operation, operation)) _operation = null;
    }
  }

  @override
  Future<RemoteSubscription> fetchSubscription() async {
    try {
      return await _fetchSubscription();
    } on Object catch (error) {
      WindowsAccessDiagnostics.record(
        AccessDiagnostic('subscription', 'local', error: error),
      );
      rethrow;
    }
  }

  Future<RemoteSubscription> _fetchSubscription() async {
    await _load();
    if (_record?['consent_accepted'] != true ||
        _record?['consent_version'] != _consentVersion) {
      throw const DeviceAccessException(
        'consent_required',
        'Device registration consent is required',
      );
    }
    // The protected subscription request performs the authoritative access
    // check itself, so do not issue a redundant status request immediately
    // before it. Missing credentials still require registration.
    if (_token == null) {
      await _register();
    } else {
      await _refreshRuntimeVersion();
    }
    var response = await _transport.send(
      _authorizedPayload('subscription'),
      token: _token,
      maximumBytes: 4 * 1024 * 1024,
    );
    if (response.statusCode == HttpStatus.unauthorized) {
      await _clearToken();
      await _register();
      response = await _transport.send(
        _authorizedPayload('subscription'),
        token: _token,
        maximumBytes: 4 * 1024 * 1024,
      );
    }
    await _throwIfDenied(response, requireAllowedPayload: false);
    if (response.bytes.isEmpty) {
      throw const FormatException('Subscription response is empty');
    }
    return RemoteSubscription(response.bytes, response.usageHeader);
  }

  Future<void> submitFeedback(Map<String, Object?> report) async {
    const fields = {
      'report_id',
      'message',
      'diagnostics',
      'ui_metrics',
      'selected_server',
      'selected_config',
    };
    final reportId = report['report_id'];
    if (reportId is! String || !report.keys.every(fields.contains)) {
      throw const FormatException('Invalid feedback');
    }
    await _load();
    if (_record?['consent_accepted'] != true ||
        _record?['consent_version'] != _consentVersion) {
      throw const DeviceAccessException(
        'consent_required',
        'Device registration consent is required',
      );
    }
    final pending = _operation;
    if (pending != null) await pending;
    if (_token == null) {
      await _register();
    } else {
      await _refreshRuntimeVersion();
    }
    Future<RegistryResponse> send() {
      final payload = {..._authorizedPayload('feedback'), ...report};
      if (utf8.encode(jsonEncode(payload)).length > 98304) {
        throw const FormatException('Feedback is too large');
      }
      return _transport.send(payload, token: _token, maximumBytes: 16384);
    }

    final previousToken = _token;
    var response = await send();
    if (response.statusCode == HttpStatus.unauthorized) {
      final pending = _operation;
      if (pending != null) await pending;
      if (_token == previousToken || _token == null) {
        await _register();
      }
      response = await send();
    }
    if ((response.statusCode != HttpStatus.ok &&
            response.statusCode != HttpStatus.created) ||
        response.json?['ok'] != true ||
        response.json?['report_id'] != reportId) {
      throw HttpException('Feedback HTTP ${response.statusCode}');
    }
  }

  Future<void> _register() async {
    try {
      await _registerOnce();
    } on Object catch (error) {
      WindowsAccessDiagnostics.record(
        AccessDiagnostic('register', 'local', error: error),
      );
      rethrow;
    }
  }

  Future<void> _registerOnce() async {
    final response = await _transport.send(await _registrationPayload());
    await _throwIfDenied(response);
    final token = '${response.json?['access_token'] ?? ''}';
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token)) {
      throw const FormatException('Registration token is invalid');
    }
    _record = {
      ...?_record,
      'access_token': token,
      'remote_access_state': 'allowed',
      'last_seen': _now(),
    };
    await _persist();
  }

  Future<void> _status() async {
    final response = await _transport.send(
      _authorizedPayload('status'),
      token: _token,
    );
    if (response.statusCode == HttpStatus.unauthorized) {
      await _clearToken();
      await _register();
      return;
    }
    await _throwIfDenied(response);
    _record = {
      ...?_record,
      'remote_access_state': 'allowed',
      'last_seen': _now(),
    };
    await _persist();
  }

  Future<Map<String, Object?>> _registrationPayload() async {
    final current = _record;
    if (current == null) {
      throw const DeviceAccessException(
        'registration_unavailable',
        'Registration is unavailable',
      );
    }
    final info = await _infoProvider.read();
    final deviceKey = deriveWindowsDeviceKey(info.systemId);
    final updated = <String, Object?>{
      ...current,
      'schema_version': _schemaVersion,
      'device_key': deviceKey,
      'device_identity_source': _clean(info.systemIdSource, 'unknown'),
      'device_name': _clean(info.deviceName, 'Windows PC'),
      'windows_username': _clean(info.windowsUsername, 'Unknown user'),
      'windows_version': _clean(info.windowsVersion, 'Windows'),
      'app_version': _clean(info.appVersion, '0.3.7'),
      'last_seen': _now(),
    };
    _record = updated;
    await _persist();
    return {
      'action': 'register',
      'schema_version': _schemaVersion,
      'platform': 'windows',
      'installation_id': updated['installation_id'],
      'device_key': deviceKey,
      'device_name': updated['device_name'],
      'windows_username': updated['windows_username'],
      'windows_version': updated['windows_version'],
      'app_name': 'niraN',
      'app_version': updated['app_version'],
      'first_seen': updated['first_seen'],
      'last_seen': updated['last_seen'],
    };
  }

  Future<void> _refreshRuntimeVersion() async {
    final current = _record;
    if (current == null) return;
    final provider = _infoProvider;
    final runtimeVersion = provider is WindowsDeviceRegistrationInfoProvider
        ? await provider.readAppVersion()
        : (await provider.read()).appVersion;
    final version = _clean(runtimeVersion, '0.3.7');
    if (current['app_version'] == version) return;
    _record = {...current, 'app_version': version};
    await _persist();
  }

  Map<String, Object?> _authorizedPayload(String action) {
    final installationId = '${_record?['installation_id'] ?? ''}';
    final deviceKey = '${_record?['device_key'] ?? ''}';
    final appVersion = '${_record?['app_version'] ?? ''}';
    if (!RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(installationId) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(deviceKey) ||
        appVersion.isEmpty) {
      throw const DeviceAccessException(
        'invalid_device_credentials',
        'Device access credentials are unavailable',
      );
    }
    return {
      'action': action,
      'schema_version': _schemaVersion,
      'platform': 'windows',
      'installation_id': installationId,
      'device_key': deviceKey,
      'app_name': 'niraN',
      'app_version': appVersion,
    };
  }

  Future<void> _throwIfDenied(
    RegistryResponse response, {
    bool requireAllowedPayload = true,
  }) async {
    final json = response.json;
    if (response.statusCode >= 200 &&
        response.statusCode < 300 &&
        (!requireAllowedPayload || json?['allowed'] == true)) {
      return;
    }
    final blocked =
        json?['blocked'] == true || response.statusCode == HttpStatus.forbidden;
    final outdated =
        json?['update_required'] == true || response.statusCode == 426;
    final rawReason = '${json?['reason'] ?? 'access_denied'}';
    final reason = RegExp(r'^[a-z0-9_]{1,64}$').hasMatch(rawReason)
        ? rawReason
        : 'access_denied';
    if (blocked) {
      _record = {...?_record, 'remote_access_state': 'blocked'};
      await _persist();
      throw DeviceAccessException(
        reason,
        'This Windows device has been blocked by the administrator',
      );
    }
    if (outdated) {
      _record = {
        ...?_record,
        'remote_access_state': 'outdated',
        'minimum_version': '${json?['minimum_version'] ?? '0.3.1'}',
      };
      await _persist();
      throw DeviceAccessException(
        'update_required',
        'niraN must be updated to ${json?['minimum_version'] ?? '0.3.1'} or newer',
      );
    }
    if (response.statusCode != HttpStatus.unauthorized) {
      throw RegistryHttpFailure(response.statusCode);
    }
    throw DeviceAccessException(reason, 'Device access could not be verified');
  }

  Future<void> _clearToken() async {
    _record = {...?_record, 'remote_access_state': 'unknown'}
      ..remove('access_token');
    await _persist();
  }

  String? get _token {
    final value = '${_record?['access_token'] ?? ''}';
    return RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(value) ? value : null;
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    final backup = File('${_file.path}.bak');
    if (!await _file.exists() && await backup.exists()) {
      await backup.rename(_file.path);
    } else if (await _file.exists() && await backup.exists()) {
      await backup.delete();
    }
    if (!await _file.exists()) return;
    try {
      final stored = jsonDecode(await _file.readAsString());
      final protected = stored is Map && stored['format'] == 'dpapi-v1';
      final decoded = protected
          ? jsonDecode(
              await _dataProtector.unprotect('${stored['payload'] ?? ''}'),
            )
          : stored;
      if (decoded is Map) {
        _record = decoded.map((key, value) => MapEntry('$key', value));
        if (!protected) await _persist();
      }
    } on Object catch (error) {
      WindowsAccessDiagnostics.record(
        AccessDiagnostic('register', 'local', error: error),
      );
      _record = null;
    }
  }

  Future<void> _persist() async {
    if (_record == null) return;
    await _dataDirectory.create(recursive: true);
    final temporary = File('${_file.path}.tmp');
    final backup = File('${_file.path}.bak');
    final protected = await _dataProtector.protect(jsonEncode(_record));
    await temporary.writeAsString(
      jsonEncode({'format': 'dpapi-v1', 'payload': protected}),
      flush: true,
    );
    if (await backup.exists()) await backup.delete();
    if (await _file.exists()) await _file.rename(backup.path);
    try {
      await temporary.rename(_file.path);
      if (await backup.exists()) await backup.delete();
    } on Object {
      if (!await _file.exists() && await backup.exists()) {
        await backup.rename(_file.path);
      }
      rethrow;
    }
  }

  String _uuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  String _now() => _clock().toUtc().toIso8601String();

  static String _clean(String value, String fallback) {
    final clean = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
    if (clean.isEmpty) return fallback;
    return clean.length <= 160 ? clean : clean.substring(0, 160);
  }

  static Directory _defaultDataDirectory() {
    final root = Platform.environment['LOCALAPPDATA'];
    return Directory(
      root == null || root.trim().isEmpty
          ? '${Directory.systemTemp.path}${Platform.pathSeparator}niraN'
          : '$root${Platform.pathSeparator}niraN',
    );
  }
}
