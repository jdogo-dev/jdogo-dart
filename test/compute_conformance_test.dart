// Every shared compute vector in jdogo-spec/fixtures/compute_vectors.json, compared the way the Python and
// TypeScript conformance tests compare them, plus the limits and the cases JSON cannot hold (non-finite values).
import 'dart:io';

import 'package:jdogo/compute.dart';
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

final _decimal = RegExp(r'^(-?)([0-9]+)(?:\.([0-9]+))?(?:e([+-]?[0-9]+))?$', caseSensitive: false);

/// A number or a digit string as plain decimal digits, as written: 1e308 -> "1" + 308 zeros, 0.30 -> "0.3".
String exactText(Object? v) {
  final m = _decimal.firstMatch('$v');
  if (m == null) fail('not a decimal: $v');
  var whole = m[2]!, frac = m[3] ?? '';
  final exp = int.parse(m[4] ?? '0');
  if (exp > 0) {
    final f = frac.padRight(exp, '0');
    whole += f.substring(0, exp);
    frac = f.substring(exp);
  } else if (exp < 0) {
    final i = whole.padLeft(-exp + 1, '0');
    frac = i.substring(i.length + exp) + frac;
    whole = i.substring(0, i.length + exp);
  }
  whole = whole.replaceFirst(RegExp(r'^0+(?=\d)'), '');
  frac = frac.replaceFirst(RegExp(r'0+$'), '');
  final text = frac.isEmpty ? whole : '$whole.$frac';
  return m[1]!.isNotEmpty && text != '0' ? '-$text' : text;
}

void main() {
  final vectors = (fixture('compute_vectors.json') as List).cast<Json>();

  test('the spec has every compute vector', () {
    expect(vectors.length, greaterThanOrEqualTo(218));
  });

  for (final v in vectors) {
    final name = v['name'] as String;
    final type = v['type'] as String;
    test('$type: $name', () {
      switch (type) {
        case 'eval':
          final expr = v['expression'] as String;
          final exp = v['expected'] as Json;
          final res = runCompute(expr, v['data'], withRefs: v['with_refs'] == true);
          expect(res.ok, exp['ok'], reason: '[$name] ok on $expr: ${res.error}');
          if (exp['ok'] == true) {
            if (exp.containsKey('exact_value')) {
              // the result must equal these decimal digits exactly (a number, or digits in a string)
              expect(exactText(res.value), exactText(exp['exact_value']), reason: '[$name] exact value on $expr');
            } else if (exp['value'] == null) {
              expect(res.value, isNull, reason: '[$name] value on $expr');
            } else if (exp['value'] is num) {
              expect(res.value, isA<num>(), reason: '[$name] value on $expr: ${res.value}');
              expect((res.value as num) - (exp['value'] as num), closeTo(0, 1e-4), reason: '[$name] value on $expr');
            } else {
              expect(jdogo.jdogoEquals(res.value, exp['value']), isTrue,
                  reason: '[$name] value on $expr: expected ${exp['value']}, got ${res.value}');
            }
            if (exp.containsKey('matched_rows')) {
              expect(res.matchedRows, exp['matched_rows'], reason: '[$name] matched_rows');
            }
            if (exp.containsKey('row_refs')) {
              expect(jdogo.jdogoEquals(res.rowRefs, exp['row_refs']), isTrue,
                  reason: '[$name] row_refs: expected ${exp['row_refs']}, got ${res.rowRefs}');
            }
            if (exp.containsKey('row_refs_capped')) {
              expect(res.rowRefsCapped, exp['row_refs_capped'], reason: '[$name] row_refs_capped');
            }
          } else {
            expect(res.error, isNotNull, reason: '[$name] expected an error on $expr');
            final want = exp['error_contains'] as String?;
            if (want != null && want.isNotEmpty) {
              expect(res.error!.toLowerCase(), contains(want.toLowerCase()), reason: '[$name] error message');
            }
          }
        case 'check':
          final status = verifyResult(v['expression'] as String, v['data'], v['value']);
          final want = (v['expected'] as Json)['check_status'] as String;
          expect(status.startsWith(want), isTrue, reason: '[$name] check gave $status');
        case 'schema_card':
          expect(generateSchemaCard(v['data']), v['expected_card'],
              reason: '[$name] schema card must be byte-identical');
        case 'compute_question':
          expect(questionForCompute(v['question'] as String?), v['expected_question']);
        case 'parse_answer':
          expect(parseComputeAnswer(v['text'] as String?), v['expected_expression'], reason: '[$name] on ${v['text']}');
        default:
          fail('unknown vector type $type');
      }
    });
  }

  test('the instructions match the spec fixture byte for byte', () {
    final cases = {
      for (final c in ((fixture('instruction_vectors.json') as Json)['cases'] as List).cast<Json>())
        c['constant']: c['text']
    };
    expect(computeRoutingInstruction, cases['COMPUTE_ROUTING_INSTRUCTION']);
    expect(computeInstruction, cases['COMPUTE_INSTRUCTION']);
  });

  group('limits', () {
    test('a long expression is rejected', () {
      final expr = 'count where ${List.filled(600, 'active = true').join(' and ')}';
      expect(expr.length, greaterThan(10000));
      final res = runCompute(expr, [
        {'active': true}
      ]);
      expect(res.ok, isFalse);
      expect(res.error, 'Expression too long');
    });

    test('a deeply nested expression is rejected', () {
      final res = runCompute('count where ${'(' * 33}active = true${')' * 33}', [
        {'active': true}
      ]);
      expect(res.ok, isFalse);
      expect(res.error, 'Expression nested too deeply');
    });

    test('more than 1,000,000 rows are rejected', () {
      final res = runCompute('count', List.filled(1000001, {'active': true}));
      expect(res.ok, isFalse);
      expect(res.error, 'Dataset exceeds maximum limit of 1,000,000 rows');
    });

    test('a filtered sum over 1,000,000 rows finishes in a fixed time', () {
      final rows = [
        for (var i = 0; i < 1000000; i++) {'active': true, 'qty': i % 7}
      ];
      final watch = Stopwatch()..start();
      final res = runCompute('sum(qty) where active = true', rows);
      expect(res.ok, isTrue);
      expect(res.value, rows.fold<int>(0, (a, r) => a + (r['qty'] as int)));
      expect(watch.elapsed.inSeconds, lessThan(10));
    });
  });

  group('non-finite values (JSON cannot hold them)', () {
    for (final agg in ['sum', 'avg', 'min', 'max', 'median']) {
      for (final bad in [double.infinity, double.negativeInfinity, double.nan]) {
        test('$agg with $bad is out of range', () {
          final res = runCompute('$agg(v)', [
            {'v': 1},
            {'v': bad}
          ]);
          expect(res.ok, isFalse);
          expect(res.error, contains('out of range'));
        });
      }
    }

    test('an average whose exact total is fine stays finite', () {
      expect(
          runCompute('avg(v)', [
            {'v': 1.7e308},
            {'v': 1.7e308}
          ]).value,
          1.7e308);
    });

    test('the check does not pass a non-finite value', () {
      final rows = [
        {'v': 1},
        {'v': double.infinity}
      ];
      expect(verifyResult('sum(v)', rows, double.infinity), startsWith('not checked'));
    });
  });

  group('exact sums', () {
    test('whole totals past 2^53 keep every digit', () {
      expect(exactSum([9007199254740991, 2]), 9007199254740993);
      expect(exactSum([BigInt.parse('99999999999999999999'), 1]), '100000000000000000000');
    });

    test('decimals add as written', () {
      expect(exactSum([0.1, 0.2]), 0.3);
      expect(exactSum([1.5, 2.5]), 4.0);
      expect(exactSum([1e16, 0.5]), '10000000000000000.5');
    });

    test('a rounded whole total is a mismatch', () {
      final rows = [
        for (var i = 0; i < 11; i++) {'v': 999999999999999}
      ];
      expect(runCompute('sum(v)', rows).value, 10999999999999989);
      expect(verifyResult('sum(v)', rows, 10999999999999989), 'passed');
      expect(verifyResult('sum(v)', rows, 10999999999999988.0), startsWith('mismatch'));
    });

    test('group scores and the check use exact totals', () {
      final rows = [
        {'team': 'A', 'v': 100000000000000},
        {'team': 'A', 'v': 0.001},
        {'team': 'A', 'v': -100000000000000},
        {'team': 'B', 'v': 0.0005},
      ];
      expect(runCompute('top group by team with sum(v)', rows).value, 'A');
      expect(runCompute('bottom group by team with avg(v)', rows).value, 'A');
      const expr = 'sum(v) where team = "A"';
      expect(runCompute(expr, rows).value, 0.001);
      expect(verifyResult(expr, rows, 0.001), 'passed');
      expect(verifyResult(expr, rows, 0), startsWith('mismatch'));
      expect(verifyResult('avg(v) where team = "A"', rows, 0.0003333333333333333), 'passed');
    });
  });

  test('NEED_ROWS replies', () {
    expect(isNeedRows('NEED_ROWS.'), isTrue);
    expect(isNeedRows('The answer is need_rows here'), isTrue);
    expect(isNeedRows('count where s = "x"'), isFalse);
    expect(isNeedRows(null), isFalse);
    expect(parseComputeAnswer('NEED_ROWS'), isNull);
  });

  test('group-by, ratio and median are flagged', () {
    expect(isGroupByQuery('top group by team with sum(points)'), isTrue);
    expect(isGroupByQuery('ratio(count where a = 1, count)'), isTrue);
    expect(isGroupByQuery('median(x)'), isTrue);
    expect(isGroupByQuery('count where a = 1'), isFalse);
    expect(isGroupByQuery('not an expression'), isFalse);
  });

  test('the prompts carry the instruction, the card and the cleaned question', () {
    final rows = [
      {'a': 1}
    ];
    expect(formatRoutingPrompt('How many? Respond with only the number.', rows),
        '$computeRoutingInstruction\n\nTable: 1 rows\nColumns:\n- a (number): 1..1 [e.g. 1]\n\nQuestion: How many?');
    expect(formatComputePrompt('How many?', rows), startsWith('$computeInstruction\n\nSchema:\nTable: 1 rows'));
  });
}
