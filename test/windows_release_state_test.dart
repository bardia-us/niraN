import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/windows_release_state.dart';

void main() {
  late Directory directory;
  late File ledger;
  late WindowsReleaseState state;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('niran-release-');
    addTearDown(() => directory.delete(recursive: true));
    ledger = File('${directory.path}/release-state.json');
    state = WindowsReleaseState(directory: directory);
  });

  test(
    'fresh install records the build before returning its only claim',
    () async {
      expect(await state.claimWhatsNew('0.4.1+23'), isTrue);
      expect(
        jsonDecode(await ledger.readAsString())['seen_version'],
        '0.4.1+23',
      );
      expect(
        await WindowsReleaseState(
          directory: directory,
        ).claimWhatsNew('0.4.1+23'),
        isFalse,
      );
    },
  );

  test('old state with an interrupted upgrade still shows once', () async {
    await ledger.writeAsString(
      jsonEncode({
        'installed_version': '0.4.1+23',
        'seen_version': '0.4.1+22',
        'upgraded_from_version': '0.4.1+22',
      }),
    );
    expect(await state.claimWhatsNew('0.4.1+23'), isTrue);
    expect(await state.claimWhatsNew('0.4.1+23'), isFalse);
  });

  test(
    'already seen legacy builds stay seen, including across downgrade',
    () async {
      await ledger.writeAsString(
        jsonEncode({
          'installed_version': '0.4.1+23',
          'seen_version': '0.4.1+23',
        }),
      );
      expect(await state.claimWhatsNew('0.4.1+23'), isFalse);
      expect(await state.claimWhatsNew('0.4.1+22'), isFalse);
      expect(await state.claimWhatsNew('0.4.1+23'), isFalse);
      expect(await state.claimWhatsNew('0.4.1+24'), isTrue);
    },
  );

  test('simultaneous claims across instances have a single winner', () async {
    final claims = await Future.wait([
      state.claimWhatsNew('0.4.1+23'),
      WindowsReleaseState(directory: directory).claimWhatsNew('0.4.1+23'),
    ]);
    expect(claims, [true, false]);
  });

  test(
    'failed commit preserves the ledger and the claim can be retried',
    () async {
      await ledger.writeAsString(jsonEncode({'seen_version': '0.4.1+22'}));
      final blocked = await Directory('${ledger.path}.tmp').create();
      await expectLater(
        state.claimWhatsNew('0.4.1+23'),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        jsonDecode(await ledger.readAsString())['seen_version'],
        '0.4.1+22',
      );
      await blocked.delete();
      expect(await state.claimWhatsNew('0.4.1+23'), isTrue);
    },
  );
}
