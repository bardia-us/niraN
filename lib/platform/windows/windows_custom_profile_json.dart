import 'dart:convert';

/// Validates before decoding so duplicate keys and malformed Unicode cannot
/// acquire different meanings in Dart and the native cores.
abstract final class WindowsProfileJson {
  static Object? decode(String text, {required int maxBytes}) {
    if (text.length > maxBytes || utf8.encode(text).length > maxBytes) {
      throw const FormatException('Profile JSON exceeds size limit');
    }
    _Scanner(text).validate();
    try {
      return jsonDecode(text);
    } on Object {
      throw const FormatException('Invalid profile JSON');
    }
  }

  static Map<String, dynamic> object(String text, {required int maxBytes}) {
    final value = decode(text, maxBytes: maxBytes);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Profile must be a JSON object');
    }
    return value;
  }
}

final class _Scanner {
  _Scanner(this.text);
  final String text;
  var i = 0;
  static final _number = RegExp(
    r'-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?',
  );
  Never invalid() => throw const FormatException('Invalid profile JSON');
  void whitespace() {
    while (i < text.length &&
        const [32, 9, 10, 13].contains(text.codeUnitAt(i))) {
      i++;
    }
  }

  bool take(String char) {
    whitespace();
    if (i < text.length && text[i] == char) {
      i++;
      return true;
    }
    return false;
  }

  void validate() {
    value(0);
    whitespace();
    if (i != text.length) invalid();
  }

  void value(int depth) {
    if (depth > 64) invalid();
    whitespace();
    if (i >= text.length) invalid();
    switch (text[i]) {
      case '{':
        i++;
        final keys = <String>{};
        if (take('}')) return;
        do {
          whitespace();
          if (!keys.add(string()) || !take(':')) invalid();
          value(depth + 1);
        } while (take(','));
        if (!take('}')) invalid();
      case '[':
        i++;
        if (take(']')) return;
        do {
          value(depth + 1);
        } while (take(','));
        if (!take(']')) invalid();
      case '"':
        string();
      case 't':
        literal('true');
      case 'f':
        literal('false');
      case 'n':
        literal('null');
      default:
        final match = _number.matchAsPrefix(text, i);
        if (match == null || !double.parse(match[0]!).isFinite) invalid();
        i = match.end;
    }
  }

  void literal(String token) {
    if (!text.startsWith(token, i)) invalid();
    i += token.length;
  }

  String string() {
    final start = i;
    if (i >= text.length || text[i++] != '"') invalid();
    while (i < text.length) {
      final char = text.codeUnitAt(i++);
      if (char == 34) {
        final decoded = jsonDecode(text.substring(start, i)) as String;
        for (var p = 0; p < decoded.length; p++) {
          final unit = decoded.codeUnitAt(p);
          if (unit >= 0xd800 && unit <= 0xdbff) {
            if (++p >= decoded.length) invalid();
            final low = decoded.codeUnitAt(p);
            if (low < 0xdc00 || low > 0xdfff) invalid();
          } else if (unit >= 0xdc00 && unit <= 0xdfff) {
            invalid();
          }
        }
        return decoded;
      }
      if (char < 32) invalid();
      if (char == 92) {
        if (i >= text.length) invalid();
        final escape = text[i++];
        if (escape == 'u') {
          if (i + 4 > text.length ||
              !RegExp(r'^[0-9a-fA-F]{4}$').hasMatch(text.substring(i, i + 4))) {
            invalid();
          }
          i += 4;
        } else if (!const [
          '"',
          '\\',
          '/',
          'b',
          'f',
          'n',
          'r',
          't',
        ].contains(escape)) {
          invalid();
        }
      }
    }
    invalid();
  }
}
