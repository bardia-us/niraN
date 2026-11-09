import 'dart:convert';
import 'dart:io';

import 'update_checker.dart';

/// Persistent claim for the optional What's New notice.
final class WindowsReleaseState {
  WindowsReleaseState({Directory? directory})
    : _directory = directory ?? _defaultDirectory();

  // The runner owns a single app instance. Serialize claims from all shells
  // within it, including a remount while an earlier claim is still writing.
  static Future<void> _pendingClaim = Future<void>.value();

  final Directory _directory;

  File get _file =>
      File('${_directory.path}${Platform.pathSeparator}release-state.json');

  Future<bool> claimWhatsNew(String version) {
    final claim = _pendingClaim.then((_) => _claimWhatsNew(version));
    _pendingClaim = claim.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return claim;
  }

  Future<bool> _claimWhatsNew(String version) async {
    final current = SemanticVersion.parse(version);
    final stored = await _read();
    final installed = _parseVersion(stored['installed_version']);
    final seen = _parseVersion(stored['seen_version']);
    if ((seen != null && current.compareTo(seen) <= 0) ||
        (installed != null && current.compareTo(installed) < 0)) {
      return false;
    }
    await _write({
      ...stored,
      'installed_version': current.toString(),
      'seen_version': current.toString(),
      if (installed != null && current.compareTo(installed) > 0)
        'upgraded_from_version': installed.toString(),
    });
    return true;
  }

  static SemanticVersion? _parseVersion(Object? value) {
    if (value is! String) return null;
    try {
      return SemanticVersion.parse(value);
    } on FormatException {
      return null;
    }
  }

  Future<Map<String, Object?>> _read() async {
    if (!await _file.exists()) return {};
    try {
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is Map<String, Object?>) return decoded;
    } on FormatException {
      // A malformed optional ledger can be replaced by a successful claim.
    }
    return {};
  }

  Future<void> _write(Map<String, Object?> value) async {
    await _directory.create(recursive: true);
    final temporary = File('${_file.path}.tmp');
    await temporary.writeAsString(jsonEncode(value), flush: true);
    // Replace the previous ledger with one rename in the same directory.
    await temporary.rename(_file.path);
  }

  static Directory _defaultDirectory() {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    return Directory(
      localAppData == null || localAppData.trim().isEmpty
          ? '${Directory.systemTemp.path}${Platform.pathSeparator}niraN'
          : '$localAppData${Platform.pathSeparator}niraN',
    );
  }
}
