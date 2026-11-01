import 'dart:async';
import 'dart:io';
import 'windows_custom_profile.dart';
import 'windows_custom_runtime_config.dart';

/// Validate with the packaged core before replacing a working connection.
Future<void> preflightWindowsCustomProfile({
  required WindowsCustomProfile profile,
  required int socksPort,
  required int httpPort,
  required String executableDirectory,
  required String privateDirectory,
}) async {
  if (profile.kind != 'json') return;
  final executable = File(
    '$executableDirectory/${profile.engine == 'xray' ? 'xray/xray.exe' : 'sing-box/sing-box.exe'}',
  );
  if (!await executable.exists()) {
    throw const FileSystemException('Bundled custom profile core is missing');
  }
  final parent = await Directory(
    '$privateDirectory/preflight',
  ).create(recursive: true);
  final temporary = await parent.createTemp('config-');
  Process? process;
  try {
    final text = const WindowsCustomRuntimeConfig().build(
      profile: profile,
      socksPort: socksPort,
      httpPort: httpPort,
      cacheDirectory: temporary.path,
    );
    final file = File('${temporary.path}/config.json');
    await file.writeAsString(text, flush: true);
    process = await Process.start(
      executable.path,
      profile.engine == 'xray'
          ? ['run', '-test', '-config', file.path]
          : ['check', '--config', file.path],
      workingDirectory: executable.parent.path,
      runInShell: false,
      includeParentEnvironment: false,
      environment: {
        if (Platform.environment['SystemRoot'] != null)
          'SystemRoot': Platform.environment['SystemRoot']!,
      },
    );
    // Never expose core output: it may echo private configuration values.
    final stdoutDone = process.stdout.drain<void>();
    final stderrDone = process.stderr.drain<void>();
    final code = await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        process?.kill();
        throw TimeoutException('Custom profile validation timed out');
      },
    );
    await Future.wait([
      stdoutDone,
      stderrDone,
    ]).timeout(const Duration(seconds: 2));
    if (code != 0) {
      throw const FormatException(
        'Custom profile is not supported by the bundled core',
      );
    }
  } finally {
    if (process != null) {
      process.kill();
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } on Object {
        /* owned child already stopped */
      }
    }
    try {
      await temporary.delete(recursive: true);
    } on Object {
      /* preserve private file until handle closes */
    }
  }
}
