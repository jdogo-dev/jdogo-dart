// Compute: a model writes a small query expression ('count where status = "SHIPPED"'), and this library
// evaluates it over the data, exactly and without running model text. The same grammar, results, schema card
// and answer parsing as the Python, TypeScript and Java SDKs (jdogo-spec/fixtures/compute_vectors.json).

import 'dart:collection';
import 'dart:convert';

import 'full_view.dart' show fullDataBlock;
import 'value.dart' show compareNumbers, isNumber;

/// The instruction sent before the schema card: the full grammar, group-by included.
const computeInstruction =
    'Write a query expression to answer the question: count | count distinct(col) | sum(col) | avg(col) | min(col) | max(col) | [top|bottom] group by col with count|sum(col)|avg(col).\n'
    'Operators: = != < <= > >= in [..] and or not. is null (null or missing) / is not null / is missing (no such field) / is present (field there, even if null)\n'
    'min(col) and max(col) also work on text and timestamps. Nested fields: write customer.city.\n'
    'For lists items[], write items.sku or items.length. Use double quotes for strings.\n'
    'Examples:\n'
    '  count where status = "SHIPPED"\n'
    '  count distinct(city)\n'
    '  group by team with sum(points)\n'
    '  count where items.length >= 3\n'
    'Always answer with an expression, even when the schema already shows the number.\n'
    'Answer with one line: the expression only.';

/// The routing instruction: an expression when the grammar can answer, else NEED_ROWS. The same bytes in
/// every SDK.
const computeRoutingInstruction =
    'Write a query expression to answer the question: count | count distinct(col) | sum(col) | avg(col) | min(col) | max(col).\n'
    'Operators: = != < <= > >= in [..] and or not. is null (null or missing) / is not null / is missing (no such field) / is present (field there, even if null)\n'
    'min(col) and max(col) also work on text and timestamps. Nested fields: write customer.city.\n'
    'For lists items[], write items.sku or items.length. Use double quotes for strings.\n'
    'Examples:\n'
    '  count where status = "SHIPPED"\n'
    '  count distinct(city)\n'
    '  count where items.length >= 3\n'
    'If the question asks to list records, retrieve specific fields, look up an entity, or perform operations not supported by the grammar (such as group-by, percentage/ratios, or row arithmetic like price * qty), answer: NEED_ROWS.\n'
    'Always answer with an expression when the grammar can express the question, even when the schema already shows the number.\n'
    'Answer with one line: the expression only, or NEED_ROWS.';

/// The most rows [runCompute] reads.
const maxDatasetRows = 1000000;

/// The most row references a result carries.
const rowRefsCap = 1000;

final _needRows = RegExp(r'\bNEED_ROWS\b', caseSensitive: false);

/// Whether a model reply asks for the rows (NEED_ROWS) instead of giving an expression.
bool isNeedRows(String? text) => text != null && _needRows.hasMatch(text);

/// An expression that breaks the grammar.
class ComputeParseException implements Exception {
  final String message;
  ComputeParseException(this.message);
  @override
  String toString() => message;
}

class _EvalError implements Exception {
  final String message;
  _EvalError(this.message);
  @override
  String toString() => message;
}

/// What [runCompute] returns. [value] is null, a bool, a String (text min/max, a group key, or an exact
/// total too large for a number), an int, a double, a BigInt, or a List of group keys.
class ComputeResult {
  final bool ok;
  final Object? value;
  final String? error;
  final int matchedRows;
  final List<Object?> rowRefs;
  final bool rowRefsCapped;

  const ComputeResult._(this.ok, this.value, this.error, this.matchedRows, this.rowRefs, this.rowRefsCapped);

  /// The result as the map the other SDKs return: ok, value, error, matched_rows, row_refs, row_refs_capped.
  Map<String, Object?> toMap() => {
        'ok': ok,
        'value': value,
        'error': error,
        'matched_rows': matchedRows,
        'row_refs': rowRefs,
        'row_refs_capped': rowRefsCapped,
      };

  @override
  String toString() => 'ComputeResult(${toMap()})';
}

ComputeResult _success(Object? value, int matched, List<Object?> refs, bool capped) =>
    ComputeResult._(true, value, null, matched, refs, capped);

ComputeResult _fail(String error) => ComputeResult._(false, null, error, 0, const [], false);

// ---------------------------------------------------------------------------
// AST
// ---------------------------------------------------------------------------

sealed class _Node {}

class _Agg extends _Node {
  final String name; // count, count_distinct, sum, avg, min, max, median
  final List<String>? path;
  _Agg(this.name, [this.path]);
}

class _GroupBy extends _Node {
  final List<String> groupPath;
  final _Agg agg;
  final String order;
  final int? limit;
  final bool rankAll;
  final (String, Object)? having;
  _GroupBy(this.groupPath, this.agg, String order, this.limit, this.rankAll, this.having)
      : order = order.toLowerCase() == 'bottom' ? 'bottom' : 'top';
}

class _Ratio extends _Node {
  final _Query num;
  final _Query? den;
  final bool percent;
  _Ratio(this.num, this.den, this.percent);
  String get name => percent ? 'percent' : 'ratio';
}

sealed class _Cond {}

class _Or extends _Cond {
  final _Cond left, right;
  _Or(this.left, this.right);
}

class _And extends _Cond {
  final _Cond left, right;
  _And(this.left, this.right);
}

class _Not extends _Cond {
  final _Cond inner;
  _Not(this.inner);
}

sealed class _PathCond extends _Cond {
  final List<String> path;
  _PathCond(this.path);
}

class _Compare extends _PathCond {
  final String op;
  final Object value;
  _Compare(super.path, this.op, this.value);
}

class _In extends _PathCond {
  final List<Object> values;
  _In(super.path, this.values);
}

class _IsNull extends _PathCond {
  _IsNull(super.path);
}

class _IsNotNull extends _PathCond {
  _IsNotNull(super.path);
}

class _IsMissing extends _PathCond {
  _IsMissing(super.path);
}

class _IsPresent extends _PathCond {
  _IsPresent(super.path);
}

class _Query {
  final _Node agg;
  final _Cond? cond;
  _Query(this.agg, [this.cond]);
}

// ---------------------------------------------------------------------------
// Lexer
// ---------------------------------------------------------------------------

class _Token {
  final String type;
  final Object value;
  final int pos;
  const _Token(this.type, this.value, this.pos);
}

const _keywords = {
  'count', 'sum', 'avg', 'min', 'max', 'where', 'or', 'and', 'not', 'in', 'is', 'null', 'true', 'false', //
  'distinct', 'group', 'by', 'with', 'top', 'bottom',
};

final _space = RegExp(r'\s');
final _digit = RegExp(r'[0-9]');
final _identStart = RegExp(r'[a-zA-Z_]');
final _identPart = RegExp(r'[a-zA-Z0-9_]');

Never _parseError(String msg) => throw ComputeParseException(msg);

List<_Token> _tokenize(String s) {
  final tokens = <_Token>[];
  var i = 0;
  final n = s.length;
  const single = {'(': 'LPAREN', ')': 'RPAREN', '[': 'LBRACKET', ']': 'RBRACKET', ',': 'COMMA', '.': 'DOT'};
  while (i < n) {
    final c = s[i];
    if (_space.hasMatch(c)) {
      i++;
    } else if (single.containsKey(c)) {
      tokens.add(_Token(single[c]!, c, i));
      i++;
    } else if (c == '=') {
      tokens.add(_Token('OP', '=', i));
      i++;
    } else if (c == '!') {
      if (i + 1 < n && s[i + 1] == '=') {
        tokens.add(_Token('OP', '!=', i));
        i += 2;
      } else {
        _parseError("Unexpected character '!' at pos $i");
      }
    } else if (c == '<' || c == '>') {
      if (i + 1 < n && s[i + 1] == '=') {
        tokens.add(_Token('OP', '$c=', i));
        i += 2;
      } else {
        tokens.add(_Token('OP', c, i));
        i++;
      }
    } else if (c == '"' || c == "'") {
      final start = i;
      i++;
      final chars = StringBuffer();
      while (i < n && s[i] != c) {
        if (s[i] == r'\' && i + 1 < n) i++;
        chars.write(s[i]);
        i++;
      }
      if (i >= n) _parseError('Unterminated string literal at pos $start');
      i++;
      tokens.add(_Token('STRING', chars.toString(), start));
    } else if (_digit.hasMatch(c) || (c == '-' && i + 1 < n && _digit.hasMatch(s[i + 1]))) {
      final start = i;
      i++;
      while (i < n && (_digit.hasMatch(s[i]) || s[i] == '.')) {
        i++;
      }
      final text = s.substring(start, i);
      final Object? number;
      if (text.contains('.')) {
        number = RegExp(r'^-?[0-9]+\.[0-9]*$').hasMatch(text) ? double.parse(text) : null;
      } else {
        number = _integer(BigInt.parse(text));
      }
      if (number == null) _parseError("Invalid number literal '$text' at pos $start");
      tokens.add(_Token('NUMBER', number, start));
    } else if (_identStart.hasMatch(c)) {
      final start = i;
      while (i < n && _identPart.hasMatch(s[i])) {
        i++;
      }
      final word = s.substring(start, i);
      final lower = word.toLowerCase();
      tokens.add(_keywords.contains(lower) ? _Token(lower.toUpperCase(), lower, start) : _Token('IDENT', word, start));
    } else {
      _parseError("Unexpected character '$c' at pos $i");
    }
  }
  tokens.add(_Token('EOF', '', n));
  return tokens;
}

/// An integer as an int when an int holds it exactly (on the web too), else as a BigInt.
Object _integer(BigInt b) => b.isValidInt ? b.toInt() : b;

// ---------------------------------------------------------------------------
// Parser
// ---------------------------------------------------------------------------

class _Parser {
  final List<_Token> tokens;
  int pos = 0;
  int depth = 0;
  _Parser(this.tokens);

  _Token get current => tokens[pos];
  String peekType([int offset = 0]) => tokens[(pos + offset).clamp(0, tokens.length - 1)].type;
  bool isWord(_Token t, String word) => t.type == 'IDENT' && (t.value as String).toLowerCase() == word;

  _Token consume([String? expected]) {
    final t = current;
    if (expected != null && t.type != expected) _parseError('Expected $expected but got ${t.type} at pos ${t.pos}');
    pos++;
    return t;
  }

  _Token consumeIdent() {
    final t = current;
    if (const {'IDENT', 'GROUP', 'BY', 'TOP', 'BOTTOM', 'WITH', 'DISTINCT'}.contains(t.type)) {
      pos++;
      return t;
    }
    _parseError('Expected identifier but got ${t.type} at pos ${t.pos}');
  }

  List<String> parsePath() {
    final parts = <String>[];
    while (true) {
      parts.add(consumeIdent().value as String);
      if (peekType() == 'LBRACKET') {
        consume('LBRACKET');
        consume('RBRACKET');
      }
      if (peekType() != 'DOT') return parts;
      consume('DOT');
    }
  }

  Object parseValue() {
    final t = current;
    switch (t.type) {
      case 'STRING' || 'NUMBER':
        pos++;
        return t.value;
      case 'TRUE':
        pos++;
        return true;
      case 'FALSE':
        pos++;
        return false;
    }
    _parseError('Expected value literal but got ${t.type} at pos ${t.pos}');
  }

  _Query parseRatio() {
    final percent = (consume().value as String).toLowerCase() == 'percent';
    consume('LPAREN');
    final num = parseSimpleQuery();
    _Query? den;
    if (peekType() == 'COMMA') {
      consume('COMMA');
      den = parseSimpleQuery();
    } else if (!percent) {
      _parseError('ratio needs two aggregates: ratio(A, B)');
    }
    consume('RPAREN');
    if (peekType() != 'EOF') {
      final t = current;
      _parseError('Unexpected token ${t.type} after ${percent ? 'percent' : 'ratio'}(...) at pos ${t.pos}');
    }
    return _Query(_Ratio(num, den, percent));
  }

  _Query parseSimpleQuery() {
    final agg = parseAgg();
    _Cond? cond;
    if (peekType() == 'WHERE') {
      consume('WHERE');
      cond = parseCond();
    }
    return _Query(agg, cond);
  }

  (String, Object)? parseHaving() {
    if (!isWord(current, 'having')) return null;
    consume();
    final op = current;
    if (op.type != 'OP') _parseError("having needs a comparison such as '> 10' at pos ${op.pos}");
    consume();
    final num = current;
    if (num.type != 'NUMBER') _parseError('having compares the group score with a number, at pos ${num.pos}');
    consume();
    return (op.value as String, num.value);
  }

  void checkGroupAgg(_Agg a) {
    if (!const {'count', 'sum', 'avg'}.contains(a.name)) {
      _parseError('group by only supports count, sum, avg; got ${a.name}');
    }
  }

  _Query parseQuery() {
    var t = current;
    // 'ratio', 'percent' and 'rank' are not reserved: they only start a query in these positions.
    if ((isWord(t, 'ratio') || isWord(t, 'percent')) && peekType(1) == 'LPAREN') return parseRatio();
    var rankAll = false;
    if (isWord(t, 'rank') && peekType(1) == 'GROUP') {
      consume();
      rankAll = true;
      t = current;
    }
    var order = 'top';
    var hasOrder = false;
    int? limit;
    if ((t.type == 'TOP' || t.type == 'BOTTOM') && !rankAll) {
      order = (consume().value as String).toLowerCase();
      hasOrder = true;
      if (peekType() == 'NUMBER') {
        final v = consume().value;
        if (v is! int || v < 1) _parseError('$order needs a whole number of groups, got $v');
        limit = v;
      }
    }

    _Cond? cond;
    _Node agg;
    if (current.type == 'GROUP') {
      consume('GROUP');
      consume('BY');
      final groupPath = parsePath();
      consume('WITH');
      final sub = parseAgg();
      checkGroupAgg(sub);
      var having = parseHaving();
      if (peekType() == 'WHERE') {
        consume('WHERE');
        cond = parseCond();
      }
      having ??= parseHaving();
      agg = _GroupBy(groupPath, sub, order, limit, rankAll, having);
    } else {
      final first = parseAgg();
      agg = first;
      if (peekType() == 'WHERE') {
        consume('WHERE');
        cond = parseCond();
      }
      if (peekType() == 'GROUP') {
        consume('GROUP');
        consume('BY');
        final groupPath = parsePath();
        _Agg sub = first;
        if (peekType() == 'WITH') {
          consume('WITH');
          sub = parseAgg();
        }
        checkGroupAgg(sub);
        var having = parseHaving();
        if (peekType() == 'WHERE') {
          consume('WHERE');
          final c2 = parseCond();
          cond = cond == null ? c2 : _And(cond, c2);
        }
        having ??= parseHaving();
        agg = _GroupBy(groupPath, sub, order, limit, rankAll, having);
      } else if (hasOrder || rankAll) {
        _parseError('${rankAll ? 'rank' : order} only supported with group by');
      }
    }
    if (peekType() != 'EOF') {
      final next = current;
      _parseError('Unexpected token ${next.type} after query at pos ${next.pos}');
    }
    return _Query(agg, cond);
  }

  _Agg parseAgg() {
    final t = current;
    if (t.type == 'COUNT') {
      consume('COUNT');
      if (peekType() == 'DISTINCT') {
        consume('DISTINCT');
        consume('LPAREN');
        final path = parsePath();
        consume('RPAREN');
        return _Agg('count_distinct', path);
      }
      if (peekType() == 'LPAREN') {
        consume('LPAREN');
        if (peekType() == 'DISTINCT') {
          consume('DISTINCT');
          final path = parsePath();
          consume('RPAREN');
          return _Agg('count_distinct', path);
        }
        if (peekType() == 'RPAREN') {
          consume('RPAREN');
          return _Agg('count');
        }
        final path = parsePath();
        consume('RPAREN');
        return _Agg('count', path);
      }
      return _Agg('count');
    }
    if (isWord(t, 'median') && peekType(1) == 'LPAREN') {
      // 'median' is not a reserved word: it is an aggregate only when followed by '('.
      consume();
      consume('LPAREN');
      final path = parsePath();
      consume('RPAREN');
      return _Agg('median', path);
    }
    if (const {'SUM', 'AVG', 'MIN', 'MAX'}.contains(t.type)) {
      final name = (consume().value as String).toLowerCase();
      consume('LPAREN');
      if (peekType() == 'DISTINCT') _parseError('distinct is only supported with count');
      final path = parsePath();
      consume('RPAREN');
      return _Agg(name, path);
    }
    _parseError('Expected aggregate function at pos ${t.pos}');
  }

  _Cond parseCond() {
    var left = parseTerm();
    while (peekType() == 'OR') {
      consume('OR');
      left = _Or(left, parseTerm());
    }
    return left;
  }

  _Cond parseTerm() {
    var left = parseFactor();
    while (peekType() == 'AND') {
      consume('AND');
      left = _And(left, parseFactor());
    }
    return left;
  }

  _Cond parseFactor() {
    if (peekType() == 'NOT') {
      consume('NOT');
      if (++depth > 32) _parseError('Expression nested too deeply');
      final inner = parseFactor();
      depth--;
      return _Not(inner);
    }
    if (peekType() == 'LPAREN') {
      consume('LPAREN');
      if (++depth > 32) _parseError('Expression nested too deeply');
      final inner = parseCond();
      consume('RPAREN');
      depth--;
      return inner;
    }
    return parseCompare();
  }

  _Cond parseCompare() {
    final path = parsePath();
    final t = current;
    if (t.type == 'IS') {
      consume('IS');
      final next = current;
      // 'missing' and 'present' are not reserved words; they only mean this after 'is'
      if (isWord(next, 'missing') || isWord(next, 'present')) {
        consume();
        return isWord(next, 'missing') ? _IsMissing(path) : _IsPresent(path);
      }
      if (peekType() == 'NOT') {
        consume('NOT');
        consume('NULL');
        return _IsNotNull(path);
      }
      consume('NULL');
      return _IsNull(path);
    }
    if (t.type == 'IN') {
      consume('IN');
      consume('LBRACKET');
      final values = [parseValue()];
      while (peekType() == 'COMMA') {
        consume('COMMA');
        values.add(parseValue());
      }
      consume('RBRACKET');
      return _In(path, values);
    }
    if (t.type == 'OP') {
      final op = consume('OP').value as String;
      return _Compare(path, op, parseValue());
    }
    _parseError('Expected comparison operator at pos ${t.pos}');
  }
}

_Query _parseExpression(String expr) {
  if (expr.length > 2000) _parseError('Expression too long');
  return _Parser(_tokenize(expr)).parseQuery();
}

/// Whether [expr] parses as a compute expression.
bool isValidExpression(String expr) {
  try {
    _parseExpression(expr);
    return true;
  } on ComputeParseException {
    return false;
  }
}

/// Whether [expr] is a group-by, ratio, percent or median query: the forms an `ask` flow accepts only on
/// request.
bool isGroupByQuery(String? expr) {
  if (expr == null) return false;
  try {
    final agg = _parseExpression(expr).agg;
    return agg is _GroupBy || agg is _Ratio || (agg is _Agg && agg.name == 'median');
  } on ComputeParseException {
    return false;
  }
}

// ---------------------------------------------------------------------------
// Numbers
// ---------------------------------------------------------------------------

bool _isNum(Object? v) => isNumber(v);

bool _isWhole(Object v) => v is int || v is BigInt || (v is double && v.isFinite && v == v.truncateToDouble());

bool _isNaN(Object v) => v is double && v.isNaN;

/// -1, 0 or 1 for two numbers (exact across int, double and BigInt); NaN orders with nothing, so callers check
/// [_isNaN] first.
int _cmp(Object a, Object b) => compareNumbers(a, b).sign;

double _toDouble(Object v) => v is double ? v : (v is int ? v.toDouble() : (v as BigInt).toDouble());

/// A finite number as an exact decimal, digits × 10^-scale, read from the digits it is written as: 0.1 is 0.1,
/// and 1e308 is 10^308 (not the double's binary value).
(BigInt, int) _asWritten(Object x) {
  if (x is int) return (BigInt.from(x), 0);
  if (x is BigInt) return (x, 0);
  final m = RegExp(r'^(-?)([0-9]+)(?:\.([0-9]+))?(?:e([+-]?[0-9]+))?$').firstMatch((x as double).toString())!;
  final frac = m[3] ?? '';
  var digits = '${m[2]}$frac';
  var scale = frac.length - int.parse(m[4] ?? '0');
  if (scale < 0) {
    digits += '0' * -scale;
    scale = 0;
  }
  return (BigInt.parse('${m[1]}$digits'), scale);
}

final _ten = BigInt.from(10);

(BigInt, int) _exactTotal(List<Object> values) {
  final parts = [for (final v in values) _asWritten(v)];
  var scale = 0;
  for (final p in parts) {
    if (p.$2 > scale) scale = p.$2;
  }
  var total = BigInt.zero;
  for (final (d, s) in parts) {
    total += d * _ten.pow(scale - s);
  }
  return (total, scale);
}

/// digits × 10^-scale in plain digits, without exponent or trailing zeros: "200", "0.3".
String _decimalText(BigInt total, int scale) {
  final neg = total.isNegative;
  var digits = total.abs().toString();
  if (scale > 0) {
    digits = digits.padLeft(scale + 1, '0');
    digits = '${digits.substring(0, digits.length - scale)}.${digits.substring(digits.length - scale)}';
    digits = digits.replaceFirst(RegExp(r'\.?0+$'), '');
  }
  return neg && digits != '0' ? '-$digits' : digits;
}

/// Sums numbers without floating-point drift: integers add exactly, and each double adds as the decimal it is
/// written as, so 0.1 + 0.2 is 0.3. The result is an int for a whole total of integers that an int holds, a
/// double when a double holds the total exactly, else its decimal digits as a String (for example
/// "10999999999999989"), as in the other SDKs.
Object exactSum(List<Object> values) {
  if (values.every((v) => v is int || v is BigInt)) {
    var total = BigInt.zero;
    for (final v in values) {
      total += v is int ? BigInt.from(v) : v as BigInt;
    }
    return total.isValidInt ? total.toInt() : total.toString();
  }
  final (total, scale) = _exactTotal(values);
  final text = _decimalText(total, scale);
  final f = double.parse(text);
  if (f.isFinite) {
    final (fd, fs) = _asWritten(f);
    if (_sameDecimal(fd, fs, total, scale)) return f; // a double total stays a double (1.5 + 2.5 is 4.0)
  }
  if (!text.contains('.')) {
    final whole = BigInt.parse(text);
    if (whole.isValidInt) return whole.toInt();
  }
  return text;
}

bool _sameDecimal(BigInt a, int sa, BigInt b, int sb) {
  final s = sa > sb ? sa : sb;
  return a * _ten.pow(s - sa) == b * _ten.pow(s - sb);
}

/// The mean from the exact total, rounded once to the nearest double.
double _exactAvg(List<Object> values) {
  final (total, scale) = _exactTotal(values);
  const extra = 20;
  final q = (total * _ten.pow(extra)) ~/ BigInt.from(values.length);
  return double.parse(_decimalText(q, scale + extra));
}

// ---------------------------------------------------------------------------
// Evaluator
// ---------------------------------------------------------------------------

bool _isLengthWord(String s) {
  final l = s.toLowerCase();
  return l == 'length' || l == 'size';
}

void _resolvePath(List<String>? path, List<Object?> rows) {
  if (path == null || path.isEmpty || rows.isEmpty) return;
  final head = path[0];
  final sample = rows.take(200).whereType<Map<Object?, Object?>>().toList();
  if (sample.any((r) => r.containsKey(head)) || _isLengthWord(head)) return;
  final parents = <Object?>{};
  for (final r in sample) {
    for (final e in r.entries) {
      final v = e.value;
      if (v is Map && v.containsKey(head)) {
        parents.add(e.key);
      } else if (v is List && v.any((i) => i is Map && i.containsKey(head))) {
        parents.add(e.key);
      }
    }
  }
  if (parents.length == 1) path.insert(0, parents.first as String);
}

void _resolveQuery(Object? q, List<Object?> rows) {
  switch (q) {
    case _Query():
      _resolveQuery(q.agg, rows);
      if (q.cond != null) {
        for (final p in _condPaths(q.cond!)) {
          _resolvePath(p, rows);
        }
      }
    case _Ratio():
      _resolveQuery(q.num, rows);
      if (q.den != null) _resolveQuery(q.den, rows);
    case _GroupBy():
      _resolvePath(q.groupPath, rows);
      _resolveQuery(q.agg, rows);
    case _Agg():
      _resolvePath(q.path, rows);
  }
}

void _validatePath(List<String> path, List<Object?> rows) {
  if (path.isEmpty || rows.isEmpty) return;
  var level = List<Object?>.of(rows);
  for (final curr in path) {
    final next = <Object?>[];
    var found = false;
    for (final obj in level) {
      if (obj is Map) {
        if (obj.containsKey(curr)) {
          found = true;
          next.add(obj[curr]);
        }
      } else if (obj is List) {
        if (_isLengthWord(curr)) found = true;
        for (final item in obj) {
          if (item is Map && item.containsKey(curr)) {
            found = true;
            next.add(item[curr]);
          }
        }
      }
    }
    if (!found) throw _EvalError("Unknown column '$curr'");
    level = next;
  }
}

List<Object?> _pathValues(Object? obj, List<String> path) {
  if (obj == null) return const [null];
  if (path.isEmpty) return [obj];
  final curr = path[0];
  final rest = path.sublist(1);
  if (obj is Map) {
    if (!obj.containsKey(curr)) return const [null];
    final v = obj[curr];
    return rest.isEmpty ? [v] : _pathValues(v, rest);
  }
  if (obj is List) {
    if (path.length == 1 &&
        _isLengthWord(curr) &&
        !(obj.isNotEmpty && obj[0] is Map && (obj[0] as Map).containsKey(curr))) {
      return [obj.length];
    }
    return [for (final item in obj) ..._pathValues(item, path)];
  }
  throw _EvalError("Cannot traverse path '$curr' on non-object ${_typeName(obj)}");
}

String _typeName(Object? v) => switch (v) {
      null => 'null',
      bool() => 'bool',
      int() || BigInt() => 'int',
      double() => 'float',
      String() => 'str',
      List() => 'list',
      Map() => 'dict',
      _ => v.runtimeType.toString(),
    };

/// For each place the path leads to, whether its last field is there (null counts as there).
List<bool> _fieldPresent(Object? obj, List<String> path) {
  if (path.isEmpty) return const [true];
  if (obj is List) return [for (final item in obj) ..._fieldPresent(item, path)];
  if (obj is! Map || !obj.containsKey(path[0])) return const [false];
  if (path.length == 1) return const [true];
  final next = obj[path[0]];
  if (next == null) return const [false];
  return _fieldPresent(next, path.sublist(1));
}

bool _compareValues(Object? a, String op, Object? b) {
  if (a == null || b == null) {
    if (op == '=') return a == null && b == null;
    if (op == '!=') return !(a == null && b == null);
    return false;
  }
  final aNum = _isNum(a), bNum = _isNum(b);
  if (aNum != bNum) throw _EvalError('Type mismatch: cannot compare ${_typeName(a)} with ${_typeName(b)}');
  if (a is bool || b is bool) {
    if (a is! bool || b is! bool) throw _EvalError('Type mismatch: cannot compare boolean with ${_typeName(b)}');
    if (op == '=') return a == b;
    if (op == '!=') return a != b;
    throw _EvalError("Unsupported operator '$op' for booleans");
  }
  int? c;
  if (a is String && b is String) {
    c = a.compareTo(b);
  } else if (aNum && bNum) {
    if (_isNaN(a) || _isNaN(b)) return op == '!='; // NaN equals nothing and orders with nothing
    c = _cmp(a, b);
  }
  if (c != null) {
    switch (op) {
      case '=':
        return c == 0;
      case '!=':
        return c != 0;
      case '<':
        return c < 0;
      case '<=':
        return c <= 0;
      case '>':
        return c > 0;
      case '>=':
        return c >= 0;
    }
  }
  throw _EvalError('Unsupported comparison between ${_typeName(a)} and ${_typeName(b)}');
}

List<List<String>> _condPaths(_Cond c) => switch (c) {
      _PathCond() => [c.path],
      _And() => [..._condPaths(c.left), ..._condPaths(c.right)],
      _Or() => [..._condPaths(c.left), ..._condPaths(c.right)],
      _Not() => _condPaths(c.inner),
    };

List<_Cond> _flattenAnd(_Cond c) => c is _And ? [..._flattenAnd(c.left), ..._flattenAnd(c.right)] : [c];

bool _isItemCond(_Cond c, String listName) {
  final paths = _condPaths(c);
  if (paths.isEmpty) return false;
  for (final p in paths) {
    if (p[0] != listName || p.length < 2) return false;
    if (p.length == 2 && (p[1] == 'length' || p[1] == 'size')) return false;
  }
  return true;
}

bool _evalCond(_Cond cond, Object? row) {
  switch (cond) {
    case _Or():
      return _evalCond(cond.left, row) || _evalCond(cond.right, row);
    case _And():
      final conjuncts = _flattenAnd(cond);
      final handled = HashSet<_Cond>.identity();
      if (row is Map) {
        for (final e in row.entries) {
          final key = e.key, items = e.value;
          if (key is! String || items is! List) continue;
          final itemConds = conjuncts.where((c) => _isItemCond(c, key)).toList();
          if (itemConds.length > 1) {
            var matched = false;
            for (final item in items) {
              final sub = {
                key: [item]
              };
              if (itemConds.every((c) => _evalCond(c, sub))) {
                matched = true;
                break;
              }
            }
            if (!matched) return false;
            handled.addAll(itemConds);
          }
        }
      }
      for (final c in conjuncts) {
        if (!handled.contains(c) && !_evalCond(c, row)) return false;
      }
      return true;
    case _Not():
      return !_evalCond(cond.inner, row);
    case _Compare():
      return _pathValues(row, cond.path).any((v) => _compareValues(v, cond.op, cond.value));
    case _In():
      for (final v in _pathValues(row, cond.path)) {
        if (v == null) continue;
        for (final t in cond.values) {
          if (_compareValues(v, '=', t)) return true;
        }
      }
      return false;
    case _IsNull():
      return _pathValues(row, cond.path).any((v) => v == null);
    case _IsNotNull():
      return _pathValues(row, cond.path).any((v) => v != null);
    case _IsMissing():
      return !_fieldPresent(row, cond.path).contains(true);
    case _IsPresent():
      return _fieldPresent(row, cond.path).contains(true);
  }
}

List<Object?> _collectValues(Object? row, List<String> aggPath, _Cond? cond) {
  final top = aggPath[0];
  if (row is Map && row[top] is List) {
    final sub = aggPath.sublist(1);
    final res = <Object?>[];
    for (final item in row[top] as List) {
      var matches = true;
      if (cond != null) {
        try {
          matches = _evalCond(cond, {
            top: [item]
          });
        } on _EvalError {
          matches = true; // the condition reads fields outside this item
        }
      }
      if (matches) res.addAll(_pathValues(item, sub));
    }
    return res;
  }
  return _pathValues(row, aggPath);
}

/// The top-level column that identifies each row: [idColumn] when given (it must exist), else the first
/// column named id, *_id or *Id whose values are all present and distinct, else null.
String? findIdColumn(Object? data, [String? idColumn]) {
  if (data is! List || data.isEmpty || data[0] is! Map) {
    if (idColumn != null) throw ArgumentError("id_column '$idColumn' not found in data");
    return null;
  }
  final cols = (data[0] as Map).keys.whereType<String>().toList();
  if (idColumn != null) {
    if (!cols.contains(idColumn)) throw ArgumentError("id_column '$idColumn' not found in data");
    return idColumn;
  }
  for (final c in cols) {
    final lower = c.toLowerCase();
    if (lower == 'id' || lower.endsWith('_id') || c.endsWith('Id')) {
      final seen = <String>{};
      var valid = true;
      for (final row in data) {
        final v = row is Map ? row[c] : null;
        if (v == null || v == '' || (v is double && v.isNaN)) {
          valid = false;
          break;
        }
        if (!seen.add(_str(v))) {
          valid = false;
          break;
        }
      }
      if (valid && seen.length == data.length) return c;
    }
  }
  return null;
}

/// Python's str() for JSON values, which the other SDKs match in messages and keys.
String _str(Object? v) => switch (v) {
      null => 'None',
      true => 'True',
      false => 'False',
      double() => _pyFloat(v),
      String() => v,
      _ => v.toString(),
    };

String _pyFloat(double d) {
  if (d.isNaN) return 'nan';
  if (d.isInfinite) return d > 0 ? 'inf' : '-inf';
  return d.toString();
}

/// Evaluates [expr] over [data] (a list of records, or one record). Never runs model text: the expression is
/// parsed with a fixed grammar and evaluated with plain loops.
///
/// With [withRefs], the result's rowRefs hold the ID (or else the index) of up to 1,000 matching rows; it is
/// off by default because finding the ID column costs a pass over the data.
ComputeResult runCompute(String expr, Object? data, {bool withRefs = false}) {
  final List<Object?> rows;
  if (data is List) {
    rows = data;
  } else if (data is Map) {
    rows = [data];
  } else {
    return _fail('Data must be a list of records');
  }
  if (rows.length > maxDatasetRows) return _fail('Dataset exceeds maximum limit of 1,000,000 rows');
  if (expr.length > 2000) return _fail('Expression too long');
  final _Query query;
  try {
    query = _parseExpression(expr);
  } on ComputeParseException catch (e) {
    if (e.message == 'Expression too long' || e.message == 'Expression nested too deeply') return _fail(e.message);
    return _fail('Parse error: ${e.message}');
  }
  _resolveQuery(query, rows);
  return _evaluate(query, rows, withRefs);
}

ComputeResult _evaluateRatio(_Ratio r, List<Object?> data, bool withRefs) {
  final numAgg = r.num.agg;
  if (r.den == null && !(numAgg is _Agg && numAgg.name == 'count')) {
    // percent(A) divides by the row count, which only makes sense when A counts rows
    final what = numAgg is _Agg ? numAgg.name : 'group';
    return _fail('${r.name} of a $what needs a denominator, for example ${r.name}(sum(x) where ..., sum(x))');
  }
  final num = _evaluate(r.num, data, withRefs);
  if (!num.ok) return num;
  Object? denValue = data.length;
  if (r.den != null) {
    final den = _evaluate(r.den!, data, false);
    if (!den.ok) return den;
    denValue = den.value;
  }
  for (final v in [num.value, denValue]) {
    if (!_isNum(v)) {
      return _fail('${r.name} needs numeric parts, got ${jsonEncode(v, toEncodable: (o) => o.toString())}');
    }
  }
  if (_cmp(denValue!, 0) == 0) return _fail('${r.name}: the denominator is 0');
  final value = _toDouble(num.value!) / _toDouble(denValue);
  return _success(r.percent ? value * 100 : value, num.matchedRows, num.rowRefs, num.rowRefsCapped);
}

ComputeResult _evaluate(_Query query, List<Object?> data, bool withRefs) {
  final agg = query.agg;
  if (agg is _Ratio) return _evaluateRatio(agg, data, withRefs);
  try {
    if (data.isEmpty) {
      if (agg is _GroupBy) {
        final many = agg.rankAll || agg.having != null || (agg.limit ?? 1) > 1;
        return _success(many ? <Object?>[] : null, 0, const [], false);
      }
      final name = (agg as _Agg).name;
      if (name == 'count' || name == 'count_distinct' || name == 'sum') return _success(0, 0, const [], false);
      return _success(null, 0, const [], false);
    }

    final paths = <List<String>>[];
    if (agg is _GroupBy) {
      paths.add(agg.groupPath);
      if (agg.agg.path != null) paths.add(agg.agg.path!);
    } else if ((agg as _Agg).path != null) {
      paths.add(agg.path!);
    }
    final cond = query.cond;
    if (cond != null) paths.addAll(_condPaths(cond));
    for (final p in paths) {
      _validatePath(p, data);
    }

    final matching = cond == null ? data : data.where((row) => _evalCond(cond, row)).toList();
    final matched = matching.length;
    final refs = <Object?>[];
    if (withRefs) {
      final idCol = findIdColumn(data);
      for (var i = 0; i < data.length && refs.length < rowRefsCap; i++) {
        final row = data[i];
        if (cond == null || _evalCond(cond, row)) {
          refs.add(idCol != null && row is Map && row.containsKey(idCol) ? row[idCol] : i);
        }
      }
    }
    final capped = withRefs && matched > rowRefsCap;
    ComputeResult ok(Object? value) => _success(value, matched, refs, capped);

    if (agg is _GroupBy) return _evaluateGroupBy(agg, cond, matching, ok);

    agg as _Agg;
    final name = agg.name;
    if (name == 'count') return ok(matched);
    final aggPath = agg.path;
    if (name == 'count_distinct') {
      if (aggPath == null) return _fail('count distinct requires column path');
      final unique = <String>{};
      for (final r in matching) {
        for (final v in _collectValues(r, aggPath, cond)) {
          if (v != null) unique.add(_distinctKey(v));
        }
      }
      return ok(unique.length);
    }
    if (aggPath == null) return _fail("Aggregate '$name' requires path");

    final values = <Object>[];
    var texts = 0;
    for (final r in matching) {
      for (final v in _collectValues(r, aggPath, cond)) {
        if (v == null) continue;
        if (v is String && (name == 'min' || name == 'max')) {
          values.add(v); // text and ISO timestamps compare as text
          texts++;
          continue;
        }
        if (!_isNum(v)) return _fail('Non-numeric value in $name: ${_str(v)}');
        values.add(v);
      }
    }
    if (texts > 0) {
      if (texts < values.length) return _fail('Mixed text and numbers in $name');
      final strings = values.cast<String>();
      return ok(strings.reduce((a, b) => (name == 'min' ? b.compareTo(a) < 0 : b.compareTo(a) > 0) ? b : a));
    }
    if (values.any((v) => v is double && !v.isFinite)) {
      return _fail('Value out of range in $name: a value is not a finite number');
    }
    if (name == 'sum') return ok(values.isEmpty ? 0 : exactSum(values));
    if (values.isEmpty) return ok(null);
    switch (name) {
      case 'avg':
        final avg = _exactAvg(values);
        if (!avg.isFinite) return _fail('Value out of range in avg: the result is not a finite number');
        return ok(avg);
      case 'min':
        return ok(values.reduce((a, b) => _cmp(b, a) < 0 ? b : a));
      case 'max':
        return ok(values.reduce((a, b) => _cmp(b, a) > 0 ? b : a));
      case 'median':
        final ordered = List<Object>.of(values)..sort(_cmp);
        final mid = ordered.length ~/ 2;
        if (ordered.length.isOdd) return ok(ordered[mid]);
        return ok(_toDouble(ordered[mid - 1]) / 2 + _toDouble(ordered[mid]) / 2); // the midpoint, no overflow
    }
    return _fail('Unknown aggregate $name');
  } on _EvalError catch (e) {
    return _fail(e.message);
  } catch (e) {
    return _fail('Evaluation error: $e');
  }
}

/// count distinct: a whole double counts as the integer it equals (1 and 1.0 are one value).
String _distinctKey(Object v) {
  if (v is double && _isWhole(v)) return 'n:${BigInt.from(v)}';
  if (v is int || v is BigInt) return 'n:$v';
  if (v is double) return 'f:$v';
  if (v is String) return 's:$v';
  if (v is bool) return 'b:$v';
  return 'o:${jsonEncode(v)}';
}

ComputeResult _evaluateGroupBy(_GroupBy g, _Cond? cond, List<Object?> matching, ComputeResult Function(Object?) ok) {
  // Group keys compare as JSON values: 1 and 1.0 are one group (Dart gives them the same hash).
  final groups = <Object, List<Object?>>{};
  for (final r in matching) {
    for (final key in _pathValues(r, g.groupPath)) {
      if (key != null) groups.putIfAbsent(key, () => []).add(r);
    }
  }
  if (groups.isEmpty) return ok(null);

  final sub = g.agg;
  final scores = <(double, int, Object)>[];
  var idx = 0;
  for (final MapEntry(key: key, value: rows) in groups.entries) {
    final i = idx++;
    double? score;
    if (sub.name == 'count') {
      score = rows.length.toDouble();
    } else {
      final vals = <Object>[];
      for (final r in rows) {
        for (final v in _collectValues(r, sub.path!, cond)) {
          if (v == null) continue;
          if (!_isNum(v)) return _fail('Non-numeric value in ${sub.name}: ${_str(v)}');
          vals.add(v);
        }
      }
      if (vals.isEmpty) {
        score = sub.name == 'sum' ? 0.0 : null;
      } else if (vals.any((v) => v is double && !v.isFinite)) {
        final total = vals.fold(0.0, (a, b) => a + _toDouble(b));
        score = sub.name == 'sum' ? total : total / vals.length;
      } else if (sub.name == 'sum') {
        final (total, scale) = _exactTotal(vals);
        score = double.parse(_decimalText(total, scale)); // the exact total, rounded once: groups rank by it
      } else {
        score = _exactAvg(vals);
      }
    }
    if (score != null) scores.add((score, i, key));
  }

  if (g.having != null) {
    final (op, bound) = g.having!;
    return ok([
      for (final s in scores)
        if (_compareValues(s.$1, op, bound)) s.$3
    ]);
  }
  if (g.rankAll) {
    final ordered = List.of(scores)..sort((a, b) => a.$1 != b.$1 ? b.$1.compareTo(a.$1) : a.$2 - b.$2);
    return ok([for (final s in ordered) s.$3]);
  }
  final sign = g.order == 'top' ? -1.0 : 1.0;
  final ordered = List.of(scores)
    ..sort((a, b) => sign * a.$1 != sign * b.$1 ? (sign * a.$1).compareTo(sign * b.$1) : a.$2 - b.$2);
  final limit = g.limit;
  if (limit != null && limit > 1) {
    if (ordered.length > limit && ordered[limit - 1].$1 == ordered[limit].$1) {
      final cut = ordered[limit - 1].$1;
      final tied = [
        for (final s in ordered)
          if (s.$1 == cut) _str(s.$3)
      ];
      return _fail('Tie at position $limit between groups: ${tied.join(', ')}');
    }
    return ok([for (final s in ordered.take(limit)) s.$3]);
  }
  if (ordered.isEmpty) return ok(null);
  final best = ordered[0].$1;
  final tied = [
    for (final s in ordered)
      if (s.$1 == best) s
  ]..sort((a, b) => a.$2 - b.$2);
  if (tied.length > 1) return _fail('Tie between groups: ${tied.map((s) => _str(s.$3)).join(', ')}');
  return ok(ordered[0].$3);
}

// ---------------------------------------------------------------------------
// Independent check
//
// A second, deliberately simple evaluator. It shares only the parser with runCompute: conditions and aggregates
// are recomputed with plain loops over plain top-level fields. Anything it cannot recompute exactly (nested
// paths, list fields, group-by, values of mixed types) is "not checked", never "passed".
// ---------------------------------------------------------------------------

class _NotCheckable implements Exception {
  final String reason;
  _NotCheckable(this.reason);
}

Object? _flat(Object? row, List<String>? path) {
  if (path == null || path.length != 1 || row is! Map) throw _NotCheckable('nested path');
  final v = row[path[0]];
  if (v is List || v is Map) throw _NotCheckable('list or object field');
  return v;
}

bool _sameKind(Object a, Object b) =>
    (_isNum(a) && _isNum(b)) || (a is String && b is String) || (a is bool && b is bool);

bool _plainEquals(Object a, Object b) => _isNum(a) && _isNum(b) ? _cmp(a, b) == 0 : a == b;

bool _holds(_Cond c, Object? row) {
  switch (c) {
    case _And():
      return _holds(c.left, row) && _holds(c.right, row);
    case _Or():
      return _holds(c.left, row) || _holds(c.right, row);
    case _Not():
      return !_holds(c.inner, row);
    case _IsNull():
      return _flat(row, c.path) == null;
    case _IsNotNull():
      return _flat(row, c.path) != null;
    case _IsMissing() || _IsPresent():
      c as _PathCond;
      if (c.path.length != 1 || row is! Map) throw _NotCheckable('nested path');
      final there = row.containsKey(c.path[0]);
      return c is _IsMissing ? !there : there;
    case _In():
      final v = _flat(row, c.path);
      if (v == null) return false;
      for (final t in c.values) {
        if (!_sameKind(v, t)) throw _NotCheckable('mixed types');
        if (_plainEquals(v, t)) return true;
      }
      return false;
    case _Compare():
      final v = _flat(row, c.path);
      final t = c.value;
      if (v == null) {
        if (c.op == '=') return false;
        if (c.op == '!=') return true;
        return false;
      }
      if (!_sameKind(v, t) || (v is bool && c.op != '=' && c.op != '!=')) throw _NotCheckable('mixed types');
      if (v is bool) return c.op == '=' ? v == t : v != t;
      final r = v is String ? v.compareTo(t as String) : _cmp(v, t);
      if (_isNaN(v) || _isNaN(t)) return c.op == '!=';
      return switch (c.op) {
        '=' => r == 0,
        '!=' => r != 0,
        '<' => r < 0,
        '<=' => r <= 0,
        '>' => r > 0,
        _ => r >= 0,
      };
  }
}

/// The decimal total of numbers as written (1e14 + 0.001 - 1e14 is 0.001), rounded once to a double; null when
/// a value is too small to scale (more than 40 decimal places). Kept apart from the evaluator's exact sum.
double? _decimalTotalAsWritten(List<Object> values) {
  var total = BigInt.zero;
  var scale = 0;
  for (final v in values) {
    final parts = '$v'.split('e');
    final mantissa = parts[0].split('.');
    var digits = mantissa[0] + (mantissa.length > 1 ? mantissa[1] : '');
    var s = (mantissa.length > 1 ? mantissa[1].length : 0) - (parts.length > 1 ? int.parse(parts[1]) : 0);
    if (s > 40) return null;
    if (s < 0) {
      digits += '0' * -s;
      s = 0;
    }
    if (s > scale) {
      total *= BigInt.from(10).pow(s - scale);
      scale = s;
    }
    total += BigInt.parse(digits) * BigInt.from(10).pow(scale - s);
  }
  return double.parse('${total}e-$scale');
}

Object? _recompute(_Query q, List<Object?> data) {
  final agg = q.agg;
  if (agg is _Ratio) {
    final num = _recompute(agg.num, data);
    final den = agg.den != null ? _recompute(agg.den!, data) : data.length;
    if (!_isNum(num) || !_isNum(den) || _cmp(den!, 0) == 0) throw _NotCheckable('ratio part is not a number');
    return _toDouble(num!) / _toDouble(den) * (agg.percent ? 100 : 1);
  }
  if (agg is! _Agg) throw _NotCheckable('group-by');
  final cond = q.cond;
  final rows = cond == null ? data : data.where((r) => _holds(cond, r)).toList();
  if (agg.name == 'count') return rows.length;
  final values = [
    for (final r in rows)
      if (_flat(r, agg.path) case final Object v) v
  ];
  if (agg.name == 'count_distinct') {
    if (values.any((v) => v is bool) && values.any(_isNum)) throw _NotCheckable('mixed types');
    return {
      for (final v in values)
        _isNum(v) ? 'n:${_isWhole(v) ? _asBigWhole(v) : _toDouble(v)}' : (v is String ? 's:$v' : 'b:$v')
    }.length;
  }
  if ((agg.name == 'min' || agg.name == 'max') && values.isNotEmpty && values.every((v) => v is String)) {
    final s = values.cast<String>();
    return s.reduce((a, b) => (agg.name == 'min' ? b.compareTo(a) < 0 : b.compareTo(a) > 0) ? b : a);
  }
  if (values.any((v) => !_isNum(v))) throw _NotCheckable('non-numeric values');
  if (values.any((v) => v is double && !v.isFinite)) throw _NotCheckable('value out of range');
  if (agg.name == 'sum') {
    // Whole numbers are recounted exactly (a whole double as the integer it is written as), so a total past 2^53
    // cannot agree with a rounded one.
    if (values.every(_isWhole)) {
      var total = BigInt.zero;
      for (final v in values) {
        final (d, s) = _asWritten(v);
        total += s == 0 ? d : d ~/ _ten.pow(s);
      }
      return total;
    }
    return _decimalTotalAsWritten(values) ?? values.fold<double>(0.0, (a, b) => a + _toDouble(b));
  }
  if (values.isEmpty) return null;
  switch (agg.name) {
    case 'avg':
      final exact = _decimalTotalAsWritten(values);
      if (exact != null && exact.isFinite) return exact / values.length;
      return values.fold<double>(0.0, (a, b) => a + _toDouble(b) / values.length); // divide first: no overflow
    case 'min':
      return values.reduce((a, b) => _cmp(b, a) < 0 ? b : a);
    case 'max':
      return values.reduce((a, b) => _cmp(b, a) > 0 ? b : a);
    case 'median':
      final s = List<Object>.of(values)..sort(_cmp);
      final m = s.length ~/ 2;
      return s.length.isOdd ? s[m] : (_toDouble(s[m - 1]) + _toDouble(s[m])) / 2;
  }
  throw _NotCheckable(agg.name);
}

final _wholeText = RegExp(r'^-?[0-9]+$');
final _decimalTextRe = RegExp(r'^-?[0-9]+(\.[0-9]+)?$');
final _twoTo53 = BigInt.two.pow(53);

BigInt? _asBigWhole(Object v) {
  if (v is int) return BigInt.from(v);
  if (v is BigInt) return v;
  if (v is double && _isWhole(v)) return BigInt.from(v);
  return null;
}

bool _close(Object? a, Object? b) {
  if (a == null || b == null) return a == null && b == null;
  if (a is String && b is String) return a == b;
  if (a is String || b is String) {
    // an exact total given as digits against a number: whole numbers must match exactly, decimals within tolerance
    final text = (a is String ? a : b) as String;
    final num = a is String ? b : a;
    if (_wholeText.hasMatch(text)) {
      final w = _asBigWhole(num);
      return w != null && w == BigInt.parse(text);
    }
    if (!_decimalTextRe.hasMatch(text)) return false;
    a = double.parse(text);
    b = num;
  }
  final aInt = a is int || a is BigInt, bInt = b is int || b is BigInt;
  if (aInt && bInt) return _cmp(a, b) == 0; // whole numbers: exact, so a rounded total is a mismatch
  if (aInt != bInt) {
    final x = aInt ? a : b, y = aInt ? b : a;
    final bx = _asBigWhole(x)!;
    if (bx.abs() > _twoTo53 || _toDouble(y).abs() > _twoTo53.toDouble()) {
      final by = _asBigWhole(y);
      return by != null && by == bx;
    }
  }
  final x = _toDouble(a), y = _toDouble(b);
  final scale = [1.0, x.abs(), y.abs()].reduce((p, q) => p > q ? p : q);
  return (x - y).abs() <= 1e-9 * scale;
}

/// Recomputes [expr] over [data] independently of [runCompute] and compares the result with [value]: "passed",
/// "mismatch: ..." or "not checked: (reason)" (for queries outside the simple evaluator: nested paths, list
/// fields, group-by, mixed types). A whole sum is recounted exactly, so a rounded total is a mismatch.
String verifyResult(String expr, Object? data, Object? value) {
  final Object? expected;
  try {
    final List<Object?> rows;
    if (data is List) {
      rows = data;
    } else if (data is Map) {
      rows = [data];
    } else {
      return 'not checked: data is not a list of records';
    }
    final q = _parseExpression(expr);
    _resolveQuery(q, rows);
    expected = _recompute(q, rows);
  } on _NotCheckable catch (e) {
    return 'not checked: ${e.reason}';
  } on ComputeParseException {
    return 'not checked: ParseError';
  } catch (e) {
    return 'not checked: ${e.runtimeType}'; // the check must never break the caller
  }
  if (value != null && !_isNum(value) && value is! String) return 'not checked: non-numeric result';
  return _close(value, expected) ? 'passed' : 'mismatch: compute=${_str(value)}, recount=${_str(expected)}';
}

// ---------------------------------------------------------------------------
// Schema card
// ---------------------------------------------------------------------------

final _isoTs = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$');

/// The schema card a model reads instead of the rows: row count, then each column with its type, null and
/// missing counts, and its range or values. Byte for byte the card of the other SDKs.
String generateSchemaCard(Object? data) {
  if (data is! List || data.isEmpty) return 'Table: 0 rows\nColumns:';
  final lines = ['Table: ${data.length} rows', 'Columns:'];

  List<String> explore(Object? obj, [String prefix = '']) {
    final paths = <String>[];
    if (obj is Map) {
      for (final e in obj.entries) {
        final p = prefix.isEmpty ? '${e.key}' : '$prefix.${e.key}';
        final v = e.value;
        if (v is Map) {
          paths.addAll(explore(v, p));
        } else if (v is List) {
          paths.add('$p[]');
          if (v.isNotEmpty && v[0] is Map) paths.addAll(explore(v[0], '$p[]'));
        } else {
          paths.add(p);
        }
      }
    }
    return paths;
  }

  final cols = <String>{};
  for (final r in data.take(50)) {
    cols.addAll(explore(r));
  }

  Object? getSingle(Object? r, List<String> parts) {
    if (r == null || parts.isEmpty) return r;
    var curr = parts[0];
    if (curr.endsWith('[]')) curr = curr.substring(0, curr.length - 2);
    return r is Map ? getSingle(r[curr], parts.sublist(1)) : null;
  }

  List<Object?> getVals(Object? r, List<String> parts) {
    if (r == null || parts.isEmpty) return const [];
    final curr = parts[0];
    final rest = parts.sublist(1);
    if (curr.endsWith('[]')) {
      if (r is Map) {
        final v = r[curr.substring(0, curr.length - 2)];
        if (v is List) {
          return [
            for (final item in v) ...(rest.isNotEmpty ? getVals(item, rest) : [item])
          ];
        }
      }
      return const [];
    }
    if (r is! Map) return const [];
    final val = r[curr];
    if (rest.isEmpty) return val != null ? [val] : const [];
    return getVals(val, rest);
  }

  for (final col in cols) {
    if (col.endsWith('[]')) {
      final baseParts = col.substring(0, col.length - 2).split('.');
      final lens = <int>[];
      var nulls = 0;
      for (final r in data) {
        final v = getSingle(r, baseParts);
        if (v is List) {
          lens.add(v.length);
        } else {
          nulls++;
        }
      }
      final minL = lens.isEmpty ? 0 : lens.reduce((a, b) => a < b ? a : b);
      final maxL = lens.isEmpty ? 0 : lens.reduce((a, b) => a > b ? a : b);
      lines.add('- $col (list of $minL..$maxL${nulls > 0 ? ', nulls: $nulls' : ''})');
      continue;
    }

    final parts = col.split('.');
    final vals = [for (final r in data) ...getVals(r, parts)];
    var nulls = 0, missing = 0;
    if (col.contains('[]')) {
      final idx = col.indexOf('[]');
      final listParts = col.substring(0, idx).split('.');
      final subParts = idx + 3 < col.length ? col.substring(idx + 3).split('.') : <String>[];
      for (final r in data) {
        var objs = <Object?>[r];
        for (final p in listParts) {
          objs = [
            for (final o in objs)
              if (o is Map && o.containsKey(p)) o[p]
          ];
        }
        for (final o in objs) {
          if (o is! List) continue;
          for (final item in o) {
            final iv = getVals(item, subParts);
            if (iv.isEmpty || iv.contains(null)) nulls++;
          }
        }
      }
    } else {
      for (final r in data) {
        if (!_fieldPresent(r, parts).contains(true)) {
          missing++; // the field is not there at all
          continue;
        }
        final rv = getVals(r, parts);
        if (rv.isEmpty || rv.contains(null)) nulls++;
      }
    }

    final present = vals.whereType<Object>().toList();
    String type, desc;
    if (present.isEmpty) {
      type = 'null';
      desc = 'null [all null]';
    } else if (present.every((v) => v is bool)) {
      type = 'boolean';
      final distinct = present.cast<bool>().toSet().toList()..sort((a, b) => (a ? 1 : 0) - (b ? 1 : 0));
      desc = '[${distinct.join(', ')}]';
    } else if (present.every(_isNum)) {
      type = 'number';
      final minV = present.reduce((a, b) => _cmp(b, a) < 0 ? b : a);
      final maxV = present.reduce((a, b) => _cmp(b, a) > 0 ? b : a);
      final examples = <String>{};
      for (final v in present) {
        examples.add(_fmtNumber(v));
        if (examples.length == 3) break;
      }
      desc = '${_fmtNumber(minV)}..${_fmtNumber(maxV)} [e.g. ${examples.join(', ')}]';
    } else {
      type = 'string';
      final distinct = <String>{for (final v in present) _str(v)}.toList();
      if (distinct.length <= 30) {
        desc = '[${(List.of(distinct)..sort()).map(jsonEncode).join(', ')}]';
      } else if (distinct.every(_isoTs.hasMatch)) {
        final sorted = List.of(distinct)..sort();
        desc = '${distinct.length} timestamps, ${sorted.first}..${sorted.last}';
      } else {
        desc = '${distinct.length} values [e.g. ${distinct.take(3).map(jsonEncode).join(', ')}]';
      }
    }
    final typeDesc = StringBuffer(type);
    if (nulls > 0) typeDesc.write(', nulls: $nulls');
    if (missing > 0) typeDesc.write(', missing: $missing');
    lines.add('- $col ($typeDesc): $desc');
  }
  return lines.join('\n');
}

/// A whole number as its integer digits, else the double as written.
String _fmtNumber(Object v) {
  if (v is int || v is BigInt) return '$v';
  final d = v as double;
  if (_isWhole(d)) return BigInt.from(d).toString();
  return _pyFloat(d);
}

// ---------------------------------------------------------------------------
// Prompts and answers
// ---------------------------------------------------------------------------

final _answerFormat = RegExp(r'\s*(?:Respond|Reply|Answer) (?:with )?only[^.?!]*[.?!]?\s*$', caseSensitive: false);

/// The question without a trailing answer-format sentence ("Respond with only the number."): the compute
/// prompt asks for an expression, and models obey the last instruction they read.
String questionForCompute(String? question) {
  final q = question?.trim() ?? '';
  final stripped = q.replaceFirst(_answerFormat, '').trim();
  return stripped.isEmpty ? q : stripped;
}

/// What a compute prompt shows of the data: [schema] (the schema card) or [full] (the data itself).
enum ComputeView {
  /// The schema card: row count and, per column, the type, nulls and the range or the values.
  schema,

  /// The data itself as readable JDogo, with the instruction that explains it, the row count and, from 20
  /// rows, numbered rows. More input tokens than the schema card, but the model sees the values.
  full,
}

/// The compute prompt: [computeInstruction], the schema card of [data] (or with [ComputeView.full], the data
/// itself as readable JDogo), then the question. Byte for byte the text of Python's format_compute_prompt
/// and TypeScript's and Java's formatComputePrompt with the same view.
String formatComputePrompt(String question, Object? data, {ComputeView view = ComputeView.schema}) => switch (view) {
      ComputeView.schema =>
        '$computeInstruction\n\nSchema:\n${generateSchemaCard(data)}\n\nQuestion: ${questionForCompute(question)}',
      ComputeView.full => '$computeInstruction\n\n${fullDataBlock(data)}\n\nQuestion: ${questionForCompute(question)}',
    };

/// The routing prompt: [computeRoutingInstruction], the schema card of [data], then the question. The model
/// answers with an expression or NEED_ROWS.
String formatRoutingPrompt(String question, Object? data) =>
    '$computeRoutingInstruction\n\n${generateSchemaCard(data)}\n\nQuestion: ${questionForCompute(question)}';

final _fence = RegExp(r'```(?:[a-zA-Z0-9_]*\n)?([\s\S]*?)```');
final _label = RegExp(r'^(?:expression|query|answer|compute)\s*:\s*', caseSensitive: false);

/// The expression in a model reply, or null. A line is accepted only when it parses completely, after
/// stripping code fences, a leading label ('Expression:', 'Query:', 'Answer:', 'Compute:'), surrounding
/// backticks and a trailing period. A reply that says NEED_ROWS gives null.
String? parseComputeAnswer(String? text) {
  if (text == null || text.isEmpty || isNeedRows(text)) return null;
  var cleaned = text.trim();
  final fence = _fence.firstMatch(cleaned);
  if (fence != null) cleaned = fence[1]!.trim();
  String unquote(String s) =>
      s.length >= 2 && s.startsWith('`') && s.endsWith('`') ? s.substring(1, s.length - 1).trim() : s;
  for (var line in cleaned.split(RegExp(r'\r\n|\r|\n'))) {
    line = line.trim();
    if (line.isEmpty) continue;
    line = unquote(line.replaceFirst(_label, '').trim());
    if (line.endsWith('.')) line = line.substring(0, line.length - 1).trim();
    line = unquote(line);
    if (line.isEmpty) continue;
    if (isValidExpression(line)) return line;
  }
  return null;
}
