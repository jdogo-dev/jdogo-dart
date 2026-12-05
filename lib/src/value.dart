/// The value model, errors, JSON bridge and equality.
///
/// Values are `null`, `bool`, `String`, `int`, `BigInt` (integers beyond 64 bits, kept exactly),
/// `double`, `List` and `Map<String, Object?>`. Maps keep their keys in insertion order, as Dart's
/// default `Map` does, so a decoded object comes back with its keys in the order they were written.
library;

import 'dart:convert';

import 'number.dart';

/// Every exception the JDogo readers throw: [JDogoFormatException] for invalid text and
/// [JDogoLimitException] for a safety limit. `on JDogoException` catches both.
abstract interface class JDogoException implements Exception {
  String get message;
}

/// Text that is not a valid JDogo document.
class JDogoFormatException extends FormatException implements JDogoException {
  JDogoFormatException(super.message, [super.source, super.offset]);

  @override
  String toString() => 'Invalid JDogo document at offset $offset: $message';
}

/// A document nested deeper, or holding more items, than the reader allows; or a value nested deeper
/// than the encoders write.
class JDogoLimitException implements JDogoException {
  JDogoLimitException(this.message);

  @override
  final String message;

  @override
  String toString() => message;
}

/// The default limits of every JDogo reader: 64 levels of nesting, 100,000 items in one list.
const int defaultMaxDepth = 64;
const int defaultMaxCollection = 100000;

/// The default number of characters a document may copy through column constants, dictionaries,
/// prefixes, suffixes and '^' cells (spec 2.3.2 section 8).
const int defaultMaxExpansion = 50000000;

/// Checks that [value] is in the value model and nested at most [limit] levels deep, and returns it
/// with its maps typed as `Map<String, Object?>`.
Object? normalize(Object? value, [int limit = defaultMaxDepth, int depth = 0]) {
  if (value == null || value is bool || value is String || value is int || value is double) {
    return value;
  }
  if (value is BigInt) return value.isValidInt ? value.toInt() : value;
  if (value is List || value is Map) {
    if (depth >= limit) {
      throw JDogoLimitException('Maximum recursion depth exceeded: ${depth + 1} > $limit');
    }
    if (value is List) {
      return [for (final e in value) normalize(e, limit, depth + 1)];
    }
    final out = <String, Object?>{};
    (value as Map).forEach((k, v) {
      if (k is! String) {
        throw ArgumentError.value(k, 'key', 'JDogo object keys must be strings');
      }
      out[k] = normalize(v, limit, depth + 1);
    });
    return out;
  }
  // A DateTime as ISO 8601, as its toJson() would be written by most Dart JSON code.
  if (value is DateTime) return value.toIso8601String();
  // Anything with a toJson() method (json_serializable classes, for example).
  try {
    // ignore: avoid_dynamic_calls
    return normalize((value as dynamic).toJson(), limit, depth);
  } on NoSuchMethodError {
    throw ArgumentError.value(value, 'value', 'cannot be written as JDogo');
  }
}

// ------------------------------------------------------------------ JSON bridge

/// Reads JSON text into the value model. Unlike `jsonDecode`, integers of any size are kept exactly
/// (as `int` or `BigInt`) and whole numbers written with a fraction (`5.0`) stay doubles.
Object? parseJson(String text) => _JsonReader(text).readDocument();

/// Writes a value as compact JSON, keys in order. NaN and infinities are written as null, as
/// JSON.stringify writes them.
String toJson(Object? value) {
  final b = StringBuffer();
  _writeJson(b, normalize(value, 100000));
  return b.toString();
}

void _writeJson(StringBuffer b, Object? v) {
  if (v == null) {
    b.write('null');
  } else if (v is String) {
    b.write(jsonEncode(v));
  } else if (v is double) {
    b.write(v.isFinite ? esNumber(v) : 'null');
  } else if (v is bool || v is int || v is BigInt) {
    b.write(v);
  } else if (v is List) {
    b.write('[');
    for (var i = 0; i < v.length; i++) {
      if (i > 0) b.write(',');
      _writeJson(b, v[i]);
    }
    b.write(']');
  } else if (v is Map) {
    b.write('{');
    var first = true;
    v.forEach((k, e) {
      if (!first) b.write(',');
      first = false;
      b
        ..write(jsonEncode(k))
        ..write(':');
      _writeJson(b, e);
    });
    b.write('}');
  }
}

class _JsonReader {
  _JsonReader(this.s);

  final String s;
  int p = 0;

  Object? readDocument() {
    final v = _value(0);
    _ws();
    if (p != s.length) throw FormatException('unexpected data after the JSON value', s, p);
    return v;
  }

  void _ws() {
    while (p < s.length && ' \t\r\n'.contains(s[p])) {
      p++;
    }
  }

  Object? _value(int depth) {
    if (depth > 1000) throw FormatException('JSON nested too deeply', s, p);
    _ws();
    if (p >= s.length) throw FormatException('unexpected end of JSON', s, p);
    final c = s[p];
    if (c == '{') {
      p++;
      final out = <String, Object?>{};
      _ws();
      if (s.startsWith('}', p)) {
        p++;
        return out;
      }
      while (true) {
        _ws();
        final k = _string();
        _ws();
        _expect(':');
        out[k] = _value(depth + 1);
        _ws();
        if (s.startsWith(',', p)) {
          p++;
          continue;
        }
        _expect('}');
        return out;
      }
    }
    if (c == '[') {
      p++;
      final out = <Object?>[];
      _ws();
      if (s.startsWith(']', p)) {
        p++;
        return out;
      }
      while (true) {
        out.add(_value(depth + 1));
        _ws();
        if (s.startsWith(',', p)) {
          p++;
          continue;
        }
        _expect(']');
        return out;
      }
    }
    if (c == '"') return _string();
    for (final (word, value) in const [('true', true), ('false', false), ('null', null)]) {
      if (s.startsWith(word, p)) {
        p += word.length;
        return value;
      }
    }
    final m = _number.matchAsPrefix(s, p);
    if (m == null) throw FormatException('unexpected character', s, p);
    p = m.end;
    return numberValue(m[0]!);
  }

  static final _number = RegExp(r'-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?');

  void _expect(String c) {
    if (!s.startsWith(c, p)) throw FormatException("expected '$c'", s, p);
    p++;
  }

  String _string() {
    final start = p;
    _expect('"');
    while (p < s.length && s[p] != '"') {
      p += s[p] == r'\' ? 2 : 1;
    }
    _expect('"');
    return jsonDecode(s.substring(start, p)) as String;
  }
}

/// A JSON number: an integer of any size (`int`, or `BigInt` beyond 64 bits), else a double.
/// Throws a [FormatException] when it is too large for a double.
Object numberValue(String tok) {
  if (isIntegerToken(tok)) return integerValue(tok);
  final d = double.parse(tok);
  if (d.isInfinite) throw FormatException('number out of range: ${_clip(tok)}');
  return d;
}

String _clip(String s) => s.length > 40 ? s.substring(0, 40) : s;

/// Reads `-?[0-9]+` (already checked) as an int, or as a BigInt when it does not fit in 64 bits.
Object integerValue(String tok) => int.tryParse(tok) ?? BigInt.parse(tok);

final _integer = RegExp(r'^-?[0-9]+$');

bool isIntegerToken(String s) => _integer.hasMatch(s);

// ------------------------------------------------------------------ equality

/// Whether [a] and [b] are the same JSON value: numbers compared by value (5 and 5.0 are equal, spec
/// 2.1 rule 5.2), maps by their keys in order and their values.
bool jdogoEquals(Object? a, Object? b) {
  if (a is List) {
    if (b is! List || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jdogoEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map) {
    if (b is! Map || a.length != b.length) return false;
    final ka = a.keys.toList(), kb = b.keys.toList();
    for (var i = 0; i < ka.length; i++) {
      if (ka[i] != kb[i] || !jdogoEquals(a[ka[i]], b[kb[i]])) return false;
    }
    return true;
  }
  if (isNumber(a) && isNumber(b)) return compareNumbers(a!, b!) == 0;
  return a == b;
}

bool isNumber(Object? v) => v is int || v is double || v is BigInt;

/// Orders two numbers exactly; 2 when one is NaN.
int compareNumbers(Object a, Object b) {
  if ((a is double && a.isNaN) || (b is double && b.isNaN)) return 2;
  if (a is double && b is double) return a == b ? 0 : (a < b ? -1 : 1);
  if (a is double) return _compareWithInteger(a, _big(b));
  if (b is double) return -_compareWithInteger(b, _big(a));
  return _big(a).compareTo(_big(b));
}

BigInt _big(Object v) => v is BigInt ? v : BigInt.from(v as int);

/// An integer and a double compare as doubles: the double 1.00000000000001e17 is written as the digits
/// 100000000000001000 (spec 2.3 rule 1.3), which read back as an integer that rounds to that same double.
int _compareWithInteger(double d, BigInt i) {
  if (d.isInfinite) return d > 0 ? 1 : -1; // beyond every integer, even one too large for a double
  final x = i.toDouble();
  return d == x ? 0 : (d < x ? -1 : 1);
}
