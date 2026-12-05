import 'dart:math';

import 'package:jdogo/jdogo.dart' as jdogo;
import 'package:test/test.dart';

class Item {
  Item(this.sku, this.qty);
  final String sku;
  final int qty;
  Map<String, Object?> toJson() => {'sku': sku, 'qty': qty};
}

void main() {
  test('numbers follow the spec', () {
    final cases = <Object?, String>{
      5.0: '5',
      -0.0: '0',
      0.5: '.5',
      -0.25: '-.25',
      1e21: '1e+21',
      1e-7: '1e-7',
      1.5e300: '1.5e+300',
      123456789012345.0: '123456789012345',
      1e15: '1000000000000000',
      0.000001: '.000001',
      5e-324: '5e-324',
      BigInt.two.pow(70): '1180591620717411303424',
    };
    cases.forEach((v, want) => expect(jdogo.encodeValue(v), want, reason: '$v'));
    expect(jdogo.encodeReadable([0.5, 5.0, 1e7]), '[0.5,5.0,1.0E7]');
    final v = jdogo.decode('[1e-400,9223372036854775808,-9223372036854775808,007]') as List;
    expect(v[0], 0.0);
    expect(v[1], BigInt.parse('9223372036854775808'));
    expect(v[2], isA<int>());
    expect(v[3], 7);
  });

  test('a whole double beyond 2^53 reads back as the same number', () {
    // Written as the digits 100000000000001000 (spec 2.3 rule 1.3), read back as an integer.
    const x = 100000000000001000.0;
    expect(jdogo.encode([x]), '[100000000000001000]');
    expect(jdogo.jdogoEquals(jdogo.decode(jdogo.encode([x])), [x]), isTrue);
    expect(jdogo.jdogoEquals(double.infinity, BigInt.parse('1' * 400)), isFalse);
  });

  test('record lines keep the leading zero, so fractions read back as numbers', () {
    final rows = [
      {'A': 0.5},
      {'A': 0.5},
    ];
    expect(jdogo.encodeReadable(rows), '@:A\n0.5\n0.5');
    expect(jdogo.decode(jdogo.encodeReadable(rows)), rows);
  });

  test('strings read back unchanged in every mode', () {
    for (final s in [
      '',
      ' x',
      'x ',
      'true',
      '~',
      '^',
      '@x',
      '007',
      '1e5',
      'a,b',
      '[x]',
      '{a:1}',
      'line\nbreak',
      '\b\f\x01',
      'é東😀',
      r'a\b',
      '"q"',
      'x=y',
      r'$ref',
      '\ud83d'
    ]) {
      final rows = [
        {'v': s},
        {'v': s},
        {'v': 'other'}
      ];
      for (final text in [jdogo.encode(rows), jdogo.encodeReadable(rows), jdogo.encodeValue(rows)]) {
        expect(jdogo.decode(text), rows, reason: text);
      }
    }
  });

  test('ditto marks and differences, as the Python SDK writes them', () {
    const cities = ['Berlin', 'Paris', 'Rome'];
    final rows = [
      for (var i = 0; i < 7; i++) {'id': 1000 + i, 'city': cities[i % 3] + 'x' * i, 'n': i < 5 ? 42 : 7},
    ];
    final text = jdogo.encode(rows);
    expect(text,
        '@id+,city,n\n1000,Berlin,42\n1,Parisx,^\n1,Romexx,^\n1,Berlinxxx,^\n1,Parisxxxx,^\n1,Romexxxxx,7\n1,Berlinxxxxxx,7');
    expect(jdogo.decode(text), rows);
  });

  test('objects with toJson()', () {
    expect(
        jdogo.encode({
          'items': [Item('A-1', 2), Item('A-2', 1)]
        }),
        '@=items[]{sku,qty}\n[A-1,2;A-2,1]');
  });

  test('errors', () {
    expect(
        () => jdogo.decode('@a,b\n1'),
        throwsA(isA<jdogo.JDogoFormatException>()
            .having((e) => '$e', 'text', startsWith('Invalid JDogo document at offset'))));
    expect(() => jdogo.decode('${'[' * 65}${']' * 65}'), throwsA(isA<jdogo.JDogoLimitException>()));
    expect(() => jdogo.decode('[1,2,3]', maxCollection: 2), throwsA(isA<jdogo.JDogoLimitException>()));
    Object? deep = 'x';
    for (var i = 0; i < 65; i++) {
      deep = [deep];
    }
    expect(() => jdogo.encode(deep), throwsA(isA<jdogo.JDogoLimitException>()));
    expect(() => jdogo.encode({1: 'x'}), throwsArgumentError);
    expect(() => jdogo.encode(Object()), throwsArgumentError);
  });

  test('typed JDogo, and the old typed layout', () {
    expect(jdogo.encode(null, mode: jdogo.Mode.typed), '!JDOGO/2 @mode TYPED\nnull');
    expect(jdogo.encode({'a': 1}, mode: jdogo.Mode.typed), '!JDOGO/2 @doc\n{a:1}');
    expect(jdogo.decode('!JDOGO/2 @mode TYPED\n@fields id:int32,name:string\n1|Ana\n2|B\\|o'), [
      {'id': 1, 'name': 'Ana'},
      {'id': 2, 'name': 'B|o'},
    ]);
  });

  test('random values round trip in every mode', () {
    final r = Random(1);
    for (var i = 0; i < 3000; i++) {
      final v = randomValue(r, 0);
      for (final text in [
        jdogo.encode(v),
        jdogo.encode(v, timeDeltas: true),
        jdogo.encodeReadable(v),
        jdogo.encode(v, mode: jdogo.Mode.typed),
      ]) {
        final back = jdogo.decode(text);
        expect(jdogo.jdogoEquals(v, back), isTrue,
            reason: 'value ${jdogo.toJson(v)}\nwritten $text\nread ${jdogo.toJson(back)}');
      }
    }
  });

  // Expected strings are the Java codec's own output: a letter before a prefix digit is one UTF-16 unit (never
  // half of 𝐀), the digit is any Unicode Nd ('٣', not '²'), a no-break space is not whitespace, and a non-empty
  // value costs at least one token.
  test('column choices match the Java codec byte for byte', () {
    const cases = [
      (['𝐀1', '𝐀2', '𝐀3'], '@c\n𝐀1\n𝐀2\n𝐀3'),
      (['ab٣', 'ab٤', 'ab٥'], '@c^ab\n٣\n٤\n٥'),
      (['xé²1', 'xé²2', 'xé²3'], '@c\nxé²1\nxé²2\nxé²3'),
      (['é-', 'é-', 'é- '], '@c^é-\n""\n""\n '),
      ([' é_', ' é_', ' ', ' '], '@c@" é_";" "\n0\n0\n1\n1'),
    ];
    for (final (col, want) in cases) {
      final rows = [
        for (final c in col) {'c': c}
      ];
      final enc = jdogo.encode(rows);
      expect(enc, want, reason: '$col');
      expect(jdogo.decode(enc), rows);
    }
  });
}

// ------------------------------------------------------------------ random values aimed at the format's edges

const _tricky = [
  'true',
  'false',
  'null',
  '~',
  '^',
  '007',
  '1e5',
  '.5',
  '-0',
  '0',
  '1.0',
  '-1',
  '+1',
  'NaN',
  '',
  ' ',
  '  x  ',
  'a b',
  'ORD-0001',
  'SKU-100',
  'x,y',
  'é',
  '東京',
  '١٢٣',
  '😀',
  '\u0000',
  '\u001f',
  '"quoted"',
  r'a\b',
  '@id',
  r'$ref',
  '=x',
  'x=',
  '-',
  '.',
  'e',
  '1e',
  '1.',
  '[a]',
  '{a:1}',
  '(x)',
  'a;b',
  'line\nbreak',
  'tab\there',
  '2026-11-01T08:05:51Z',
  '2026-11-01T08:05:51.123Z',
  'user_77',
];
const _alphabet = ',;[]{}()"\\\n\r\t~^@\$+=:?#|/\' abcXYZ019-_.é東😀';

String _str(Random r) {
  if (r.nextDouble() < 0.4) return _tricky[r.nextInt(_tricky.length)];
  final runes = _alphabet.runes.toList();
  return String.fromCharCodes([for (var i = r.nextInt(10); i > 0; i--) runes[r.nextInt(runes.length)]]);
}

Object? _scalar(Random r) => switch (r.nextInt(9)) {
      0 => null,
      1 => r.nextBool(),
      2 => r.nextInt(200) - 50,
      3 => [1 << 31, -(1 << 63), (1 << 62) * 2 - 1, 9007199254740993][r.nextInt(4)],
      4 => BigInt.parse('1234567890123456789012345') * BigInt.from(r.nextBool() ? 1 : -1),
      5 => [0.5, -0.25, 1e21, 1e-7, 5.0, 123.456, 1e300, -0.0][r.nextInt(8)],
      6 => r.nextDouble() * 1000,
      _ => _str(r),
    };

Object? randomValue(Random r, int depth) {
  final k = depth > 3 ? 0 : r.nextInt(10);
  if (k < 4) return _scalar(r);
  if (k < 7) return _table(r, depth);
  if (k == 7) return [for (var i = r.nextInt(4); i > 0; i--) randomValue(r, depth + 1)];
  return {for (var i = r.nextInt(4); i > 0; i--) _str(r): randomValue(r, depth + 1)};
}

/// Rows that share columns, with constants, prefixes, sequences, nulls and missing cells.
List<Object?> _table(Random r, int depth) {
  final n = 1 + r.nextInt(8);
  final cols = [for (var i = 1 + r.nextInt(4); i > 0; i--) _str(r)];
  final styles = [for (final _ in cols) r.nextInt(6)];
  return [
    for (var row = 0; row < n; row++)
      {
        for (var c = 0; c < cols.length; c++)
          if (r.nextDouble() > 0.1)
            cols[c]: switch (styles[c]) {
              0 => 'ORD-${1000 + row}',
              1 => 1000 + row * 3,
              2 => 'same',
              3 => ['a', 'b'][r.nextInt(2)],
              4 when depth < 2 => randomValue(r, depth + 1),
              _ => _scalar(r),
            },
      },
  ];
}
