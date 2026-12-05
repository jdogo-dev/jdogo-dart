// The Dart side of the cross-language fuzzers in the jdogo hub (scripts/fuzz_codecs.py,
// scripts/fuzz_malformed.py). It speaks the same protocol as the other bridges:
//
//   dart run tool/fuzz_bridge.dart encode in.json out.json    in: JSON array of JSON texts;          out: [{ok, text | error}]
//   timeencode                                                 the same, with spec 2.2 time columns turned on
//   reencode                                                   in: documents; decode each and encode it again
//   dart run tool/fuzz_bridge.dart decode in.json out.json    in: JSON array of documents (or null); out: [{ok, json | error}]
//   typedencode / typeddecode                                  the same, for typed JDogo
//   legacydecode                                               decode with the default reader (1.x fallback)
//
// Each result also carries "ms", the time the call took. Compile it once for speed:
//   dart compile exe tool/fuzz_bridge.dart -o build/fuzz_bridge
import 'dart:convert';
import 'dart:io';

import 'package:jdogo/jdogo.dart' as jdogo;

void main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln('usage: fuzz_bridge <mode> in.json out.json');
    exit(2);
  }
  final [mode, inFile, outFile] = args;
  final items = (jsonDecode(File(inFile).readAsStringSync()) as List).cast<String?>();
  final out = [
    for (final item in items)
      () {
        final watch = Stopwatch()..start();
        final r = _run(mode, item);
        return {...r, 'ms': watch.elapsedMicroseconds / 1000};
      }(),
  ];
  File(outFile).writeAsStringSync(jsonEncode(out));
}

Map<String, Object?> _run(String mode, String? item) {
  try {
    if (item == null) throw StateError('no input');
    switch (mode) {
      case 'encode':
        return {'ok': true, 'text': jdogo.encode(jdogo.parseJson(item))};
      case 'timeencode':
        return {'ok': true, 'text': jdogo.encode(jdogo.parseJson(item), timeDeltas: true)};
      case 'reencode':
        return {'ok': true, 'text': jdogo.encode(jdogo.decode(item, documentOnly: true))};
      case 'typedencode':
        return {'ok': true, 'text': jdogo.encode(jdogo.parseJson(item), mode: jdogo.Mode.typed)};
      case 'decode':
        return {'ok': true, 'json': jdogo.toJson(jdogo.decode(item, documentOnly: true))};
      case 'typeddecode' || 'legacydecode':
        return {'ok': true, 'json': jdogo.toJson(jdogo.decode(item))};
    }
    throw ArgumentError('unknown mode $mode');
  } catch (e) {
    // Every failure is a finding, a crash included: report it like the other bridges do.
    final type = e.runtimeType.toString();
    return {'ok': false, 'error': '$type: ${e.toString().split('\n').first}', 'errorType': type};
  }
}
