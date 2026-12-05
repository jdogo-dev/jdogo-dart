/// Text rules shared by the encoders. Dart strings are UTF-16, as Java and TypeScript strings are, so
/// lengths and the token estimate count code units (spec 2.3 rule 2.5) and character classes look at
/// one unit at a time: a surrogate is never a letter, digit or space.
library;

final _letter = RegExp(r'^\p{L}$', unicode: true);
final _digit = RegExp(r'^\p{Nd}$', unicode: true);
final _space = RegExp(r'^[\p{Zs}\p{Zl}\p{Zp}]$', unicode: true);
final _letterCache = <int, bool>{};

bool isSurrogate(int u) => u >= 0xD800 && u <= 0xDFFF;

/// Java's Character.isLetter for one UTF-16 unit.
bool isLetter16(int u) {
  if (u < 0x80) return (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A);
  if (isSurrogate(u)) return false;
  return _letterCache.putIfAbsent(u, () => _letter.hasMatch(String.fromCharCode(u)));
}

/// Java's Character.isDigit for one UTF-16 unit (Unicode Nd).
bool isDigit16(int u) {
  if (u < 0x80) return isAsciiDigit(u);
  return !isSurrogate(u) && _digit.hasMatch(String.fromCharCode(u));
}

/// Java's Character.isWhitespace for one UTF-16 unit.
bool isWhitespace16(int u) {
  if (u == 0x09 || u == 0x0A || u == 0x0B || u == 0x0C || u == 0x0D) return true;
  if (u >= 0x1C && u <= 0x1F) return true;
  if (u == 0x00A0 || u == 0x2007 || u == 0x202F || isSurrogate(u)) return false;
  return u == 0x20 || (u > 0x7F && _space.hasMatch(String.fromCharCode(u)));
}

bool isAsciiDigit(int c) => c >= 0x30 && c <= 0x39;

// ------------------------------------------------------------------ quoting

const _unsafe = ',[]{}"\\;';
const _unsafeKey = ',[]{}()"\\;=:@?+^\$';

/// Characters that end a bare value (and '(' ')' inside a wrapped object).
bool unsafeChar(int c, bool inWrap) =>
    c < 0x20 || _unsafe.contains(String.fromCharCode(c)) || (inWrap && (c == 0x28 || c == 0x29));

/// A leading or trailing space or tab, which readers would drop around bare text.
bool edgeSpace(String s) {
  bool sp(int c) => c == 0x20 || c == 0x09;
  return sp(s.codeUnitAt(0)) || sp(s.codeUnitAt(s.length - 1));
}

/// Whether a dictionary entry, affix or row key must be quoted. An affix ([prefix] true) with '+', '$'
/// or '^' is quoted too, since the header reads a prefix up to '$' and a suffix up to '^'.
bool needsQuoteRaw(String s, bool inWrap, bool prefix) {
  if (s.isEmpty || edgeSpace(s)) return true;
  for (final c in s.codeUnits) {
    if (unsafeChar(c, inWrap) || (prefix && (c == 0x2B || c == 0x24 || c == 0x5E))) return true;
  }
  return false;
}

/// Whether a string value must be quoted so it reads back as the same string.
bool needsQuoteValue(String s, bool inWrap, bool top) {
  if (s.isEmpty || edgeSpace(s)) return true;
  // At the top level, text a reader would take for something else (spec 2.3 rule 7.3): a document header, a
  // byte-order mark (every reader drops it) or the typed marker.
  if (top && (s.startsWith('@') || s.startsWith('\uFEFF') || s.startsWith('!JDOGO/'))) return true;
  for (final c in s.codeUnits) {
    if (unsafeChar(c, inWrap)) return true;
  }
  if (const {'~', '^', 'true', 'false', 'null'}.contains(s)) return true;
  return looksNumeric(s);
}

/// '-'?, ASCII digits, optional '.digits', at least one digit, optional exponent (Java
/// DocEscaper.looksNumeric). '.5' and '007' are numbers.
bool looksNumeric(String s) {
  final n = s.length;
  var i = 0;
  if (i < n && s.codeUnitAt(i) == 0x2D) i++;
  final ds = i;
  while (i < n && isAsciiDigit(s.codeUnitAt(i))) {
    i++;
  }
  final intDigits = i - ds;
  var frac = 0;
  if (i < n && s.codeUnitAt(i) == 0x2E) {
    final fs = ++i;
    while (i < n && isAsciiDigit(s.codeUnitAt(i))) {
      i++;
    }
    frac = i - fs;
    if (frac == 0) return false;
  }
  if (intDigits == 0 && frac == 0) return false;
  if (i < n && (s[i] == 'e' || s[i] == 'E')) {
    i++;
    if (i < n && (s[i] == '+' || s[i] == '-')) i++;
    final es = i;
    while (i < n && isAsciiDigit(s.codeUnitAt(i))) {
      i++;
    }
    if (i == es) return false;
  }
  return i == n;
}

/// [s] as a JSON string literal: '\b' and '\f' by name, other control characters as lowercase
/// '\u00xx', everything else as it is (spec 2.3 rule 1.4).
String quote(String s) {
  final b = StringBuffer('"');
  for (final c in s.codeUnits) {
    switch (c) {
      case 0x22:
        b.write(r'\"');
      case 0x5C:
        b.write(r'\\');
      case 0x0A:
        b.write(r'\n');
      case 0x0D:
        b.write(r'\r');
      case 0x09:
        b.write(r'\t');
      case 0x08:
        b.write(r'\b');
      case 0x0C:
        b.write(r'\f');
      default:
        if (c < 0x20) {
          b.write('\\u00${c.toRadixString(16).padLeft(2, '0')}');
        } else {
          b.writeCharCode(c);
        }
    }
  }
  b.write('"');
  return b.toString();
}

String writeRawString(String s, bool inWrap) => needsQuoteRaw(s, inWrap, false) ? quote(s) : s;

String writeString(String s, bool inWrap, bool top) => needsQuoteValue(s, inWrap, top) ? quote(s) : s;

String writeAffix(String s) => needsQuoteRaw(s, false, true) ? quote(s) : s;

String writeKey(String k) {
  if (k.isEmpty || edgeSpace(k)) return quote(k);
  for (final c in k.codeUnits) {
    if (c < 0x20 || _unsafeKey.contains(String.fromCharCode(c))) return quote(k);
  }
  return k;
}

// ------------------------------------------------------------------ token estimate

/// The Java codec's calibrated token estimate over UTF-16 units: a run of ASCII digits costs 1 per 3,
/// a run of letters 1 per 4 (at least 1), whitespace nothing, any other unit 1; a non-empty value costs at
/// least 1 in all.
int tokenEstimate(String s) {
  var tokens = 0, i = 0;
  final n = s.length;
  while (i < n) {
    final c = s.codeUnitAt(i);
    var j = i;
    if (isAsciiDigit(c)) {
      while (j < n && isAsciiDigit(s.codeUnitAt(j))) {
        j++;
      }
      tokens += (j - i + 2) ~/ 3;
    } else if (isLetter16(c)) {
      while (j < n && isLetter16(s.codeUnitAt(j))) {
        j++;
      }
      final run = (j - i + 2) ~/ 4;
      tokens += run < 1 ? 1 : run;
    } else {
      j++;
      if (!isWhitespace16(c)) tokens++;
    }
    i = j;
  }
  // As Java: a non-empty value costs at least one token (a lone space too).
  return n == 0 ? 0 : (tokens < 1 ? 1 : tokens);
}

// ------------------------------------------------------------------ affixes

const _boundary = '_-:/.@#';

bool _isBoundary(int u) => u < 0x80 && _boundary.contains(String.fromCharCode(u));

/// The Java codec's snapPrefix: the common prefix of every value, cut after its last separator, or
/// after a letter that every value follows with a digit ('ORD-' in 'ORD-1', 'v' in 'v12').
String snapPrefix(List<String> strs) {
  if (strs.isEmpty) return '';
  var lcp = strs[0];
  for (final s in strs.skip(1)) {
    var k = 0;
    final m = lcp.length < s.length ? lcp.length : s.length;
    while (k < m && lcp.codeUnitAt(k) == s.codeUnitAt(k)) {
      k++;
    }
    if (k == 0) return '';
    lcp = lcp.substring(0, k);
  }
  var best = 0;
  for (var i = 0; i < lcp.length; i++) {
    final c = lcp.codeUnitAt(i);
    if (_isBoundary(c)) {
      best = i + 1;
    } else if (isLetter16(c) && strs.every((s) => s.length > i + 1 && isDigit16(s.codeUnitAt(i + 1)))) {
      best = i + 1;
    }
  }
  if (best > 0) {
    final u = lcp.codeUnitAt(best - 1);
    if (u >= 0xD800 && u <= 0xDBFF) best--; // never split a surrogate pair
  }
  return lcp.substring(0, best);
}

/// The Java codec's snapSuffix: the longest common suffix after the prefix, cut so that it starts at a
/// separator ('@company.internal', '/END'), never inside a word or number.
String snapSuffix(List<String> strs, int pfxLen) {
  if (strs.isEmpty || strs[0].length <= pfxLen) return '';
  final s0 = strs[0].substring(pfxLen);
  var common = s0.length;
  for (final v in strs.skip(1)) {
    if (v.length <= pfxLen) return '';
    final cur = v.substring(pfxLen);
    var k = 0;
    final m = common < cur.length ? common : cur.length;
    while (k < m && s0.codeUnitAt(s0.length - 1 - k) == cur.codeUnitAt(cur.length - 1 - k)) {
      k++;
    }
    common = k;
    if (common == 0) return '';
  }
  final tail = s0.substring(s0.length - common);
  for (var i = 0; i < tail.length; i++) {
    if (_isBoundary(tail.codeUnitAt(i))) return tail.substring(i);
  }
  return '';
}

/// [s] without [pfx] and [sfx]; null when they overlap.
String? stripAffix(String s, String pfx, String sfx) {
  final start = pfx.length, end = s.length - sfx.length;
  return start > end ? null : s.substring(start, end);
}
