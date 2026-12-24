// The full-data compute prompt against prompts written by Python's
// format_compute_prompt(question, data, view="full") (test/compute_full_view.json).
import 'dart:io';

import 'package:jdogo/compute.dart';
import 'package:jdogo/jdogo.dart' as jdogo;
import 'package:test/test.dart';

void main() {
  group('full view matches Python', () {
    final doc = jdogo.parseJson(File('test/compute_full_view.json').readAsStringSync()) as Map<String, Object?>;
    final cases = (doc['cases'] as List).cast<Map<String, Object?>>();
    test('has cases', () => expect(cases, isNotEmpty));
    for (final c in cases) {
      test(c['name'], () {
        final got = formatComputePrompt(c['question'] as String, c['data'], view: ComputeView.full);
        expect(got, c['expected']);
      });
    }
  });

  test('full view shows the data instead of the schema card', () {
    final rows = [
      {'id': 1, 'status': 'SHIPPED'},
      {'id': 2, 'status': 'PENDING'},
    ];
    final got =
        formatComputePrompt('How many orders shipped? Respond with only the number.', rows, view: ComputeView.full);
    expect(
        got,
        '$computeInstruction\n\n'
        "Data is a CSV table of all 2 rows (the complete result; nothing was left out): the first line (after '@') "
        'names the columns, then one row per line.\n\n'
        'Data (2 rows):\n@id,status\n1,SHIPPED\n2,PENDING\n\n'
        'Question: How many orders shipped?');
    expect(got, isNot(contains('Schema:')));
    expect(formatComputePrompt('q', rows), formatComputePrompt('q', rows, view: ComputeView.schema));
    expect(formatComputePrompt('q', rows), contains('Schema:'));
  });

  test('full view reports what the encoder rejects', () {
    Object? v = 1;
    for (var i = 0; i < 1100; i++) {
      v = [v];
    }
    expect(() => formatComputePrompt('q', v, view: ComputeView.full), throwsA(anything));
  });
}
