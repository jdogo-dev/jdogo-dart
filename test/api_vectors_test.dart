// The shared 3.0 API vectors (spec fixtures/api_vectors.json): the same encode and decode results in every
// JDogo SDK. The fixture comes from the 'spec' git submodule, or from the directory JDOGO_SPEC_DIR names.
import 'dart:io';

import 'package:jdogo/jdogo.dart' as jdogo;
import 'package:test/test.dart';

typedef Json = Map<String, Object?>;

void main() {
  final dir = Platform.environment['JDOGO_SPEC_DIR'] ?? 'spec';
  final v = jdogo.parseJson(File('$dir/fixtures/api_vectors.json').readAsStringSync()) as Json;
  List<Json> section(String name) => (v[name] as List).cast<Json>();
  const modes = {'compact': jdogo.Mode.compact, 'readable': jdogo.Mode.readable, 'typed': jdogo.Mode.typed};

  Matcher throwsKind(String kind) => throwsA(switch (kind) {
        'decode' => isA<jdogo.JDogoFormatException>(),
        'limit' => isA<jdogo.JDogoLimitException>(),
        _ => isA<ArgumentError>(),
      });

  test('every section has cases', () {
    for (final name in ['encode', 'encodeErrors', 'decode', 'decodeErrors']) {
      expect(section(name), isNotEmpty, reason: name);
    }
  });

  test('encode', () {
    for (final c in section('encode')) {
      final text = jdogo.encode(c['value'], mode: modes[c['mode']]!, timeDeltas: c['timeDeltas'] == true);
      expect(text, c['expected'], reason: c['name'] as String);
      expect(jdogo.jdogoEquals(jdogo.decode(text), c['value']), isTrue, reason: '${c['name']}: decode');
    }
  });

  test('encode errors', () {
    for (final c in section('encodeErrors')) {
      final mode = modes[c['mode']];
      if (mode == null) {
        // Mode is an enum: an unknown mode such as 'v1' cannot be written, so the compiler refuses it.
        expect(c['error'], 'argument', reason: c['name'] as String);
        continue;
      }
      Object? value = c['value'];
      if (c.containsKey('nest')) {
        value = 1;
        for (var i = 0; i < (c['nest'] as int); i++) {
          value = [value];
        }
      }
      expect(
          () => jdogo.encode(value, mode: mode, timeDeltas: c['timeDeltas'] == true), throwsKind(c['error'] as String),
          reason: c['name'] as String);
    }
  });

  test('decode', () {
    for (final c in section('decode')) {
      expect(jdogo.jdogoEquals(jdogo.decode(c['text'] as String), c['expected']), isTrue, reason: c['name'] as String);
    }
  });

  test('decode errors', () {
    for (final c in section('decodeErrors')) {
      expect(() => jdogo.decode(c['text'] as String), throwsKind(c['error'] as String), reason: c['name'] as String);
    }
  });

  test('the 2.x names still work until 3.1', () {
    // ignore: deprecated_member_use_from_same_package
    expect(jdogo.encodeTyped({'a': 1}), jdogo.encode({'a': 1}, mode: jdogo.Mode.typed));
    // ignore: deprecated_member_use_from_same_package
    expect(jdogo.read('@id\n1\n2'), jdogo.decode('@id\n1\n2'));
  });

  test('documentOnly keeps the 2.x decode', () {
    for (final text in [
      jdogo.encode({'a': 1}, mode: jdogo.Mode.typed),
      '@id,name\n1|Ana',
      '@'
    ]) {
      expect(() => jdogo.decode(text), returnsNormally, reason: text);
      expect(() => jdogo.decode(text, documentOnly: true), throwsA(isA<jdogo.JDogoFormatException>()), reason: text);
    }
    expect(jdogo.decode('@id\n1', documentOnly: true), [
      {'id': 1}
    ]);
  });
}
