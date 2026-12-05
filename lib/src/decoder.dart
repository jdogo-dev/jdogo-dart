/// The document reader. It reads every document kind and any JSON text, and never falls back to a
/// looser reading that invents values (spec 2.1 rule 10.4).
library;

import 'encoder.dart' show Field, Kind;
import 'readable.dart' show numberToken;
import 'text.dart';
import 'time_column.dart';
import 'value.dart';

/// Marks a cell or value that is not there (as opposed to null).
const Object _absent = _Absent();

class _Absent {
  const _Absent();
}

class _Cursor {
  _Cursor(this.s, this.maxDepth, this.maxCollection, [this.maxExpansion = defaultMaxExpansion]);

  final String s;
  final int maxDepth;
  final int maxCollection;
  final int maxExpansion;
  int expansion = 0;
  int p = 0;
  int depth = 0;

  /// Counts a copied value (spec 2.3.2 rule 8.1) and fails past the expansion limit (rule 8.2).
  void copy(int size) {
    expansion += size;
    if (expansion > maxExpansion) {
      throw JDogoLimitException('Maximum expansion exceeded: more than $maxExpansion characters copied by '
          "constants, dictionaries, prefixes, suffixes and '^' cells");
    }
  }

  /// The length of s[start, end) without the spaces and tabs at its end (rule 8.1: text as written).
  int writtenSize(int start, int end) {
    while (end > start && (s.codeUnitAt(end - 1) == _sp || s.codeUnitAt(end - 1) == _tab)) {
      end--;
    }
    return end - start;
  }

  bool get eof => p >= s.length;
  int peek() => s.codeUnitAt(p);
  bool at(int c) => p < s.length && s.codeUnitAt(p) == c;

  Never fail(String message) => throw JDogoFormatException(message, s, p);

  void expect(int c) {
    if (c == _nl && s.startsWith('\r\n', p)) p++; // Windows line endings, as Java accepts them
    if (!at(c)) fail("expected '${String.fromCharCode(c)}'");
    p++;
  }

  void enter() {
    if (++depth > maxDepth) {
      throw JDogoLimitException('Maximum deserialization depth exceeded: $depth > $maxDepth');
    }
  }

  void leave() => depth--;

  void checkSize(int n) {
    if (n >= maxCollection) throw JDogoLimitException('Maximum collection size exceeded');
  }

  /// Skips spaces and tabs, and line breaks too when [newlines] (inside brackets), as JSON does.
  void skipWs([bool newlines = false]) {
    while (p < s.length) {
      final c = s.codeUnitAt(p);
      if (c == _sp || c == _tab || (newlines && (c == _nl || c == _cr))) {
        p++;
      } else {
        return;
      }
    }
  }
}

const _sp = 0x20, _tab = 0x09, _nl = 0x0A, _cr = 0x0D;
const _comma = 0x2C, _semi = 0x3B, _colon = 0x3A, _quote = 0x22, _tilde = 0x7E, _caret = 0x5E;
const _lbr = 0x5B, _rbr = 0x5D, _lbrace = 0x7B, _rbrace = 0x7D, _lpar = 0x28, _rpar = 0x29;

String _trimEnd(String s) {
  var e = s.length;
  while (e > 0 && (s.codeUnitAt(e - 1) == _sp || s.codeUnitAt(e - 1) == _tab)) {
    e--;
  }
  return s.substring(0, e);
}

String _clip(String s) => s.length > 40 ? s.substring(0, 40) : s;

// ------------------------------------------------------------------ tokens

extension on _Cursor {
  String parseQuoted() {
    expect(_quote);
    final b = StringBuffer();
    while (!eof) {
      final c = peek();
      p++;
      if (c == _quote) return b.toString();
      if (c != 0x5C) {
        b.writeCharCode(c); // raw control characters are allowed, as in Java
        continue;
      }
      if (eof) fail('unterminated string escape');
      final esc = s[p++];
      switch (esc) {
        case '"' || r'\' || '/':
          b.write(esc);
        case 'b':
          b.write('\b');
        case 'f':
          b.write('\f');
        case 'n':
          b.write('\n');
        case 'r':
          b.write('\r');
        case 't':
          b.write('\t');
        case 'u':
          final hex = p + 4 <= s.length ? s.substring(p, p + 4) : '';
          if (!RegExp(r'^[0-9a-fA-F]{4}$').hasMatch(hex)) fail('invalid unicode escape');
          b.writeCharCode(int.parse(hex, radix: 16));
          p += 4;
        default:
          fail('invalid escape \\$esc'); // only JSON escapes, as Java and Python
      }
    }
    fail('unterminated quoted string');
  }

  /// Reads up to a structural character (a dictionary index or difference cell).
  String parseToken(bool inWrap) {
    final start = p;
    while (!eof) {
      final c = peek();
      if (c == _comma ||
          c == _nl ||
          c == _cr ||
          c == _lbr ||
          c == _rbr ||
          c == _lbrace ||
          c == _rbrace ||
          c == _colon ||
          c == _semi ||
          (inWrap && (c == _lpar || c == _rpar))) {
        break;
      }
      p++;
    }
    return _trimEnd(s.substring(start, p));
  }

  /// A bare value runs to the next ',', ']', '}', ';' or line end (and ')' inside a wrap), as in Java:
  /// ':' and brackets inside it are text (timestamps, URLs).
  String parseValueToken(bool inWrap) {
    final start = p;
    while (!eof && !_endsValue(peek(), inWrap)) {
      p++;
    }
    return _trimEnd(s.substring(start, p));
  }

  // ---------------------------------------------------------------- inline values

  /// One value, with the whitespace around it skipped (line breaks too when [newlines]).
  Object? parseValue(bool inWrap, [bool newlines = false]) {
    skipWs(newlines);
    final v = parseValueRaw(inWrap);
    if (!identical(v, _absent)) skipWs(newlines);
    return v;
  }

  Object? parseValueRaw(bool inWrap) {
    if (eof || _endsValue(peek(), inWrap)) return _absent;
    switch (peek()) {
      case _quote:
        return parseQuoted();
      case _lbr:
        return parseList(inWrap);
      case _lbrace:
        return parseObject(inWrap);
    }
    return scalar(parseValueToken(inWrap));
  }

  List<Object?> parseList(bool inWrap) {
    enter();
    p++;
    final list = <Object?>[];
    skipWs(true);
    while (!eof && peek() != _rbr) {
      checkSize(list.length);
      final v = parseValueRaw(inWrap);
      if (identical(v, _absent)) fail('empty array element'); // never invent a null
      list.add(v);
      skipWs(true);
      if (at(_semi) || at(_comma)) {
        p++;
        skipWs(true);
        if (at(_rbr)) fail('empty array element'); // a trailing comma, as Java rejects it
        continue;
      }
      break;
    }
    expect(_rbr);
    leave();
    return list;
  }

  Map<String, Object?> parseObject(bool inWrap) {
    enter();
    p++;
    final obj = <String, Object?>{};
    skipWs(true);
    while (!eof && peek() != _rbrace) {
      String key;
      if (peek() == _quote) {
        key = parseQuoted();
        skipWs(true);
      } else {
        final start = p; // as Java: an unquoted key runs to the ':'
        while (!eof && peek() != _colon) {
          p++;
        }
        key = s.substring(start, p).replaceFirst(RegExp(r'[ \t\r\n]+$'), '');
      }
      expect(_colon);
      skipWs(true);
      final v = parseValueRaw(inWrap);
      if (identical(v, _absent)) fail('empty object value'); // never invent a null
      obj[key] = v;
      skipWs(true);
      if (at(_comma)) {
        p++;
        skipWs(true);
        if (at(_rbrace)) fail('trailing comma in object');
        continue;
      }
      break;
    }
    expect(_rbrace);
    leave();
    return obj;
  }

  /// A bare token: '~' and 'null' are null, 'true' and 'false' booleans, a number (spec 2.1 rule 5) an
  /// int, BigInt or double, and anything else text.
  Object? scalar(String tok) {
    switch (tok) {
      case '~' || 'null':
        return null;
      case 'true':
        return true;
      case 'false':
        return false;
    }
    return looksNumeric(tok) ? number(tok) : tok;
  }

  Object number(String tok) {
    if (isIntegerToken(tok)) return integerValue(tok);
    final d = double.parse(tok);
    // Too large for a 64-bit double: an error, not Infinity (spec 2.1 rule 5.5).
    if (d.isInfinite) fail('number out of range: ${_clip(tok)}');
    return d;
  }

  // ---------------------------------------------------------------- the header

  List<Field> parseSpecs() {
    enter();
    final fields = <Field>[];
    while (true) {
      fields.add(parseSpec());
      if (!at(_comma)) break;
      p++;
    }
    leave();
    return fields;
  }

  Field parseSpec() {
    skipWs();
    String name;
    if (at(_quote)) {
      name = parseQuoted();
      skipWs();
    } else {
      final start = p;
      while (!eof && !'{[?=@+^\$,}\n\r'.contains(s[p])) {
        p++;
      }
      name = _trimEnd(s.substring(start, p));
      if (name.isEmpty) fail('expected a field name'); // an empty name is written as ""
    }
    final f = Field(name);
    if (eof) return f;
    switch (s[p]) {
      case '{':
        p++;
        f
          ..kind = Kind.obj
          ..sub = parseSpecs();
        expect(_rbrace);
      case '?':
        p++;
        expect(_lbrace);
        f
          ..kind = Kind.obj
          ..wrapped = true
          ..sub = parseSpecs();
        expect(_rbrace);
      case '[':
        p++;
        expect(_rbr);
        if (at(0x3F)) {
          p++;
          f.wrapped = true;
        }
        expect(_lbrace);
        f
          ..kind = Kind.arr
          ..sub = parseSpecs();
        expect(_rbrace);
      case '=':
        p++;
        skipWs();
        final start = p;
        final v = parseValueRaw(false);
        if (identical(v, _absent)) fail('empty constant');
        f.constSize = writtenSize(start, p);
        skipWs();
        f
          ..kind = Kind.constant
          ..constVal = v;
      case '@':
        p++;
        final dict = <String>[];
        final sizes = <int>[];
        while (true) {
          // Read like Java's readRaw: up to , ] } ; or the line end; ':' and brackets are text.
          final start = p;
          dict.add(at(_quote) ? parseQuoted() : parseValueToken(false));
          sizes.add(writtenSize(start, p));
          if (!at(_semi)) break;
          p++;
        }
        f
          ..kind = Kind.dict
          ..dict = dict
          ..dictSizes = sizes;
      case '^' || '\$' || '+':
        parseModifiers(f);
    }
    return f;
  }

  /// ^prefix, $suffix and + (differences) in any order, or '+t' / '+t3' alone.
  void parseModifiers(Field f) {
    while (!eof && '^\$+'.contains(s[p])) {
      final mod = s[p++];
      if (mod == '+') {
        if (at(0x74)) {
          // 't'
          if (f.kind == Kind.affix) fail("'+t' cannot follow a prefix or suffix");
          p++;
          f.timeUnit = unitSeconds;
          if (at(0x33)) {
            p++;
            f.timeUnit = unitMillis;
          }
          f
            ..kind = Kind.time
            ..delta = true;
          if (!eof && '^\$+'.contains(s[p])) fail("'+t' takes no other modifier");
          return;
        }
        if (f.kind != Kind.affix) f.kind = Kind.delta;
        f.delta = true;
        continue;
      }
      f.kind = Kind.affix;
      String val;
      final affixStart = p;
      if (at(_quote)) {
        val = parseQuoted();
      } else {
        final stop = mod == '^' ? '+,}\n\r;\$' : '+,}\n\r;^';
        final start = p;
        while (!eof && !stop.contains(s[p])) {
          p++;
        }
        val = _trimEnd(s.substring(start, p));
      }
      f.affixSize += writtenSize(affixStart, p);
      if (mod == '^') {
        f.prefix = val;
      } else {
        f.suffix = val;
      }
    }
  }

  // ---------------------------------------------------------------- rows

  bool get atCellEnd => eof || peek() == _comma || peek() == _nl || peek() == _cr;

  /// Reads one row's cells into [target]; [started] says whether a cell came before on this line.
  bool parseFields(List<Field> fields, Map<String, Object?> target, bool started, bool inWrap) {
    for (final f in fields) {
      if (f.kind == Kind.constant) {
        copy(f.constSize);
        target[f.name] = _copy(f.constVal); // each row gets its own copy of a list or map
        continue;
      }
      if (f.kind == Kind.obj && !f.wrapped) {
        // An unwrapped object writes no separator of its own: its fields are cells of this row.
        final sub = <String, Object?>{};
        started = parseFields(f.sub, sub, started, inWrap);
        target[f.name] = sub;
        continue;
      }
      if (started) {
        skipWs();
        expect(_comma); // every cell after the first needs its ',', so a cut-off row is an error
      }
      started = true;
      skipWs();
      switch (f.kind) {
        case Kind.obj:
          if (atCellEnd) {
          } else if (peek() == _tilde) {
            p++;
            target[f.name] = null;
          } else if (peek() == _lpar) {
            p++;
            final sub = <String, Object?>{};
            parseFields(f.sub, sub, false, true);
            expect(_rpar);
            target[f.name] = sub;
          }
        case Kind.arr:
          if (atCellEnd) {
          } else if (peek() == _tilde) {
            p++;
            target[f.name] = null;
          } else if (peek() == _lbr) {
            p++;
            target[f.name] = parseItems(f, inWrap);
          }
        default:
          // An empty cell (field absent) ends at ',' or the line, or at ';' / ']' inside a list item
          // and ')' inside a wrap.
          if (atCellEnd || peek() == _semi || peek() == _rbr || (inWrap && peek() == _rpar)) continue;
          final v = parseLeaf(f, inWrap);
          if (!identical(v, _absent)) target[f.name] = v;
      }
    }
    skipWs();
    return started;
  }

  /// A list-of-objects cell after its '[': '[]' is empty; otherwise one item per ';'. A wrapped item is
  /// '(...)' or '~'; an unwrapped item may be empty.
  List<Object?> parseItems(Field f, bool inWrap) {
    final list = <Object?>[];
    if (at(_rbr)) {
      p++;
      return list;
    }
    while (true) {
      checkSize(list.length);
      if (f.wrapped && at(_tilde)) {
        p++;
        list.add(null);
      } else {
        final wrapped = f.wrapped;
        if (wrapped) expect(_lpar);
        final sub = <String, Object?>{};
        parseFields(f.sub, sub, false, wrapped || inWrap);
        if (wrapped) expect(_rpar);
        list.add(sub);
      }
      if (at(_semi)) {
        p++;
        continue;
      }
      expect(_rbr);
      return list;
    }
  }

  Object? parseLeaf(Field f, bool inWrap) {
    switch (f.kind) {
      case Kind.dict:
        final tok = parseToken(inWrap);
        final idx = RegExp(r'^[0-9]+$').hasMatch(tok) ? int.tryParse(tok) : null;
        if (idx == null || idx >= f.dict.length) fail('dictionary index out of range: "$tok"');
        copy(f.dictSizes[idx]);
        return f.dict[idx];
      case Kind.affix:
        if (at(_tilde)) {
          p++;
          return null;
        }
        copy(f.affixSize);
        if (f.delta) return '${f.prefix}${runningValue(f, inWrap)}${f.suffix}';
        final mid = at(_quote) ? parseQuoted() : parseValueToken(inWrap);
        return '${f.prefix}$mid${f.suffix}';
      case Kind.delta:
        return runningValue(f, inWrap);
      case Kind.time:
        final cur = deltaSum(f, inWrap);
        final text = formatTimestamp(f.timeUnit, cur);
        if (text == null) fail('timestamp out of range');
        f.prev = cur;
        return text;
      default:
    }
    if (!inWrap && peek() == _caret) {
      var q = p + 1;
      while (q < s.length && (s.codeUnitAt(q) == _sp || s.codeUnitAt(q) == _tab)) {
        q++;
      }
      if (q >= s.length || ',]};\n\r'.contains(s[q])) {
        p++;
        copy(f.prevSize);
        return _copy(f.prevVal);
      }
    }
    final cellStart = p;
    final v = parseValueRaw(inWrap); // parseFields has skipped the spaces before the cell
    if (!identical(v, _absent)) {
      f.prevVal = v;
      f.prevSize = writtenSize(cellStart, p);
      skipWs();
    }
    return v;
  }

  int runningValue(Field f, bool inWrap) => f.prev = deltaSum(f, inWrap);

  /// Reads a difference ('-'? and ASCII digits, as Java reads it) and adds it to the running value;
  /// outside 64 bits is an error.
  int deltaSum(Field f, bool inWrap) {
    final tok = parseToken(inWrap);
    if (!RegExp(r'^-?[0-9]+$').hasMatch(tok)) fail('expected integer, got "${_clip(tok)}"');
    final diff = int.tryParse(tok) ?? fail('integer out of range');
    final prev = f.prev;
    if (prev == null) return diff;
    final cur = prev + diff;
    if ((diff > 0 && cur < prev) || (diff < 0 && cur > prev)) fail('integer out of range');
    return cur;
  }

  // ---------------------------------------------------------------- record lines ('@:')

  Object? readHybridScalar(bool denseCell) {
    if (eof) fail('missing value');
    final c = peek();
    if (c == _quote) return parseQuoted();
    // Ends at the bracket: the space after it separates the next field (spec 2.3 rule 7.1).
    if (!denseCell && (c == _lbrace || c == _lbr)) return parseValueRaw(false);
    final start = p;
    while (!eof) {
      final x = peek();
      if (x == _sp || x == _nl || (denseCell && x == _comma)) break;
      p++;
    }
    final tok = s.substring(start, p);
    switch (tok) {
      case '':
        fail('empty value');
      case '~':
        return null;
      case 'true':
        return true;
      case 'false':
        return false;
    }
    return numberToken.hasMatch(tok) ? number(tok) : tok;
  }

  List<Object?> decodeHybrid() {
    p = 2;
    final dense = <String>[];
    while (!eof && peek() != _nl) {
      final start = p;
      while (!eof && peek() != _comma && peek() != _nl) {
        p++;
      }
      dense.add(s.substring(start, p));
      if (at(_comma)) p++;
    }
    final rows = <Object?>[];
    while (!eof) {
      expect(_nl);
      checkSize(rows.length);
      final row = <String, Object?>{};
      for (var i = 0; i < dense.length; i++) {
        if (i > 0) expect(_comma);
        row[dense[i]] = readHybridScalar(true);
      }
      var first = dense.isEmpty;
      while (!eof && peek() != _nl) {
        if (!first) expect(_sp);
        first = false;
        final start = p;
        while (!eof && peek() != 0x3D && peek() != _sp && peek() != _nl) {
          p++;
        }
        final key = s.substring(start, p);
        if (key.isEmpty) fail('empty field name');
        expect(0x3D);
        row[key] = readHybridScalar(false);
      }
      rows.add(row);
    }
    return rows;
  }

  List<Object?> decodeMatrix() {
    p = 3;
    final rows = <Object?>[];
    while (!eof) {
      expect(_nl);
      checkSize(rows.length);
      final row = <Object?>[];
      while (true) {
        final v = parseValue(false);
        if (identical(v, _absent)) fail('empty matrix cell');
        row.add(v);
        if (!at(_comma)) break;
        p++;
      }
      rows.add(row);
    }
    return rows;
  }
}

bool _endsValue(int c, bool inWrap) =>
    c == _comma || c == _nl || c == _cr || c == _rbr || c == _rbrace || c == _semi || (inWrap && c == _rpar);

/// Copies lists and maps, so rows never share a constant or ditto value.
Object? _copy(Object? v) {
  if (v is List) return [for (final e in v) _copy(e)];
  if (v is Map) return <String, Object?>{for (final e in v.entries) e.key as String: _copy(e.value)};
  return v;
}

bool _startsWithHeader(String s) {
  for (final c in s.codeUnits) {
    if (c != _sp && c != _tab && c != _nl && c != _cr) return c == 0x40;
  }
  return false;
}

/// Reads a JDogo document (which includes any JSON text). Empty or whitespace-only text reads as null.
Object? decodeDocument(String text,
    {int maxDepth = defaultMaxDepth,
    int maxCollection = defaultMaxCollection,
    int maxExpansion = defaultMaxExpansion}) {
  if (text.startsWith('\uFEFF')) text = text.substring(1); // a byte-order mark is not part of the document
  final s = text.replaceFirst(RegExp(r'[\r\n]+$'), '');
  if (!s.contains(RegExp(r'[^ \t\r\n]'))) return null; // empty or whitespace-only text reads as null
  final c = _Cursor(s, maxDepth, maxCollection, maxExpansion);
  if (!_startsWithHeader(s)) {
    final v = c.parseValue(false, true);
    if (identical(v, _absent)) c.fail('empty value');
    if (!c.eof) c.fail('unexpected trailing data');
    return v;
  }
  if (s.startsWith(':', 1)) return c.decodeHybrid();
  if (s.startsWith('[]', 1)) return c.decodeMatrix();
  if (s.startsWith('=', 1)) {
    c.p = 2;
    final fields = c.parseSpecs();
    if (c.eof) c.fail("a single-object document ('@=') needs its row"); // '{}' is written inline
    c.expect(_nl);
    final obj = <String, Object?>{};
    c.parseFields(fields, obj, false, false);
    if (!c.eof) c.fail('unexpected trailing data'); // nothing may follow the one row
    return obj;
  }
  if (s.startsWith('{}', 1)) {
    c.p = 3;
    final fields = c.parseSpecs();
    final out = <String, Object?>{};
    while (!c.eof) {
      c.expect(_nl);
      c.checkSize(out.length);
      c.skipWs();
      final key = c.at(_quote) ? c.parseQuoted() : c.parseValueToken(false); // ':' is text, as in Java
      final row = <String, Object?>{};
      c.parseFields(fields, row, true, false);
      out[key] = row;
    }
    return out;
  }
  c.p = 1;
  final fields = c.parseSpecs();
  final rows = <Object?>[];
  while (!c.eof) {
    c.expect(_nl);
    c.checkSize(rows.length);
    final row = <String, Object?>{};
    c.parseFields(fields, row, false, false);
    rows.add(row);
  }
  return rows;
}
