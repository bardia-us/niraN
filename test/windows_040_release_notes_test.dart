import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/update_checker.dart';

void main() {
  testWidgets('bundled 0.4.2 notes are bilingual and offline', (tester) async {
    final notes = await HttpOverrides.runZoned(
      () => loadBundledReleaseNotes('0.4.2+24'),
      createHttpClient: (_) => throw StateError('Notes must work offline'),
    );
    expect(notes.forLanguage('en'), contains('Private feedback'));
    expect(notes.forLanguage('fa'), contains('بازخورد خصوصی'));
  });

  testWidgets(
    'local 0.4.0 notes are bilingual without requiring a published release',
    (tester) async {
      final notes = await HttpOverrides.runZoned(
        () => const GitHubUpdateChecker().releaseNotes('0.4.0+14'),
        createHttpClient: (_) =>
            throw StateError('Own release notes must work offline'),
      );
      expect(notes.english, contains('0.4.0'));
      expect(notes.english, contains('26.7.28'));
      expect(notes.persian, contains('ساب'));
      expect(notes.english, isNot(contains('## فارسی')));
    },
  );
}
