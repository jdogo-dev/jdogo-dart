/// The compact encoder: the lossless document format, byte for byte the same as the Java, Python and
/// TypeScript SDKs write it (spec 2.3).
library;

import 'number.dart';
import 'text.dart';
import 'time_column.dart';

enum Kind {
  any,
  obj, // nested object: name{...} or name?{...} (wrapped)
  arr, // list of objects: name[]{...} or name[]?{...} (wrapped)
  constant, // name=value: the same value in every row
  dict, // name@a;b;c: rows hold indexes
  affix, // name^prefix$suffix, with '+' when the middle is an integer difference
  delta, // name+: integer differences
  time, // name+t / name+t3: timestamp differences (spec 2.2)
}

class Field {
  Field(this.name);

  final String name;
  Kind kind = Kind.any;
  List<Field> sub = const [];
  bool wrapped = false;
  Object? constVal;
  List<String> dict = const [];
  Map<String, int> dictIndex = const {};
  String prefix = '';
  String suffix = '';
  bool delta = false;
  int timeUnit = unitSeconds;

  /// Readable encoder: write whole doubles in this column as integers.
  bool trimIntegral = false;

  // Running state while a table is written or read.
  int? prev;
  Object? prevVal;

  // Copy sizes (spec 2.3.2 rule 8.1): the text as written of the constant, each dictionary entry, the
  // prefix plus suffix, and the cell that a '^' repeats.
  int constSize = 0;
  List<int> dictSizes = const [];
  int affixSize = 0;
  int prevSize = 0;

  void reset() {
    prev = null;
    prevVal = null;
    prevSize = 0;
    for (final f in sub) {
      f.reset();
    }
  }

  /// The difference from the previous running value (the value itself on the first row).
  int nextDiff(int cur) {
    final diff = prev == null ? cur : cur - prev!;
    prev = cur;
    return diff;
  }
}

class _Opts {
  _Opts({required this.nest, required this.timeDeltas});

  final bool nest;
  final bool timeDeltas;
  bool sawNested = false;
}

typedef Row = Map<String, Object?>;

// ------------------------------------------------------------------ inline values

String writeInline(Object? v, bool inWrap, bool top) {
  final b = StringBuffer();
  appendInline(b, v, inWrap, top);
  return b.toString();
}

void appendInline(StringBuffer b, Object? v, bool inWrap, bool top) {
  if (v == null) {
    b.write('~');
  } else if (v is String) {
    b.write(writeString(v, inWrap, top));
  } else if (v is double) {
    b.write(compactDouble(v));
  } else if (v is bool || v is int || v is BigInt) {
    b.write(v);
  } else if (v is List) {
    b.write('[');
    for (var i = 0; i < v.length; i++) {
      if (i > 0) b.write(',');
      appendInline(b, v[i], inWrap, false);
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
      appendInline(b, e, inWrap, false);
    });
    b.write('}');
  }
}

// ------------------------------------------------------------------ equality as the Java codec sees it

/// Same type and same value: 0 and 0.0 differ, as do 0.0 and -0.0; NaN equals nothing.
bool sameValue(Object? a, Object? b) {
  if (a is double) return b is double && a == b && a.isNegative == b.isNegative;
  if (a is int) return b is int && a == b;
  if (a is List || a is Map) return false;
  return a.runtimeType == b.runtimeType && a == b;
}

/// [sameValue] for lists and maps too, with keys in the same order.
bool deepSame(Object? a, Object? b) {
  if (a is List) {
    if (b is! List || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepSame(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map) {
    if (b is! Map || a.length != b.length) return false;
    final ka = a.keys.toList(), kb = b.keys.toList();
    for (var i = 0; i < ka.length; i++) {
      if (ka[i] != kb[i] || !deepSame(a[ka[i]], b[kb[i]])) return false;
    }
    return true;
  }
  return sameValue(a, b);
}

// ------------------------------------------------------------------ schema builder

int cellCount(List<Field> fields) {
  var n = 0;
  for (final f in fields) {
    if (f.kind == Kind.constant) continue;
    n += f.kind == Kind.obj && !f.wrapped ? cellCount(f.sub) : 1;
  }
  return n;
}

/// One column order that keeps every row's own key order, as the Java codec does: a topological sort
/// of "a comes before b" taken from each row, ties broken by first appearance. Null if rows disagree.
List<String>? columnOrder(List<Row> maps) {
  final firstSeen = <String, int>{};
  final succ = <String, Set<String>>{};
  final indeg = <String, int>{};
  for (final m in maps) {
    String? prev;
    for (final k in m.keys) {
      if (!firstSeen.containsKey(k)) {
        firstSeen[k] = firstSeen.length;
        indeg[k] = 0;
      }
      if (prev != null && succ.putIfAbsent(prev, () => <String>{}).add(k)) {
        indeg[k] = indeg[k]! + 1;
      }
      prev = k;
    }
  }
  final ready = [
    for (final e in indeg.entries)
      if (e.value == 0) e.key
  ];
  final order = <String>[];
  while (ready.isNotEmpty) {
    var best = 0;
    for (var i = 1; i < ready.length; i++) {
      if (firstSeen[ready[i]]! < firstSeen[ready[best]]!) best = i;
    }
    final k = ready.removeAt(best);
    order.add(k);
    for (final nx in succ[k] ?? const <String>{}) {
      indeg[nx] = indeg[nx]! - 1;
      if (indeg[nx] == 0) ready.add(nx);
    }
  }
  return order.length == firstSeen.length ? order : null;
}

List<Row>? asRows(List<Object?> values) {
  final out = <Row>[];
  for (final v in values) {
    if (v is! Map) return null;
    out.add(v.cast<String, Object?>());
  }
  return out;
}

List<Field>? _buildFields(List<Row> maps, _Opts o) {
  final keys = columnOrder(maps);
  if (keys == null || keys.isEmpty) return null;
  final fields = <Field>[];
  for (final k in keys) {
    final f = Field(k);
    final present = <Object?>[], nonNull = <Object?>[];
    var hasAbsent = false, hasNull = false;
    for (final m in maps) {
      if (!m.containsKey(k)) {
        hasAbsent = true;
        continue;
      }
      final v = m[k];
      present.add(v);
      if (v == null) {
        hasNull = true;
      } else {
        nonNull.add(v);
      }
    }
    var handled = false;
    if (o.nest && nonNull.isNotEmpty) handled = _buildNested(f, nonNull, hasAbsent || hasNull, o);
    if (!handled && !hasAbsent && maps.length >= 2) _optimizeLeaf(f, present, o);
    fields.add(f);
  }
  collapseGuard(fields, keys, maps, compact: true);
  return fields;
}

/// Makes [f] a nested object or list-of-objects column when every non-null value allows it.
bool _buildNested(Field f, List<Object?> nonNull, bool absentOrNull, _Opts o) {
  final objs = asRows(nonNull);
  if (objs != null) {
    final sub = _buildFields(objs, o);
    if (sub == null || cellCount(sub) == 0) return false;
    f
      ..kind = Kind.obj
      ..sub = sub
      ..wrapped = absentOrNull;
    o.sawNested = true;
    return true;
  }
  final items = <Row>[];
  var nullItem = false;
  for (final v in nonNull) {
    if (v is! List) return false;
    for (final e in v) {
      if (e == null) {
        nullItem = true;
      } else if (e is Map) {
        items.add(e.cast<String, Object?>());
      } else {
        return false;
      }
    }
  }
  if (items.isEmpty) return false;
  final sub = _buildFields(items, o);
  if (sub == null || cellCount(sub) == 0) return false;
  // Items with one cell or less are wrapped as (..), or an empty object would vanish.
  f
    ..kind = Kind.arr
    ..sub = sub
    ..wrapped = nullItem || cellCount(sub) <= 1;
  o.sawNested = true;
  return true;
}

// ------------------------------------------------------------------ column forms (the Java codec's optimizeLeaf)

int _digitCost(int x) => (x.toString().length + 2) ~/ 3;

int stringCost(String s) {
  if (s.isEmpty) return 1;
  return tokenEstimate(s) + (needsQuoteRaw(s, false, false) ? 2 : 0);
}

final _canonicalInt = RegExp(r'^(0|[1-9][0-9]{0,16})$');

/// Running differences of 64-bit integers, or null when one overflows.
List<int>? _integerDiffs(List<int> vals) {
  final diffs = <int>[];
  var prev = 0;
  for (final x in vals) {
    final d = x - prev;
    if ((x >= 0) != (prev >= 0) && (d >= 0) != (x >= 0)) return null; // overflow
    diffs.add(d);
    prev = x;
  }
  return diffs;
}

/// Chooses a column form exactly as the Java codec does; [vals] holds every row's value.
void _optimizeLeaf(Field f, List<Object?> vals, _Opts o) {
  final first = vals[0];
  if (vals.every((v) => deepSame(v, first))) {
    f
      ..kind = Kind.constant
      ..constVal = first;
    return;
  }
  if (o.timeDeltas) {
    final unit = timeColumn(vals);
    if (unit != null) {
      f
        ..kind = Kind.time
        ..timeUnit = unit
        ..delta = true;
      return;
    }
  }
  final n = vals.length;
  if (vals.every((v) => v is int || v is BigInt)) {
    if (n < 4 || vals.any((v) => v is BigInt)) return;
    final ints = vals.cast<int>();
    final diffs = _integerDiffs(ints);
    if (diffs == null) return;
    var plain = 0, dc = 0;
    for (var i = 0; i < n; i++) {
      plain += _digitCost(ints[i]);
      dc += _digitCost(diffs[i]);
    }
    if (dc <= plain * 0.85) {
      f
        ..kind = Kind.delta
        ..delta = true;
    }
    return;
  }
  if (vals.every((v) => v is String)) _optimizeStrings(f, vals.cast<String>());
}

void _optimizeStrings(Field f, List<String> strs) {
  final n = strs.length;
  final index = <String, int>{};
  for (final s in strs) {
    index.putIfAbsent(s, () => index.length);
  }
  final distinct = index.keys.toList();
  final pfx = snapPrefix(strs);
  final sfx = snapSuffix(strs, pfx.length);
  final canDict = n >= 4 && distinct.length <= 99 && distinct.length * 2 <= n;
  final canAffix = n >= 3 && (pfx.length >= 2 || sfx.length >= 2);
  if (!canDict && !canAffix) return;
  var bestCost = strs.fold(0, (a, s) => a + stringCost(s)) * 0.95;
  String? best;
  if (canDict) {
    final dc = distinct.fold(n, (a, k) => a + stringCost(k) + 1);
    if (dc < bestCost) {
      bestCost = dc.toDouble();
      best = 'dict';
    }
  }
  var prefixDelta = false;
  if (canAffix) {
    final inner = [for (final s in strs) s.substring(pfx.length, s.length - sfx.length)];
    var pc = (pfx.isNotEmpty ? tokenEstimate(writeAffix(pfx)) + 1 : 0) +
        (sfx.isNotEmpty ? tokenEstimate(writeAffix(sfx)) + 1 : 0);
    pc += inner.fold(0, (a, x) => a + stringCost(x));
    var pd = double.infinity;
    if (sfx.isEmpty && pfx.isNotEmpty && inner.every(_canonicalInt.hasMatch)) {
      var cost = tokenEstimate(writeAffix(pfx)) + 2, prev = 0;
      for (final x in inner) {
        final cur = int.parse(x);
        cost += _digitCost(cur - prev);
        prev = cur;
      }
      pd = cost.toDouble();
    }
    if (pd < pc && pd < bestCost) {
      best = 'affix';
      prefixDelta = true;
    } else if (pc < bestCost) {
      best = 'affix';
    }
  }
  if (best == 'dict') {
    f
      ..kind = Kind.dict
      ..dict = distinct
      ..dictIndex = index;
  } else if (best == 'affix') {
    f
      ..kind = Kind.affix
      ..prefix = pfx
      ..suffix = sfx
      ..delta = prefixDelta;
  }
}

// ------------------------------------------------------------------ collapse guard

const _collapseThreshold = 0.5;
const _collapseSampleRows = 256;

/// A value's text as Java's String.valueOf writes it; null for null, absent, lists and maps.
String? scalarText(Object? v) {
  if (v is String) return v;
  if (v is double) return javaDouble(v);
  if (v is bool || v is int || v is BigInt) return '$v';
  return null;
}

/// Java's applyCollapseGuard (spec 2.3 rule 2.2): a hoisted prefix or suffix must not leave a column
/// printing the same cells as another column in half the rows or more (user_77 -> 77 next to id 77);
/// models misread such columns. Tries prefix and suffix, then suffix only, then prefix only, and
/// otherwise writes the values plainly. The compact encoder skips difference columns.
void collapseGuard(List<Field> fields, List<String> keys, List<Row> maps, {required bool compact}) {
  final nRows = maps.length < _collapseSampleRows ? maps.length : _collapseSampleRows;
  if (nRows < 2 || fields.length < 2) return;
  final raw = [
    for (final k in keys) [for (var r = 0; r < nRows; r++) scalarText(maps[r][k])],
  ];
  final limit = (nRows * _collapseThreshold).ceil();
  bool compared(Field g) => g.kind == Kind.any || (g.kind == Kind.affix && !(compact && g.delta));
  bool collides(int k, String pfx, String sfx) {
    for (var j = 0; j < fields.length; j++) {
      final g = fields[j];
      if (j == k || !compared(g)) continue;
      var hits = 0;
      for (var r = 0; r < nRows; r++) {
        final m = raw[k][r], t = raw[j][r];
        final mine = m == null ? null : stripAffix(m, pfx, sfx);
        final theirs = g.kind == Kind.affix && t != null ? stripAffix(t, g.prefix, g.suffix) : t;
        if (mine != null && mine == theirs && ++hits >= limit) return true;
      }
    }
    return false;
  }

  for (var k = 0; k < fields.length; k++) {
    final f = fields[k];
    if (f.kind != Kind.affix || (compact && f.delta)) continue;
    final candidates = [
      (f.prefix, f.suffix),
      if (f.prefix.isNotEmpty && f.suffix.isNotEmpty) ...[('', f.suffix), (f.prefix, '')],
    ];
    final chosen = candidates.where((c) => !collides(k, c.$1, c.$2)).firstOrNull;
    if (chosen != null) {
      f
        ..prefix = chosen.$1
        ..suffix = chosen.$2;
    } else {
      f
        ..kind = Kind.any
        ..prefix = ''
        ..suffix = '';
    }
  }
}

// ------------------------------------------------------------------ table writer

void _writeHeaderSpecs(StringBuffer b, List<Field> fields) {
  for (var i = 0; i < fields.length; i++) {
    if (i > 0) b.write(',');
    final f = fields[i];
    b.write(writeKey(f.name));
    switch (f.kind) {
      case Kind.constant:
        b.write('=');
        appendInline(b, f.constVal, false, false);
      case Kind.obj || Kind.arr:
        b
          ..write(f.kind == Kind.arr ? '[]' : '')
          ..write(f.wrapped ? '?{' : '{');
        _writeHeaderSpecs(b, f.sub);
        b.write('}');
      case Kind.dict:
        b.write('@${f.dict.map((d) => writeRawString(d, false)).join(';')}');
      case Kind.affix:
        if (f.prefix.isNotEmpty) b.write('^${writeAffix(f.prefix)}');
        if (f.suffix.isNotEmpty) b.write('\$${writeAffix(f.suffix)}');
        if (f.delta) b.write('+');
      case Kind.delta:
        b.write('+');
      case Kind.time:
        b.write(f.timeUnit == unitMillis ? '+t3' : '+t');
      case Kind.any:
    }
  }
}

/// Writes one row's cells. [started] says whether a cell has been written on this line; the result says
/// the same after this row's fields.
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
    switch (f.kind) {
      case Kind.obj:
        if (v == null) {
          b.write('~');
        } else {
          b.write('(');
          _writeFields(b, f.sub, (v as Map).cast<String, Object?>(), false, true);
          b.write(')');
        }
      case Kind.arr:
        if (v == null) {
          b.write('~');
          continue;
        }
        b.write('[');
        final items = v as List;
        for (var i = 0; i < items.length; i++) {
          if (i > 0) b.write(';');
          final item = (items[i] as Map?)?.cast<String, Object?>();
          if (!f.wrapped) {
            _writeFields(b, f.sub, item, false, inWrap);
          } else if (item == null) {
            b.write('~');
          } else {
            b.write('(');
            _writeFields(b, f.sub, item, false, true);
            b.write(')');
          }
        }
        b.write(']');
      default:
        if (!inWrap && f.kind == Kind.any && f.prevVal != null && sameValue(v, f.prevVal) && _dittoIsShorter(v)) {
          b.write('^');
        } else {
          b.write(_writeLeaf(f, v, inWrap));
          f.prevVal = v;
        }
    }
  }
  return started;
}

/// Whether the ditto mark '^' is worth writing for a repeated value. Never for booleans (tokenizers
/// merge ",true" into one token while ",^," splits). Integers, and whole doubles written as integers,
/// from two digits (spec 2.3 rule 2.5); other numbers always.
bool _dittoIsShorter(Object? v) {
  if (v is String) return v.length > 1 || needsQuoteValue(v, false, false);
  if (v is int) return v <= -10 || v >= 10;
  if (v is BigInt) return true;
  if (v is double) {
    if (!v.isFinite) return false;
    return wholeUnder1e15(v) ? v <= -10 || v >= 10 : true;
  }
  return false;
}

String _writeLeaf(Field f, Object? v, bool inWrap) {
  switch (f.kind) {
    case Kind.dict:
      return '${f.dictIndex[v]}';
    case Kind.affix:
      final s = v as String;
      final mid = s.substring(f.prefix.length, s.length - f.suffix.length);
      if (f.delta) return '${f.nextDiff(int.parse(mid))}';
      // Readers take a leading '~' as null and a lone '^' as a ditto mark.
      if (mid.startsWith('~') || mid.startsWith('^')) return quote(mid);
      return writeRawString(mid, inWrap);
    case Kind.delta:
      return '${f.nextDiff(v as int)}';
    case Kind.time:
      return '${f.nextDiff(parseTimestamp(v as String)!.$2)}'; // checked when the form was chosen
    default:
      return writeInline(v, inWrap, false);
  }
}

String? _encodeTable(String lead, List<Field> fields, List<Row> maps, List<String>? keys) {
  for (final f in fields) {
    f.reset();
  }
  final b = StringBuffer(lead);
  _writeHeaderSpecs(b, fields);
  for (var i = 0; i < maps.length; i++) {
    b.write('\n');
    final mark = b.length;
    var started = false;
    if (keys != null) {
      b.write(writeRawString(keys[i], false));
      started = true;
    }
    _writeFields(b, fields, maps[i], started, false);
    if (b.length == mark) return null; // a blank row would be ambiguous, as in Java
  }
  return b.toString();
}

String? encodeMatrix(List<Object?> rows, void Function(StringBuffer, Object?) cell) {
  // Every row non-empty and scalar only, or the matrix form would lose data.
  for (final r in rows) {
    if (r is! List || r.isEmpty || r.any((x) => x is List || x is Map)) return null;
  }
  final b = StringBuffer('@[]');
  for (final r in rows) {
    b.write('\n');
    final row = r as List;
    for (var i = 0; i < row.length; i++) {
      if (i > 0) b.write(',');
      cell(b, row[i]);
    }
  }
  return b.toString();
}

String? _encodeWith(Object? v, _Opts o) {
  if (v is List) {
    if (v.isEmpty) return null;
    final maps = asRows(v);
    if (maps != null) {
      final fields = _buildFields(maps, o);
      if (fields == null || cellCount(fields) == 0) return null;
      return _encodeTable('@', fields, maps, null);
    }
    if (v.length >= 2 && v.every((e) => e is List)) {
      return encodeMatrix(v, (b, x) => appendInline(b, x, false, false));
    }
    return null;
  }
  if (v is Map) {
    if (v.isEmpty) return null;
    final row = v.cast<String, Object?>();
    if (row.length >= 2) {
      final maps = asRows(row.values.toList());
      if (maps != null) {
        final fields = _buildFields(maps, o);
        if (fields != null && cellCount(fields) > 0) {
          return _encodeTable('@{}', fields, maps, row.keys.toList());
        }
      }
    }
    final fields = _buildFields([row], o);
    if (fields == null || cellCount(fields) == 0) return null;
    return _encodeTable('@=', fields, [row], null);
  }
  return null;
}

/// The compact document: the shortest of the nested table, the flat table and the inline value, as
/// every SDK chooses (lengths in UTF-16 units).
String encodeCompact(Object? v, {bool timeDeltas = false}) {
  final o = _Opts(nest: true, timeDeltas: timeDeltas);
  var best = _encodeWith(v, o);
  if (best != null && o.sawNested) {
    final flat = _encodeWith(v, _Opts(nest: false, timeDeltas: timeDeltas));
    if (flat != null && flat.length < best.length) best = flat;
  }
  if (best == null || best.length < 256) {
    final inline = writeInline(v, false, true);
    if (best == null || inline.length <= best.length) best = inline;
  }
  return best;
}
