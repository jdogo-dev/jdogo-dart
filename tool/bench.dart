// The Dart side of the cross-language codec benchmark in the jdogo hub (scripts/bench_codecs.py). Every
// SDK's bench program does the same:
//
//   dart compile exe tool/bench.dart -o build/bench && build/bench <conformance_encode_vectors.json> <out.json>
//
// It reads the 206 shared values, checks that its compact output equals the shared bytes, then times one
// pass over all values for each operation: compact encode, decode of the compact documents, readable
// encode, and dart:convert's JSON encode and decode as a baseline. Each time is the median of 11 batches
// of at least 200 ms, after 1 s of warm-up. It writes nanoseconds per pass.
import 'dart:convert';
import 'dart:io';

import 'package:jdogo/jdogo.dart' as jdogo;

Object? sink;

double median(void Function() op) {
  final warm = Stopwatch()..start();
  while (warm.elapsedMilliseconds < 1000) {
    op();
  }
  final one = Stopwatch()..start();
  op();
  final per = (200000 / (one.elapsedMicroseconds < 1 ? 1 : one.elapsedMicroseconds)).ceil();
  final batches = <double>[];
  for (var b = 0; b < 11; b++) {
    final w = Stopwatch()..start();
    for (var i = 0; i < per; i++) {
      op();
    }
    batches.add(w.elapsedMicroseconds * 1000 / per);
  }
  batches.sort();
  return batches[5];
}

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: bench <conformance_encode_vectors.json> <out.json>');
    exit(2);
  }
  final raw = File(args[0]).readAsStringSync();
  final vectors = (jdogo.parseJson(raw) as List).cast<Map<String, Object?>>();
  final plain = (jsonDecode(raw) as List).map((v) => (v as Map)['data']).toList();
  final values = [for (final v in vectors) v['data']];
  final compact = [for (final v in vectors) v['compact'] as String];
  final jsonTexts = [for (final v in plain) jsonEncode(v)];
  var mismatches = 0;
  for (var i = 0; i < values.length; i++) {
    if (jdogo.encode(values[i]) != compact[i]) mismatches++;
  }
  final ns = {
    'encode': median(() {
      for (final v in values) {
        sink = jdogo.encode(v);
      }
    }),
    'decode': median(() {
      for (final c in compact) {
        sink = jdogo.decode(c);
      }
    }),
    'readable': median(() {
      for (final v in values) {
        sink = jdogo.encodeReadable(v);
      }
    }),
    'json_encode': median(() {
      for (final v in plain) {
        sink = jsonEncode(v);
      }
    }),
    'json_decode': median(() {
      for (final t in jsonTexts) {
        sink = jsonDecode(t);
      }
    }),
  };
  File(args[1]).writeAsStringSync(
    jsonEncode({'sdk': 'dart', 'values': values.length, 'mismatches': mismatches, 'ns': ns}),
  );
}
