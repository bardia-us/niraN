import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_custom_profile.dart';
import 'package:niran/platform/windows/windows_custom_preflight.dart';

void main() {
  test(
    'packaged Xray validates runtime and rejects invalid JSON graph before launch without exposing credentials',
    () async {
      final dir = await Directory.systemTemp.createTemp('niran-preflight-');
      addTearDown(() => dir.delete(recursive: true));
      final codec = const WindowsCustomProfileCodec();
      for (final valid in [true, false]) {
        final profile = codec.fromJsonPayload(
          jsonEncode({
            'inbounds': [
              {
                'protocol': 'socks',
                'tag': 'entry',
                'listen': '127.0.0.1',
                'port': 1080,
              },
            ],
            'outbounds': [
              {'protocol': valid ? 'freedom' : 'unsupported-private-value'},
            ],
          }),
          name: 'Fixture',
        );
        final call = preflightWindowsCustomProfile(
          profile: profile,
          socksPort: 42001,
          httpPort: 42002,
          executableDirectory:
              '${Directory.current.path}/build/windows/x64/runner/Release',
          privateDirectory: dir.path,
        );
        if (valid) {
          await call;
        } else {
          await expectLater(
            call,
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'private output omitted',
                isNot(contains('unsupported-private-value')),
              ),
            ),
          );
        }
      }
      expect(await Directory('${dir.path}/preflight').list().isEmpty, true);
    },
  );
}
