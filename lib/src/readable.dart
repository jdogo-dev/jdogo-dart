/// The readable encoder (Java DocCodec.encodeLegibleKeys, Python encode_readable, TypeScript
/// encodeReadable): full key names and values, no differences, dictionaries or ditto marks. Columns may
/// still hoist a shared prefix or suffix, and wide sparse rows use '@:' record lines (spec 2.3 rule 3.2).
/// Every reader decodes it.
library;

import 'encoder.dart';
import 'number.dart';
import 'text.dart';
import 'value.dart';

const _sparseMinColumns = 8;
const _sparseMaxFill = 0.5;
const _promptMissingShare = 0.2;
const _promptHybridMaxGrowth = 1.5;
const _uniformSampleRows = 64;

final _isoDateTime = RegExp(r'^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})?)?$');
final _hybridName = RegExp(r'^[A-Za-z_][A-Za-z0-9_.\-]*$');
final numberToken = RegExp(r'^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$');

class _Opts {
  _Opts({required this.nest, required this.question});

  final bool nest;
  final String? question;
  bool sawNested = false;
}

// ------------------------------------------------------------------ values

void appendReadable(StringBuffer b, Object? v, bool inWrap, bool top) {
  if (v is double) {
    b.write(javaDouble(v));
  } else if (v is List) {
    b.write('[');
    for (var i = 0; i < v.length; i++) {
      if (i > 0) b.write(',');
      appendReadable(b, v[i], inWrap, false);
    }
    b.write(']');
  } else if (v is Map) {
    b.write('{');
    var first = true;
    v.forEach((k, e) {
      if (!first) b.write(',');
      first = false;
      b
        ..write(writeKey(k as String))
        ..write(':');
      appendReadable(b, e, inWrap, false);
    });
    b.write('}');
  } else {
    appendInline(b, v, inWrap, top); // null, booleans, integers and strings as in compact documents
  }
}

String _readableInline(Object? v, bool inWrap, bool top) {
  final b = StringBuffer();
  appendReadable(b, v, inWrap, top);
  return b.toString();
}

/// java.util.Objects.equals for parsed JSON: 1 and 1.0 differ, NaN equals NaN, 0.0 and -0.0 differ,
/// and maps compare by keys regardless of order.
bool _javaEquals(Object? a, Object? b) {
  if (a is double) {
    if (b is! double) return false;
    return a.isNaN ? b.isNaN : a == b && a.isNegative == b.isNegative;
  }
  if (a is int || a is BigInt) return (b is int || b is BigInt) && compareNumbers(a!, b!) == 0;
  if (a is List) {
    if (b is! List || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_javaEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map) {
    if (b is! Map || a.length != b.length) return false;
    return a.keys.every((k) => b.containsKey(k) && _javaEquals(a[k], b[k]));
  }
  return a.runtimeType == b.runtimeType && a == b;
}

// ------------------------------------------------------------------ shape

/// The column order, and whether every row has exactly those keys in that order; null if rows disagree.
(List<String>, bool)? _keyShape(List<Row> maps) {
  if (maps.isEmpty) return (const [], true);
  final first = maps[0].keys.toList();
  bool sameKeys(Row m) {
    if (m.length != first.length) return false;
    var i = 0;
    for (final k in m.keys) {
      if (k != first[i++]) return false;
    }
    return true;
  }

  if (maps.skip(1).every(sameKeys)) return (first, true);
  final order = columnOrder(maps);
  return order == null ? null : (order, false);
}

List<Field>? _fields(List<Row> maps, _Opts o) {
  final shape = _keyShape(maps);
  return shape == null ? null : _fieldsShape(maps, o, shape.$1, shape.$2);
}

List<Field>? _fieldsShape(List<Row> maps, _Opts o, List<String> keys, bool uniform) {
  if (keys.isEmpty) return null;
  // Uniform rows: column forms come from a sample, then are checked against the other rows.
  final sample = uniform && maps.length > _uniformSampleRows ? _uniformSampleRows : maps.length;
  final out = <Field>[];
  for (var i = 0; i < keys.length; i++) {
    final k = keys[i];
    final f = _field(k, maps.take(sample).toList(), o, i == 0);
    for (final m in maps.skip(sample)) {
      final v = m[k];
      if (f.kind == Kind.constant && !_javaEquals(f.constVal, v)) {
        f
          ..kind = Kind.any
          ..constVal = null;
        break;
      }
      if (f.kind == Kind.affix && (v is! String || !v.startsWith(f.prefix) || !v.endsWith(f.suffix))) {
        f
          ..kind = Kind.any
          ..prefix = ''
          ..suffix = '';
        break;
      }
    }
    out.add(f);
  }
  collapseGuard(out, keys, maps, compact: false);
  return out;
}

Field _field(String name, List<Row> rows, _Opts o, bool isFirst) {
  var hasAbsent = false, hasNull = false, complex = false, seen = false;
  final present = <Object?>[], nonNull = <Object?>[];
  for (final m in rows) {
    if (!m.containsKey(name)) {
      hasAbsent = true;
      continue;
    }
    final v = m[name];
    present.add(v);
    if (v == null) {
      hasNull = true;
      continue;
    }
    nonNull.add(v);
    if (!seen) {
      seen = true;
      complex = v is List || v is Map;
    }
  }
  final f = Field(name);
  if (!complex && o.nest) {
    if (!hasAbsent && rows.length >= 2) _optimize(f, present, o, isFirst);
    return f;
  }
  if (o.nest && nonNull.isNotEmpty) {
    final objs = asRows(nonNull);
    if (objs != null) {
      final sub = _fields(objs, o);
      if (sub != null && sub.isNotEmpty) {
        o.sawNested = true;
        return f
          ..kind = Kind.obj
          ..sub = sub
          ..wrapped = hasAbsent || hasNull;
      }
    } else if (nonNull.every((v) => v is List)) {
      final items = <Row>[];
      var nullItem = false, bad = false;
      for (final e in nonNull.expand((v) => v as List)) {
        if (e == null) {
          nullItem = true;
        } else if (e is Map) {
          items.add(e.cast<String, Object?>());
        } else {
          bad = true;
          break;
        }
      }
      if (!bad && items.isNotEmpty) {
        final sub = _fields(items, o);
        if (sub != null && sub.isNotEmpty) {
          o.sawNested = true;
          return f
            ..kind = Kind.arr
            ..sub = sub
            ..wrapped = nullItem || cellCount(sub) <= 1;
        }
      }
    }
  }
  if (!hasAbsent && present.length >= 2) _optimize(f, present, o, isFirst);
  return f;
}

// ------------------------------------------------------------------ prefixes and suffixes

int _tokens(String s) {
  if (s.isEmpty) return 0;
  final t = tokenEstimate(s);
  return t < 1 ? 1 : t;
}

int _stringCost(String s) => s.isEmpty ? 1 : _tokens(s) + (needsQuoteRaw(s, false, false) ? 2 : 0);

bool _isIdentifierColumn(String name, List<String> vals, bool isFirst) {
  final lower = name.toLowerCase();
  if (const {'id', 'key', 'uuid', 'ref', 'sku'}.contains(lower) ||
      const ['_id', '_key', '_uuid', '_ref'].any(lower.endsWith)) {
    return true;
  }
  return isFirst && vals.isNotEmpty && vals.toSet().length == vals.length;
}

bool _letterOrDigitUnit(int u) => isLetter16(u) || isDigit16(u);

/// Whether the question quotes one of the values as a whole word; such columns stay verbatim so a
/// model can match them.
bool _quotedByQuestion(List<String> vals, String? question) {
  if (question == null || question.isEmpty) return false;
  final seen = <String>{};
  for (final s in vals) {
    if (s.length < 2 || !seen.add(s)) continue;
    for (var at = question.indexOf(s); at >= 0; at = question.indexOf(s, at + 1)) {
      final end = at + s.length;
      final leftOk = at == 0 || !_letterOrDigitUnit(question.codeUnitAt(at - 1));
      final rightOk = end == question.length || !_letterOrDigitUnit(question.codeUnitAt(end));
      if (leftOk && rightOk) return true;
    }
    if (seen.length > 2000) break;
  }
  return false;
}

final _bareNumber = RegExp(r'^[0-9.+\-]*[0-9][0-9.+\-]*$');

String _inner(String s, String pfx, String sfx) => s.substring(pfx.length, s.length - sfx.length);

/// Whether removing the affixes leaves a bare number in at least half the values. Models then read the
/// column as numbers, so the affix is not hoisted.
bool _strippingLeavesBareNumbers(List<String> vals, String pfx, String sfx) {
  final need = pfx.length + sfx.length;
  final numeric = vals.where((s) => s.length >= need && _bareNumber.hasMatch(_inner(s, pfx, sfx))).length;
  return vals.isNotEmpty && numeric * 2 >= vals.length;
}

void _optimize(Field f, List<Object?> vals, _Opts o, bool isFirst) {
  f.trimIntegral = true;
  final first = vals[0];
  if (vals.every((v) => _javaEquals(first, v))) {
    f
      ..kind = Kind.constant
      ..constVal = first;
    return;
  }
  if (!vals.every((v) => v is String)) return;
  final strs = vals.cast<String>();
  // Dates and timestamps stay whole: a model compares them with the times a question names.
  final ident = _isIdentifierColumn(f.name, strs, isFirst) ||
      _quotedByQuestion(strs, o.question) ||
      strs.every(_isoDateTime.hasMatch);
  if (ident || strs.length < 3) return;
  var pfx = snapPrefix(strs);
  var sfx = snapSuffix(strs, pfx.length);
  if ((pfx.isNotEmpty || sfx.isNotEmpty) && _strippingLeavesBareNumbers(strs, pfx, sfx)) {
    if (sfx.isNotEmpty && !_strippingLeavesBareNumbers(strs, '', sfx)) {
      pfx = '';
    } else if (pfx.isNotEmpty && sfx.isNotEmpty && !_strippingLeavesBareNumbers(strs, pfx, '')) {
      sfx = '';
    } else {
      pfx = sfx = '';
    }
  }
  if (pfx.length < 2 && sfx.length < 2) return;
  final plain = strs.fold(0, (a, s) => a + _stringCost(s));
  var cost = (pfx.isNotEmpty ? _tokens(writeAffix(pfx)) + 1 : 0) + (sfx.isNotEmpty ? _tokens(writeAffix(sfx)) + 1 : 0);
  for (final s in strs) {
    cost += _stringCost(_inner(s, pfx, sfx));
  }
  if (cost < plain * 0.95) {
    f
      ..kind = Kind.affix
      ..prefix = pfx
      ..suffix = sfx;
  }
}

// ------------------------------------------------------------------ writers

void _writeSpecs(StringBuffer b, List<Field> fields) {
  for (var i = 0; i < fields.length; i++) {
    if (i > 0) b.write(',');
    final f = fields[i];
    b.write(writeKey(f.name));
    switch (f.kind) {
      case Kind.obj || Kind.arr:
        b
          ..write(f.kind == Kind.arr ? '[]' : '')
          ..write(f.wrapped ? '?{' : '{');
        _writeSpecs(b, f.sub);
        b.write('}');
      case Kind.constant:
        b.write('=');
        appendReadable(b, f.constVal, false, false);
      case Kind.affix:
        if (f.prefix.isNotEmpty) b.write('^${writeAffix(f.prefix)}');
        if (f.suffix.isNotEmpty) b.write('\$${writeAffix(f.suffix)}');
      default:
    }
  }
}

String _writeLeaf(Field f, Object? v, bool inWrap) {
  if (f.kind == Kind.affix) {
    if (v is! String) return '~';
    if (f.prefix.length + f.suffix.length > v.length) return writeRawString(v, inWrap);
    final mid = _inner(v, f.prefix, f.suffix);
    // A bare leading '~' or '^' reads as null or ditto (spec 2.3 rule 7.2).
    if (mid.startsWith('~') || mid.startsWith('^')) return quote(mid);
    return writeRawString(mid, inWrap);
  }
  if (v is double && f.trimIntegral && wholeUnder1e15(v) && !(v == 0 && v.isNegative)) {
    return '${v.toInt()}';
  }
  return _readableInline(v, inWrap, false);
}

bool _writeFields(StringBuffer b, List<Field> fields, Row? m, bool started, bool inWrap) {
  for (final f in fields) {
    if (f.kind == Kind.constant) continue;
    final present = m != null && m.containsKey(f.name);
    final v = present ? m[f.name] : null;
    if (f.kind == Kind.obj && !f.wrapped) {
      started = _writeFields(b, f.sub, (v as Map?)?.cast<String, Object?>(), started, inWrap);
      continue;
    }
    if (started) b.write(',');
    started = true;
    if (!present) continue;
    if ((f.kind == Kind.obj || f.kind == Kind.arr) && v == null) {
      b.write('~');
      continue;
    }
    if (f.kind == Kind.obj) {
      b.write('(');
      _writeFields(b, f.sub, (v as Map).cast<String, Object?>(), false, true);
      b.write(')');
    } else if (f.kind == Kind.arr) {
      b.write('[');
      final items = v as List;
      for (var i = 0; i < items.length; i++) {
        if (i > 0) b.write(';');
        final e = (items[i] as Map?)?.cast<String, Object?>();
        if (!f.wrapped) {
          _writeFields(b, f.sub, e, false, inWrap);
        } else if (e == null) {
          b.write('~');
        } else {
          b.write('(');
          _writeFields(b, f.sub, e, false, true);
          b.write(')');
        }
      }
      b.write(']');
    } else {
      b.write(_writeLeaf(f, v, inWrap));
    }
  }
  return started;
}

String? _table(String lead, List<Field> fields, List<Row> rows, List<String>? keys, bool uniform) {
  final b = StringBuffer(lead);
  _writeSpecs(b, fields);
  final flat = fields.every((f) => f.kind != Kind.obj && f.kind != Kind.arr);
  if (flat && keys == null && uniform) {
    final live = fields.where((f) => f.kind != Kind.constant).toList();
    for (final m in rows) {
      b
        ..write('\n')
        ..write(live.map((f) => _writeLeaf(f, m[f.name], false)).join(','));
    }
    return b.toString();
  }
  for (var r = 0; r < rows.length; r++) {
    b.write('\n');
    final mark = b.length;
    var started = false;
    if (keys != null) {
      b.write(writeRawString(keys[r], false));
      started = true;
    }
    _writeFields(b, fields, rows[r], started, false);
    if (b.length == mark) return null;
  }
  return b.toString();
}

String? _encodeWith(Object? v, _Opts o) {
  if (v is List) {
    if (v.isEmpty) return null;
    final maps = asRows(v);
    if (maps != null) {
      final shape = _keyShape(maps);
      if (shape == null || shape.$1.isEmpty) return null;
      final fields = _fieldsShape(maps, o, shape.$1, shape.$2);
      if (fields == null || cellCount(fields) == 0) return null;
      return _table('@', fields, maps, null, shape.$2);
    }
    if (v.length >= 2 && v.every((e) => e is List)) {
      return encodeMatrix(v, (b, x) => appendReadable(b, x, false, false));
    }
    return null;
  }
  if (v is Map) {
    if (v.isEmpty) return null;
    final row = v.cast<String, Object?>();
    if (row.length >= 2) {
      final maps = asRows(row.values.toList());
      final shape = maps == null ? null : _keyShape(maps);
      if (shape != null && shape.$1.isNotEmpty) {
        final fields = _fieldsShape(maps!, o, shape.$1, shape.$2);
        if (fields != null && cellCount(fields) > 0) {
          return _table('@{}', fields, maps, row.keys.toList(), shape.$2);
        }
      }
    }
    final shape = _keyShape([row]);
    if (shape == null || shape.$1.isEmpty) return null;
    final fields = _fieldsShape([row], o, shape.$1, shape.$2);
    if (fields == null || cellCount(fields) == 0) return null;
    return _table('@=', fields, [row], null, shape.$2);
  }
  return null;
}

// ------------------------------------------------------------------ record lines ('@:')

bool _isHybridScalar(Object? v) => v == null || v is String || v is num || v is BigInt || v is bool;

String _writeHybridScalar(Object? v) {
  if (v == null) return '~';
  if (v is bool || v is int || v is BigInt) return '$v';
  if (v is double) {
    if (!v.isFinite) return 'null';
    if (wholeUnder1e15(v)) return '${v.toInt()}';
    return javaDouble(v); // a fraction keeps its leading zero: 0.5 reads as a number (spec 2.3 rule 7.4)
  }
  final s = v as String;
  final bare = s.isNotEmpty &&
      !const {'~', 'true', 'false'}.contains(s) &&
      !numberToken.hasMatch(s) &&
      !s.startsWith('{') &&
      !s.startsWith('[') &&
      !s.codeUnits.any((c) => c <= 0x20 || c == 0x2C || c == 0x3D || c == 0x22 || c == 0x5C);
  return bare ? s : quote(s);
}

/// A list of objects whose union of keys is wide (8 or more) and mostly (over 50%) absent per row.
bool _isWideSparse(List<Row> rows) {
  if (rows.length < 2) return false;
  final keys = <String>{};
  var present = 0;
  for (final r in rows) {
    keys.addAll(r.keys);
    present += r.length;
  }
  return keys.length >= _sparseMinColumns && present < _sparseMaxFill * keys.length * rows.length;
}

/// 5 or more objects, 3 or more field names, one missing from at least 20% of the rows.
bool _hasMissingColumn(List<Row> rows) {
  if (rows.length < 5) return false;
  final counts = <String, int>{};
  for (final r in rows) {
    for (final k in r.keys) {
      counts[k] = (counts[k] ?? 0) + 1;
    }
  }
  return counts.length >= 3 && counts.values.any((c) => rows.length - c >= _promptMissingShare * rows.length);
}

/// '@:' and the leading fields every row has, then one row per line: those as CSV, every other field
/// as ' name=value'.
String? _encodeHybrid(List<Row> rows) {
  List<String>? dense;
  for (final m in rows) {
    final prefix = <String>[];
    for (final MapEntry(key: k, value: val) in m.entries) {
      if (!_hybridName.hasMatch(k)) return null;
      if (dense != null && prefix.length >= dense.length) continue;
      if (dense != null && dense[prefix.length] != k) break;
      if (!_isHybridScalar(val)) break;
      prefix.add(k);
    }
    if (dense == null) {
      dense = prefix;
    } else if (prefix.length < dense.length) {
      dense = dense.sublist(0, prefix.length);
    }
  }
  final d = dense ?? const <String>[];
  if (d.isEmpty && rows.any((m) => m.isEmpty)) return null;
  if (rows.any((m) => !m.keys.every(_hybridName.hasMatch))) return null;
  final b = StringBuffer('@:${d.join(',')}');
  for (final m in rows) {
    b.write('\n');
    var i = 0;
    for (final MapEntry(key: k, value: val) in m.entries) {
      if (i < d.length) {
        if (i > 0) b.write(',');
        b.write(_writeHybridScalar(val));
      } else {
        if (i > 0) b.write(' ');
        b.write('$k=');
        if (_isHybridScalar(val)) {
          b.write(_writeHybridScalar(val));
        } else {
          appendReadable(b, val, false, false);
        }
      }
      i++;
    }
  }
  return b.toString();
}

// ------------------------------------------------------------------ entry point

String encodeReadableText(Object? v, {String? question, bool denseRows = false}) {
  final nested = _Opts(nest: true, question: question);
  var res = _encodeWith(v, nested);
  if (res == null || nested.sawNested) {
    final flat = _encodeWith(v, _Opts(nest: false, question: question));
    if (flat != null && (res == null || flat.length <= res.length)) res = flat;
  }
  final rows = v is List ? asRows(v) : null;
  if (rows != null && rows.length >= 2 && (res == null || (!denseRows && res.startsWith('@') && _isWideSparse(rows)))) {
    final hybrid = _encodeHybrid(rows);
    if (hybrid != null) return hybrid;
  }
  if (!denseRows &&
      res != null &&
      res.startsWith('@') &&
      !res.startsWith('@:') &&
      rows != null &&
      _hasMissingColumn(rows)) {
    final hybrid = _encodeHybrid(rows);
    if (hybrid != null && hybrid.length <= _promptHybridMaxGrowth * res.length) return hybrid;
  }
  return res ?? _readableInline(v, false, true);
}
