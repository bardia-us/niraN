import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'windows_aether_options.dart';
import 'windows_aether_session.dart';

/// Device-local history. Only a coarse network kind is used in persisted keys.
final class WindowsAetherEndpointMemory {
  WindowsAetherEndpointMemory({
    required this.file,
    required this.protect,
    required this.unprotect,
    required this.recover,
    required this.write,
    this.clock = DateTime.now,
  });

  final File file;
  final Future<String> Function(String) protect;
  final Future<String> Function(String) unprotect;
  final Future<void> Function(File) recover;
  final Future<void> Function(File, Object) write;
  final DateTime Function() clock;
  Future<void> _pending = Future.value();

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final request = _pending.catchError((Object _) {}).then((_) => operation());
    _pending = request.then<void>((_) {}, onError: (Object _) {});
    return request;
  }

  static const _maxEntries = 64;
  static const _maxAge = Duration(days: 14);
  static const _draftFields = {
    'endpoint',
    'outerEndpoint',
    'innerEndpoint',
    'endpointHistory',
  };

  String _key(WindowsAetherOptions options, String kind) {
    final values = SplayTreeMap<String, dynamic>.of(options.toJson());
    for (final field in _draftFields) {
      values.remove(field);
    }
    values.remove('scan');
    values.remove('startupTimeoutSeconds');
    return sha256.convert(utf8.encode(jsonEncode([kind, values]))).toString();
  }

  bool _fresh(Object? time) {
    if (time is! int) return false;
    final age = clock().millisecondsSinceEpoch - time;
    return age >= 0 && age <= _maxAge.inMilliseconds;
  }

  Future<Map<String, dynamic>> _read() async {
    await recover(file);
    if (!await file.exists()) return {};
    if (await file.length() > 128 * 1024) {
      throw const FormatException('Aether history is too large');
    }
    final envelope = jsonDecode(await file.readAsString());
    if (envelope is! Map ||
        envelope['format'] != 'dpapi-v1' ||
        envelope['payload'] is! String) {
      throw const FormatException('Invalid Aether history format');
    }
    final decoded = jsonDecode(await unprotect(envelope['payload'] as String));
    if (decoded is! Map<String, dynamic> || decoded.length > _maxEntries) {
      throw const FormatException('Invalid Aether history');
    }
    return decoded;
  }

  bool _nested(WindowsAetherOptions options) =>
      const {'gool', 'mim', 'wg-over-masque'}.contains(options.protocol);

  Map<String, String> _validated(
    WindowsAetherOptions options,
    Map<dynamic, dynamic> endpoints,
  ) {
    final primary = _nested(options) ? 'outerEndpoint' : 'endpoint';
    final outer = endpoints[primary];
    final inner = endpoints['innerEndpoint'];
    if (outer is! String ||
        outer.isEmpty ||
        (inner != null &&
            (primary == 'endpoint' || inner is! String || inner.isEmpty)) ||
        endpoints.keys.any((key) => key != primary && key != 'innerEndpoint')) {
      throw const FormatException('Invalid Aether history endpoint');
    }
    final result = {
      primary: outer,
      if (inner is String) 'innerEndpoint': inner,
    };
    final candidate = options.toJson()
      ..removeWhere((key, _) => _draftFields.contains(key));
    WindowsAetherOptions.fromJson({...candidate, ...result});
    return result;
  }

  Future<void> record(
    WindowsAetherOptions options,
    String kind,
    WindowsAetherScanResult path,
  ) {
    if (options.psiphon == 'only') return Future.value();
    return _serialize(() async {
      final endpoints = _validated(options, {
        _nested(options) ? 'outerEndpoint' : 'endpoint': path.endpoint,
        if (path.innerEndpoint?.isNotEmpty == true)
          'innerEndpoint': path.innerEndpoint,
      });
      final entries = await _read();
      entries.removeWhere((_, entry) => entry is! Map || !_fresh(entry['at']));
      final key = _key(options, kind);
      entries[key] = {
        'at': clock().millisecondsSinceEpoch,
        'endpoints': endpoints,
      };
      if (entries.length > _maxEntries) {
        final oldest = entries.entries.reduce(
          (a, b) =>
              ((a.value as Map)['at'] as int) <= ((b.value as Map)['at'] as int)
              ? a
              : b,
        );
        entries.remove(oldest.key);
      }
      await write(file, {
        'format': 'dpapi-v1',
        'payload': await protect(jsonEncode(entries)),
      });
    });
  }

  Future<Map<String, Object?>> suggest(
    WindowsAetherOptions options,
    String kind,
  ) async {
    final unavailable = {'available': false, 'kind': kind};
    if (options.psiphon == 'only') return unavailable;
    return _serialize(() async {
      final entry = (await _read())[_key(options, kind)];
      if (entry is! Map || !_fresh(entry['at']) || entry['endpoints'] is! Map) {
        return unavailable;
      }
      return {
        'available': true,
        'kind': kind,
        'at': entry['at'],
        'endpoints': _validated(options, entry['endpoints'] as Map),
      };
    });
  }
}
