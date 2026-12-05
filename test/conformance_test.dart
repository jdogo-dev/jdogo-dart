// Every shared vector in jdogo-spec/fixtures that applies to the codec. A case one SDK fails is a bug in
// that SDK or in the spec, never something to skip. The fixtures come from the 'spec' git submodule, or
// from the directory JDOGO_SPEC_DIR names.
import 'dart:io';

import 'package:jdogo/jdogo.dart' as jdogo;
import 'package:test/test.dart';

typedef Json = Map<String, Object?>;

Object? fixture(String name) {
  final dir = Platform.environment['JDOGO_SPEC_DIR'] ?? 'spec';
  final file = File('$dir/fixtures/$name');
  if (!file.existsSync()) {
    fail("missing ${file.path}: run 'git submodule update --init' or set JDOGO_SPEC_DIR");
  }
  return jdogo.parseJson(file.readAsStringSync());
}

List<Json> cases(Object? v, [String? key]) => ((key == null ? v : (v as Json)[key]) as List).cast<Json>();

Matcher sameValue(Object? expected) => predicate(
      (Object? actual) => jdogo.jdogoEquals(expected, actual),
      'the same JSON value as ${_clip(jdogo.toJson(expected))}',
    );

String _clip(String s) => s.length > 300 ? '${s.substring(0, 300)}...' : s;

/// {"$num": "NaN"} and the like stand for the doubles JSON cannot hold.
Object? special(Object? v) {
  if (v is List) return [for (final e in v) special(e)];
  if (v is Map) {
    if (v.length == 1 && v.containsKey(r'$num')) {
      return switch (v[r'$num']) {
        'NaN' => double.nan,
        'Infinity' => double.infinity,
        _ => double.negativeInfinity,
      };
    }
    return {for (final e in v.entries) e.key: special(e.value)};
  }
  return v;
}

Matcher throwsWith(String? message) => throwsA(
      message == null || message.isEmpty
          ? isA<FormatException>()
          : isA<FormatException>().having((e) => e.toString(), 'message', contains(message)),
    );

void main() {
  test('conformance_encode_vectors: compact and readable bytes, and decoding back', () {
    final vectors = cases(fixture('conformance_encode_vectors.json'));
    expect(vectors.length, greaterThanOrEqualTo(200));
    for (final vec in vectors) {
      final id = vec['id'], data = vec['data'];
      expect(jdogo.encode(data), vec['compact'], reason: '$id: compact bytes');
      expect(jdogo.decode(vec['compact'] as String), sameValue(data), reason: '$id: decode compact');
      for (final variant in cases(vec, 'variants')) {
        final q = variant['question'] as String?;
        expect(jdogo.encodeReadable(data, question: q), variant['legible_keys'], reason: '$id: readable ($q)');
        expect(jdogo.encodeReadable(data, question: q, denseRows: true), variant['dense'], reason: '$id: dense');
        expect(jdogo.decode(variant['legible_keys'] as String), sameValue(data), reason: '$id: decode readable');
      }
    }
  });

  test('conformance_tests: round trips, compact and typed', () {
    for (final vec in cases(fixture('conformance_tests.json'))) {
      final data = vec['data'];
      expect(jdogo.decode(jdogo.encode(data)), sameValue(data), reason: '${vec['id']}');
      expect(jdogo.decode(jdogo.encode(data, mode: jdogo.Mode.typed)), sameValue(data), reason: '${vec['id']} typed');
    }
  });

  test('conformance_wire_vectors: documents other SDKs wrote', () {
    for (final vec in cases(fixture('conformance_wire_vectors.json'))) {
      expect(jdogo.decode(vec['wire'] as String), sameValue(vec['data']), reason: '${vec['id']}');
    }
  });

  test('value_vectors: standalone values and whitespace', () {
    final f = fixture('value_vectors.json');
    for (final c in cases(f, 'standalone')) {
      final text = jdogo.encodeValue(c['value']);
      expect(text, c['standalone'], reason: '${c['name']}');
      expect(jdogo.decode(text), sameValue(c['value']), reason: '${c['name']} read back');
    }
    for (final c in cases(f, 'decode')) {
      expect(jdogo.decode(c['text'] as String), sameValue(c['expected']), reason: '${c['name']}');
    }
  });

  test('number_vectors', () {
    final f = fixture('number_vectors.json');
    for (final c in cases(f, 'encode')) {
      expect(jdogo.encode(special(c['value'])), c['expected'], reason: '${c['name']}');
    }
    for (final c in cases(f, 'decode')) {
      final text = c['text'] as String;
      if (c['error'] != null) {
        expect(() => jdogo.decode(text), throwsWith(c['error'] as String), reason: '${c['name']}');
      } else if (c['exact'] != null) {
        final v = jdogo.decode(text);
        expect(v, isA<BigInt>(), reason: '${c['name']}');
        expect('$v', c['exact'], reason: '${c['name']}');
      } else {
        expect(jdogo.decode(text), sameValue(c['equals']), reason: '${c['name']}');
      }
    }
  });

  test('read_vectors: the default reader', () {
    for (final c in cases(fixture('read_vectors.json'), 'cases')) {
      final text = c['text'] as String;
      if (c['expected'] == 'error') {
        expect(() => jdogo.decode(text), throwsWith(null), reason: '${c['name']}');
      } else {
        expect(jdogo.decode(text), sameValue(c['expected']), reason: '${c['name']}');
      }
    }
  });

  test('time_vectors: spec 2.2 time columns', () {
    final f = fixture('time_vectors.json');
    for (final c in cases(f, 'encode')) {
      final text = jdogo.encode(c['value'], timeDeltas: true);
      expect(text, c['expected'], reason: '${c['name']}');
      expect(jdogo.decode(text), sameValue(c['value']), reason: '${c['name']} decode');
      expect(jdogo.encode(c['value']), isNot(contains('+t')), reason: '${c['name']}: only with the option');
    }
    for (final c in cases(f, 'decode')) {
      expect(jdogo.decode(c['text'] as String), sameValue(c['expected']), reason: '${c['name']}');
    }
    for (final c in cases(f, 'invalid')) {
      expect(() => jdogo.decode(c['text'] as String), throwsWith(c['error'] as String?), reason: '${c['name']}');
    }
  });

  // The shared reader edge cases (spec fixtures/read_edge_cases.json: 1.x text, escapes, every document kind, CRLF,
  // malformed input), then test/read_edge_cases_extra.json: cases where the spec leaves the result open and this
  // SDK reads as Python and TypeScript do (typed text, 1.x details, 1e-400).
  test('read_edge_cases: shared cases, then the Python and TypeScript extras', () {
    final local = jdogo.parseJson(File('test/read_edge_cases_extra.json').readAsStringSync());
    final all = [...cases(fixture('read_edge_cases.json'), 'cases'), ...cases(local, 'cases')];
    expect(all.length, greaterThanOrEqualTo(80));
    for (final c in all) {
      final text = c['text'] as String;
      if (c['error'] == true) {
        expect(() => jdogo.decode(text), throwsWith(null), reason: '${c['name']}');
      } else {
        expect(jdogo.decode(text), sameValue(c['expected']), reason: '${c['name']}');
      }
    }
  });

  test('round_trip_vectors: spec 2.3 section 7, written byte for byte and read back', () {
    final f = fixture('round_trip_vectors.json');
    for (final c in cases(f, 'encode')) {
      final value = c['value'];
      final text = switch (c['mode']) {
        'compact' => jdogo.encode(value),
        'readable' => jdogo.encodeReadable(value),
        _ => jdogo.encodeValue(value),
      };
      expect(text, c['expected'], reason: '${c['name']}');
      expect(jdogo.decode(text), sameValue(value), reason: '${c['name']} (read back)');
    }
    for (final c in cases(f, 'decode')) {
      expect(jdogo.decode(c['text'] as String), sameValue(c['expected']), reason: '${c['name']}');
    }
  });
}
