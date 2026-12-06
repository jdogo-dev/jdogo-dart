// Spec 2.3.2 section 8: the expansion limit (expansion_vectors.json), the public limits, the common
// exception type and DateTime values.
import 'dart:io';

import 'package:jdogo/jdogo.dart' as jdogo;
import 'package:test/test.dart';

String _specDir() => Platform.environment['JDOGO_SPEC_DIR'] ?? 'spec';

String _textOf(Map<String, Object?> c) {
  final rep = c['repeat'] as Map<String, Object?>?;
  return rep == null ? c['text'] as String : (c['text'] as String) + ('\n${rep['line']}' * (rep['count'] as int));
}

void main() {
  final cases = ((jdogo.parseJson(File('${_specDir()}/fixtures/expansion_vectors.json').readAsStringSync())
          as Map<String, Object?>)['cases'] as List)
      .cast<Map<String, Object?>>();

  test('every expansion vector', () {
    expect(cases.length, greaterThanOrEqualTo(30));
    for (final c in cases) {
      final limit = (c['options'] as Map<String, Object?>?)?['maxExpansion'] as int? ?? jdogo.defaultMaxExpansion;
      if (c.containsKey('expected')) {
        expect(
          jdogo.jdogoEquals(c['expected'], jdogo.decode(_textOf(c), maxExpansion: limit)),
          isTrue,
          reason: c['name'] as String,
        );
      } else {
        expect(
          () => jdogo.decode(_textOf(c), maxExpansion: limit),
          throwsA(isA<jdogo.JDogoLimitException>().having((e) => e.message, 'message', contains('expansion'))),
          reason: c['name'] as String,
        );
      }
    }
  });

  test('the collection limit can be raised', () {
    final big = '@a${'\n1' * 150000}';
    expect(() => jdogo.decode(big), throwsA(isA<jdogo.JDogoLimitException>()));
    expect((jdogo.decode(big, maxCollection: 200000) as List).length, 150000);
  });

  test('one exception type catches every reader error', () {
    expect(() => jdogo.decode('{a:'), throwsA(isA<jdogo.JDogoException>()));
    expect(() => jdogo.decode('[[[1]]]', maxDepth: 2), throwsA(isA<jdogo.JDogoException>()));
  });

  test('DateTime encodes as ISO 8601', () {
    expect(jdogo.decode(jdogo.encode({'t': DateTime.utc(2026, 1, 2, 3, 4, 5)})), {'t': '2026-01-02T03:04:05.000Z'});
  });
}
