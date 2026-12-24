// The data block of the full-data compute prompt: the data as readable JDogo, with the instruction that
// explains it, the row count and, from 20 rows, numbered rows. The layout and instruction follow Python's
// jdogo/_legible.py (layout_counted, instruction_for) and TypeScript's and Java's JDogoAI.instructionFor.

import 'readable.dart' show encodeReadableText;
import 'value.dart' show normalize;

const _numberRowsFrom = 20;
const _rowNumberNote =
    'Rows are numbered 1., 2., ... to help counting; the numbers are not part of the data, and answers should not quote rows.';
const _concise = "JDogo: '@' header (^P prefix, \$S suffix), rows newline-separated, '~' null.";
const _dict = "JDogo: '@' header (dictionary '@v1;v2' indexed 0,1..), rows newline-separated, '~' null.";
const _constNote = "'col=V' means every row has value V; that column is not repeated in the rows.";

/// The AUTO data block of the query prompt for [data], without the question: instruction, data label and data.
String fullDataBlock(Object? data) {
  final body = encodeReadableText(normalize(data));
  final laid = _layoutCounted(_instructionFor(body), body, '');
  final i = laid.indexOf('\n\nQuestion:');
  return (i < 0 ? laid : laid.substring(0, i)).trim();
}

/// Data rows of a JDogo table payload (lines after the '@' header), or -1 when it is not a row table.
int _tableRows(String data) {
  if (data.length < 2 || !data.startsWith('@') || data.startsWith('@=')) return -1;
  final nl = data.indexOf('\n');
  if (nl < 0) return -1;
  return _countLines(data.substring(nl + 1));
}

int _countLines(String s) => s.split('\n').where((l) => l.isNotEmpty).length;

String _rowsWord(int n) => n == 1 ? ' row' : ' rows';

String _layoutCounted(String instruction, String data, String question) {
  final rows = _tableRows(data);
  var head = instruction.isEmpty ? '' : '$instruction\n\n';
  if (rows < 0) return '${head}Data:\n$data\n\nQuestion: $question';
  if (rows >= _numberRowsFrom) {
    final lines = data.split('\n');
    final b = StringBuffer(lines[0]);
    for (var i = 1; i < lines.length; i++) {
      b.write('\n$i. ${lines[i]}');
    }
    data = b.toString();
    head = instruction.isEmpty ? '$_rowNumberNote\n\n' : '$instruction $_rowNumberNote\n\n';
  }
  return '${head}Data ($rows${_rowsWord(rows)}):\n$data\n\nQuestion: $question';
}

String _countText(int rows) =>
    rows < 2 ? '$rows${_rowsWord(rows)}' : 'all $rows rows (the complete result; nothing was left out)';

String _instructionFor(String payload) {
  if (!payload.startsWith('@')) return _concise;
  if (payload.startsWith('@:')) {
    final nl0 = payload.indexOf('\n');
    final cols = nl0 < 0 ? payload.substring(2) : payload.substring(2, nl0);
    final rows = '\n'.allMatches(payload).length;
    final lead = cols.isEmpty
        ? 'Each row lists'
        : 'Each row starts with ${cols.replaceAll(',', ', ')} (comma-separated), then lists';
    return "Data has ${_countText(rows)}, one per line after the '@:' header line. $lead"
        ' only the other fields it has, as name=value separated by spaces; a field not listed is missing from that row.'
        "${payload.contains('=~') || payload.contains(',~') ? " '~' is null." : ''}";
  }
  final nl = payload.indexOf('\n');
  var header = nl < 0 ? payload.substring(1) : payload.substring(1, nl);
  final body = nl < 0 ? '' : payload.substring(nl + 1);
  if (header.contains(';')) return _dict;
  if (header.contains('+')) return _concise;
  final keyed = header.startsWith('{}');
  if (keyed) header = header.substring(2);
  final specs = _parseHeader(header);
  if (specs == null) return _concise;
  final nulls = body.startsWith('~,') ||
      body.contains(',~,') ||
      body.contains(',~\n') ||
      body.contains('\n~,') ||
      body.endsWith(',~');
  final lines = body.split('\n');
  final rows = lines.where((l) => l.isNotEmpty).length;
  final empty = lines.any((l) => l.startsWith(',') || l.endsWith(',') || l.contains(',,'));
  final cells = <String>[];
  final notes = <String>[];
  final nested = _describe(specs, cells, notes, '', '');
  final out = StringBuffer();
  if (nested) {
    out.write("Data is a table of ${_countText(rows)}, one per line after the '@' header line. Each row's cells, "
        "in order: ${keyed ? 'key, ' : ''}${cells.join(', ')}.");
  } else {
    out.write("Data is a CSV table of ${_countText(rows)}: the first line (after '@') names the columns, then one "
        'row per line.');
    if (keyed) out.write(" '@{}': each row starts with its key name.");
  }
  for (final n in notes) {
    out.write(' $n');
  }
  if (nulls) out.write(" '~' is null.");
  if (empty) out.write(' An empty cell means the row does not have that field.');
  return out.toString();
}

class _Spec {
  String raw = '', name = '';
  String? prefix, suffix;
  bool constant = false, wrapped = false;
  int kind = 0; // 0 plain, 1 object, 2 list
  List<_Spec> sub = const [];
}

// Names a row's cells in order (flattened objects by their path) and notes each list, wrapped object,
// constant and affix column, a list or wrapped object before the lists inside it.
bool _describe(List<_Spec> specs, List<String> cells, List<String> notes, String rel, String abs) {
  var nested = false;
  for (final s in specs) {
    if (s.constant) {
      if (!notes.contains(_constNote)) notes.add(_constNote);
      continue;
    }
    if (s.kind == 1 && !s.wrapped) {
      nested = true;
      _describe(s.sub, cells, notes, '$rel${s.name}.', '$abs${s.name}.');
      continue;
    }
    final path = '$abs${s.name}';
    final name = '$rel${s.name}';
    cells.add(name.contains(',') ? '"$name"' : name);
    if (s.kind == 1 || s.kind == 2) {
      nested = true;
      final sub = <String>[];
      final inner = <String>[];
      _describe(s.sub, sub, inner, '', '$path.');
      if (s.kind == 1) {
        notes.add('$path is written as (${sub.join(',')}), left empty when missing.');
      } else {
        final entry = s.wrapped ? '(${sub.join(',')}) or ~' : sub.join(',');
        notes.add("$path is a list in [ ] with one entry per ';'; each entry is $entry.");
      }
      for (final n in inner) {
        if (n != _constNote || !notes.contains(n)) notes.add(n);
      }
    } else if (s.prefix != null || s.suffix != null) {
      final String what;
      if (s.prefix != null && s.suffix != null) {
        what = "starts with '${s.prefix}' and ends with '${s.suffix}'";
      } else if (s.prefix != null) {
        what = "starts with '${s.prefix}'";
      } else {
        what = "ends with '${s.suffix}'";
      }
      notes.add("In column $path (header '${s.raw}'), every value $what; the rows leave that part out.");
    }
  }
  return nested;
}

int _scanHeaderValue(String h, int p, String stops) {
  var depth = 0;
  while (p < h.length) {
    final c = h[p];
    if (c == '"') {
      p++;
      while (p < h.length && h[p] != '"') {
        if (h[p] == r'\') p++;
        p++;
      }
      p++;
      continue;
    }
    if (c == '[' || c == '{' || c == '(') {
      if (depth == 0 && stops.contains(c)) return p;
      depth++;
    } else if (c == ']' || c == '}' || c == ')') {
      if (depth == 0) return p;
      depth--;
    } else if (depth == 0 && stops.contains(c)) {
      return p;
    }
    p++;
  }
  return p;
}

// h.substring(a, b) with Python's clamping, for a scan that ends past the text (an unclosed quote).
String _clamp(String h, int a, int b) {
  if (b > h.length) b = h.length;
  return a >= b ? '' : h.substring(a, b);
}

String _unquoteHeader(String s) => s.length >= 2 && s.startsWith('"') && s.endsWith('"')
    ? s.substring(1, s.length - 1).replaceAll(r'\"', '"').replaceAll(r'\\', r'\')
    : s;

List<_Spec>? _parseHeader(String h) {
  final p = [0];
  final out = _parseSpecs(h, p, false);
  return out != null && p[0] == h.length ? out : null;
}

List<_Spec>? _parseSpecs(String h, List<int> p, bool inner) {
  final out = <_Spec>[];
  while (p[0] < h.length) {
    final s = _Spec();
    final start = p[0];
    final e = _scanHeaderValue(h, p[0], '{[?^\$=,');
    s.name = _unquoteHeader(_clamp(h, p[0], e));
    p[0] = e;
    if (p[0] < h.length && (h[p[0]] == '{' || h.startsWith('?{', p[0]))) {
      s.kind = 1;
      s.wrapped = h[p[0]] == '?';
      p[0] += s.wrapped ? 2 : 1;
      final sub = _parseSpecs(h, p, true);
      if (sub == null) return null;
      s.sub = sub;
    } else if (p[0] < h.length && h.startsWith('[]', p[0])) {
      s.kind = 2;
      p[0] += 2;
      if (p[0] < h.length && h[p[0]] == '?') {
        s.wrapped = true;
        p[0]++;
      }
      if (p[0] >= h.length || h[p[0]] != '{') return null;
      p[0]++;
      final sub = _parseSpecs(h, p, true);
      if (sub == null) return null;
      s.sub = sub;
    } else {
      if (p[0] < h.length && h[p[0]] == '=') {
        p[0] = _scanHeaderValue(h, p[0] + 1, ',');
        s.constant = true;
      }
      if (p[0] < h.length && h[p[0]] == '^') {
        final e = _scanHeaderValue(h, p[0] + 1, '\$,');
        s.prefix = _unquoteHeader(_clamp(h, p[0] + 1, e));
        p[0] = e;
      }
      if (p[0] < h.length && h[p[0]] == '\$') {
        final e = _scanHeaderValue(h, p[0] + 1, ',');
        s.suffix = _unquoteHeader(_clamp(h, p[0] + 1, e));
        p[0] = e;
      }
    }
    s.raw = _clamp(h, start, p[0]);
    out.add(s);
    if (p[0] >= h.length) break;
    final c = h[p[0]];
    if (c == ',') {
      p[0]++;
      continue;
    }
    if (c == '}' && inner) {
      p[0]++;
      return out;
    }
    return null;
  }
  return inner ? null : out;
}
