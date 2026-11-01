import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/update_checker.dart';

void main() {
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
