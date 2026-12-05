/// JDogo: a compact, lossless text format for JSON-like data, made for LLM prompts and APIs.
///
/// This library implements JDogo spec 2.3.2 and writes the same bytes as the Python, TypeScript and
/// Java SDKs on every shared conformance vector.
///
/// ```dart
/// import 'package:jdogo/jdogo.dart' as jdogo;
///
/// final text = jdogo.encode([
///   {'id': 1, 'name': 'Ana', 'city': 'Paris'},
///   {'id': 2, 'name': 'Bo', 'city': 'Oslo'},
/// ]); // '@id,name,city\n1,Ana,Paris\n2,Bo,Oslo'
/// final rows = jdogo.decode(text); // the same list
/// jdogo.encode(rows, mode: jdogo.Mode.readable); // full keys and values, for logs
/// ```
///
/// Values are `null`, `bool`, `String`, `int`, `BigInt` (integers beyond 64 bits), `double`, `List`
/// and `Map<String, Object?>`; maps keep their key order. Objects with a `toJson()` method are written
/// as what it returns.
library;

import 'src/decoder.dart';
import 'src/encoder.dart';
import 'src/legacy.dart';
import 'src/readable.dart';
import 'src/value.dart';

export 'src/value.dart'
    show
        JDogoException,
        JDogoFormatException,
        JDogoLimitException,
        defaultMaxCollection,
        defaultMaxDepth,
        defaultMaxExpansion,
        jdogoEquals,
        parseJson,
        toJson;

/// The JDogo specification this library implements.
const specVersion = '2.3.2';

/// The form [encode] writes, the same three in every JDogo SDK.
enum Mode {
  /// The smallest lossless text (the default).
  compact,

  /// Full key names and values, for logs and prompts ([encodeReadable] without its options).
  readable,

  /// The compact text after a '!JDOGO/2 @doc' line.
  typed,
}

/// The JDogo text for [value], by default the compact document: the lossless default format, the same
/// bytes the other SDKs write. [mode] picks [Mode.readable] or [Mode.typed]. [decode] gives the value
/// back.
///
/// With [timeDeltas], columns of canonical UTC timestamps ('2026-11-01T08:05:51Z', or with exactly
/// three fraction digits) are written as '+t' / '+t3' differences (spec 2.2). Readers that only know
/// spec 2.1 reject such documents, so turn it on once every reader is on 2.2. It works with
/// [Mode.compact] only; with another mode it throws [ArgumentError].
///
/// Throws [JDogoLimitException] for a value nested deeper than [defaultMaxDepth] levels, which no
/// reader would accept, and [ArgumentError] for a value that is not JSON-like.
String encode(Object? value, {Mode mode = Mode.compact, bool timeDeltas = false}) {
  if (timeDeltas && mode != Mode.compact) {
    throw ArgumentError.value(mode, 'mode', 'timeDeltas works with Mode.compact only');
  }
  switch (mode) {
    case Mode.compact:
      return encodeCompact(normalize(value), timeDeltas: timeDeltas);
    case Mode.readable:
      return encodeReadableText(normalize(value));
    case Mode.typed:
      final text = encodeCompact(normalize(value));
      return value == null ? '$typedV1Header\nnull' : '$typedDocMarker\n$text';
  }
}

/// Typed JDogo: the line '!JDOGO/2 @doc' followed by the compact document. null is written as
/// '!JDOGO/2 @mode TYPED' and a line 'null', as Java writes it.
@Deprecated('Use encode(value, mode: Mode.typed). Kept until 3.1.')
String encodeTyped(Object? value, {bool timeDeltas = false}) {
  final text = encode(value, timeDeltas: timeDeltas);
  return value == null ? '$typedV1Header\nnull' : '$typedDocMarker\n$text';
}

/// One value on one line, readable on its own (spec 2.1 section 2): a context value or a tool payload.
/// A string that would start a document, or read as another type, is quoted.
String encodeValue(Object? value) => writeInline(normalize(value), false, true);

/// Readable JDogo: full key names and values, with no differences, dictionaries or ditto marks. It is
/// larger than [encode]'s output but easy to read in logs and prompts, and every reader decodes it.
/// The same output as Java's DocCodec.encodeLegibleKeys, Python's encode_readable and TypeScript's
/// encodeReadable.
///
/// [question] keeps columns verbatim when it quotes one of their values, so a model can match the text
/// it was asked about. [denseRows] keeps wide sparse rows as one table instead of '@:' record lines.
String encodeReadable(Object? value, {String? question, bool denseRows = false}) =>
    encodeReadableText(normalize(value), question: question, denseRows: denseRows);

/// Reads JDogo text, the same in every JDogo SDK: compact, readable and typed ('!JDOGO/2') text, any
/// JSON, and text written by JDogo 1.x when it is not a valid document and carries a 1.x marker (spec
/// 2.1 section 10). A byte-order mark is ignored and empty or whitespace-only text reads as null. Invalid
/// text throws [JDogoFormatException], a limit [JDogoLimitException]; [decode] never makes up values.
///
/// With [documentOnly], it reads compact and readable documents and JSON only, as [decode] did in 2.x:
/// typed and 1.x text throw [JDogoFormatException]. Use it for input that must be a document.
Object? decode(String text,
    {int maxDepth = defaultMaxDepth,
    int maxCollection = defaultMaxCollection,
    int maxExpansion = defaultMaxExpansion,
    bool documentOnly = false}) {
  if (documentOnly) {
    return decodeDocument(text, maxDepth: maxDepth, maxCollection: maxCollection, maxExpansion: maxExpansion);
  }
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final legacy = LegacyReader(maxDepth, maxCollection, maxExpansion);
  if (text.trim().startsWith('!JDOGO/2')) return legacy.decodeTyped(text);
  try {
    return decodeDocument(text, maxDepth: maxDepth, maxCollection: maxCollection, maxExpansion: maxExpansion);
  } on JDogoFormatException {
    if (looksV1(text)) return legacy.decodeV1(text);
    rethrow;
  }
}

/// [decode], under its 2.x name.
@Deprecated('Use decode, which reads the same text since 3.0. Kept until 3.1.')
Object? read(String text, {int maxDepth = defaultMaxDepth, int maxCollection = defaultMaxCollection}) =>
    decode(text, maxDepth: maxDepth, maxCollection: maxCollection);
