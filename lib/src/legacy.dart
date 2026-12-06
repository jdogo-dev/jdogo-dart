/// Readers for older layouts. JDogo 1.x text ('|'-separated rows) and the old typed layout
/// ('!JDOGO/2 @mode TYPED') must still load (spec 2.1 rule 10.3). This package reads them and never
/// writes them.
library;

import 'decoder.dart';
import 'value.dart';

const typedDocMarker = '!JDOGO/2 @doc';
const typedV1Header = '!JDOGO/2 @mode TYPED';

final _v1Object = RegExp(r'\{[^{}:"]*='); // 1.x object literal: {key=value}
final _v1Number = RegExp(r'^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$');
final _lineEnd = RegExp(r'\r?\n');

/// Whether [text] carries a marker only the 1.x format writes: a '@' header with '|'-separated rows, a
/// {key=value} object, or the headers '@', '@empty[]' and '@nulls[n]'.
bool looksV1(String text) {
  final s = text.replaceFirst(RegExp('^[\uFEFF \t\r\n]+'), '');
  if (!s.startsWith('@')) return false;
  final nl = s.indexOf('\n');
  final first = (nl < 0 ? s : s.substring(0, nl)).replaceFirst(RegExp(r'\r$'), '');
  final rest = nl < 0 ? '' : s.substring(nl + 1);
  if (first == '@' || first.startsWith('@empty[]') || first.startsWith('@nulls[')) return true;
  return rest.contains('|') || _v1Object.hasMatch(rest);
}

class LegacyReader {
  LegacyReader(this.maxDepth, this.maxCollection, [this.maxExpansion = defaultMaxExpansion]);

  final int maxDepth;
  final int maxCollection;
  final int maxExpansion;

  void _checkSize(int n) {
    if (n > maxCollection) throw JDogoLimitException('Collection size $n exceeds the maximum of $maxCollection');
  }

  List<String> _lines(String s) => s.split(_lineEnd).where((l) => l.isNotEmpty).toList();

  /// Reads JDogo 1.x compact text.
  Object? decodeV1(String text) {
    final s = text.trim();
    if (s.isEmpty || s == 'null' || s == '~') return null;
    if (s == '@empty[]') return <Object?>[];
    if (s.startsWith('@nulls[') && s.endsWith(']')) return _nulls(s.substring(7, s.length - 1));
    if (!s.startsWith('@')) return _scalarOrList(s);
    final lines = _lines(s);
    if (!lines.skip(1).any((l) => l.contains('|'))) {
      try {
        return decodeDocument(s, maxDepth: maxDepth, maxCollection: maxCollection, maxExpansion: maxExpansion);
      } on FormatException {
        // not a document: read it as 1.x rows below
      }
    }
    final names = [for (final n in _split(lines[0].substring(1), ',')) n.trim()];
    return _rows(names, lines.skip(1).toList());
  }

  List<Object?> _nulls(String count) {
    final n = int.tryParse(count.trim());
    if (n == null || n < 0) return [];
    _checkSize(n);
    return List<Object?>.filled(n, null);
  }

  Object? _scalarOrList(String s) {
    if (!s.startsWith('[') || !s.endsWith(']')) return _unescape(s, 1);
    final inner = s.substring(1, s.length - 1).trim();
    if (inner.isEmpty) return <Object?>[];
    final parts = _split(inner, ',');
    _checkSize(parts.length);
    return [for (final p in parts) _unescape(p.trim(), 1)];
  }

  /// '|'-separated rows under the given field names: one row is a map, several a list.
  Object? _rows(List<String> names, List<String> lines) {
    _checkSize(lines.length);
    final out = <Object?>[
      for (final line in lines)
        if (line == 'null')
          null
        else
          () {
            final cells = _split(line, '|');
            return <String, Object?>{
              for (var i = 0; i < names.length; i++) names[i]: _unescape(i < cells.length ? cells[i] : '~', 1),
            };
          }(),
    ];
    return switch (out.length) { 0 => <Object?>[], 1 => out[0], _ => out };
  }

  /// One 1.x cell.
  Object? _unescape(String tok, int depth) {
    if (depth > maxDepth) throw JDogoLimitException('Maximum recursion depth exceeded: $depth > $maxDepth');
    switch (tok) {
      case '' || '~' || 'null':
        return null;
      case '""':
        return '';
      case 'true':
        return true;
      case 'false':
        return false;
    }
    if (_v1Number.hasMatch(tok)) {
      final v = numberValue(tok); // throws for a number too large for a double
      return v;
    }
    if (tok.startsWith('[') && tok.endsWith(']')) {
      final inner = tok.substring(1, tok.length - 1).trim();
      if (inner.isEmpty) return <Object?>[];
      return [for (final p in _split(inner, ',')) _unescape(p.trim(), depth + 1)];
    }
    if (tok.startsWith('{') && tok.endsWith('}')) {
      final inner = tok.substring(1, tok.length - 1).trim();
      final out = <String, Object?>{};
      if (inner.isEmpty) return out;
      for (final p in _split(inner, ',')) {
        final eq = p.indexOf('=');
        if (eq < 0) {
          out[p.trim()] = null;
        } else {
          out[p.substring(0, eq).trim()] = _unescape(p.substring(eq + 1).trim(), depth + 1);
        }
      }
      return out;
    }
    final b = StringBuffer();
    for (var i = 0; i < tok.length; i++) {
      if (tok[i] == r'\' && i + 1 < tok.length) {
        final c = tok[++i];
        // '\|', '\\', '\,' and any other escaped character stand for themselves.
        b.write(c == 'n' ? '\n' : (c == 'r' ? '\r' : c));
      } else {
        b.write(tok[i]);
      }
    }
    return b.toString();
  }

  /// Splits on [delim] outside brackets and braces, keeping backslash escapes in the parts.
  List<String> _split(String s, String delim) {
    final parts = <String>[];
    var start = 0, bracket = 0, brace = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == r'\') {
        i++;
      } else if (c == '[') {
        bracket++;
      } else if (c == ']') {
        bracket = bracket > 0 ? bracket - 1 : 0;
      } else if (c == '{') {
        brace++;
      } else if (c == '}') {
        brace = brace > 0 ? brace - 1 : 0;
      } else if (c == delim && bracket == 0 && brace == 0) {
        parts.add(s.substring(start, i));
        start = i + 1;
      }
    }
    return parts..add(s.substring(start));
  }

  // ---------------------------------------------------------------- typed

  /// Typed JDogo: '!JDOGO/2 @doc' and a document, as every SDK writes it, or the older
  /// '!JDOGO/2 @mode TYPED' layout.
  Object? decodeTyped(String text) {
    for (final marker in ['$typedDocMarker\n', '$typedDocMarker\r\n']) {
      if (text.startsWith(marker)) {
        return decodeDocument(text.substring(marker.length),
            maxDepth: maxDepth, maxCollection: maxCollection, maxExpansion: maxExpansion);
      }
    }
    var s = text.trim();
    if (s.startsWith(typedV1Header)) s = s.substring(typedV1Header.length).trim();
    if (s.isEmpty || s == 'null' || s == '~') return null;
    if (s.startsWith('@list empty')) return <Object?>[];
    if (s.startsWith('@list nulls')) {
      final i = s.indexOf('count=');
      final words = i < 0 ? const <String>[] : s.substring(i + 6).trim().split(RegExp(r'\s+'));
      return words.isEmpty || words[0].isEmpty ? <Object?>[] : _nulls(words[0]);
    }
    final lines = _lines(s);
    if (lines[0].startsWith('@type ')) return _scalarOrList(lines.skip(1).join('\n').trim());
    if (!lines[0].startsWith('@fields ')) return _unescape(s, 1);
    final names = [
      for (final spec in _split(lines[0].substring(8).trim(), ',')) spec.trim().split(':').first.trim(),
    ];
    return _rows(names, lines.skip(1).toList());
  }
}
