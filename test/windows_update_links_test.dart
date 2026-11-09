import 'package:flutter_test/flutter_test.dart';
import 'package:niran/core/update_checker.dart';

void main() {
  test('accepts the official Windows repository and release URLs', () {
    expect(isOfficialWindowsProjectUrl(Uri.parse(nirangRepositoryUrl)), isTrue);
    expect(
      isOfficialWindowsReleaseUrl(Uri.parse(nirangRepositoryUrl)),
      isFalse,
    );
    expect(
      isOfficialWindowsReleaseUrl(Uri.parse(nirangLatestReleaseUrl)),
      isTrue,
    );
    expect(
      isOfficialWindowsReleaseUrl(
        Uri.parse('$nirangRepositoryUrl/releases/tag/v0.4.2'),
      ),
      isTrue,
    );
  });

  test('rejects outside hosts, paths, and unusual GitHub authorities', () {
    for (final value in [
      'http://github.com/bardia-us/niraN',
      'https://github.com.evil.test/bardia-us/niraN/releases/latest',
      'https://somebody@github.com/bardia-us/niraN/releases/latest',
      'https://github.com:444/bardia-us/niraN/releases/latest',
      'https://github.com/other/niraN/releases/latest',
      'https://github.com/bardia-us/niraNG/releases/latest',
      'https://github.com/bardia-us/niraN/issues',
    ]) {
      expect(
        isOfficialWindowsProjectUrl(Uri.parse(value)),
        isFalse,
        reason: value,
      );
    }
  });
}
