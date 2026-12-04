/// JDogo: a compact, lossless text format for JSON-like data, made for LLM prompts and APIs.
///
/// This library implements JDogo spec 2.3.0 and writes the same bytes as the Python, TypeScript and
/// Java SDKs on every shared conformance vector.
///
/// ```dart
/// import 'package:jdogo/jdogo.dart' as jdogo;
///
/// final text = jdogo.encode([
///   {'id': 1, 'name': 'Ana', 'city': 'Paris'},
///   {'id': 2, 'name': 'Bo', 'city': 'Oslo'},
/// ]); // '@id,name,city\n1,Ana,Paris\n2,Bo,Oslo'
/// final rows = jdogo.read(text); // the same list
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
        JDogoFormatException,
        JDogoLimitException,
        defaultMaxCollection,
        defaultMaxDepth,
        jdogoEquals,
        parseJson,
        toJson;

/// The JDogo specification this library implements.
const specVersion = '2.3.0';

/// The compact JDogo document for [value]: the lossless default format, the same bytes the other SDKs
/// write. [read] or [decode] gives the value back.
///
/// With [timeDeltas], columns of canonical UTC timestamps ('2026-11-01T08:05:51Z', or with exactly
/// three fraction digits) are written as '+t' / '+t3' differences (spec 2.2). Readers that only know
/// spec 2.1 reject such documents, so turn it on once every reader is on 2.2.
///
/// Throws [JDogoLimitException] for a value nested deeper than [defaultMaxDepth] levels, which no
/// reader would accept, and [ArgumentError] for a value that is not JSON-like.
String encode(Object? value, {bool timeDeltas = false}) => encodeCompact(normalize(value), timeDeltas: timeDeltas);

/// Typed JDogo: the line '!JDOGO/2 @doc' followed by the compact document. null is written as
/// '!JDOGO/2 @mode TYPED' and a line 'null', as Java writes it.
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

/// Reads a JDogo document, which includes any JSON text. Empty or whitespace-only text reads as null.
/// Text that is not a valid document throws [JDogoFormatException]; [decode] never falls back to a
/// looser reading. Use [read] to also accept typed JDogo and text written by JDogo 1.x.
Object? decode(String text, {int maxDepth = defaultMaxDepth, int maxCollection = defaultMaxCollection}) =>
    decodeDocument(text, maxDepth: maxDepth, maxCollection: maxCollection);

/// The default reader (spec 2.1 section 10): ignores a byte-order mark, reads typed JDogo ('!JDOGO/2')
/// and documents, and reads text as JDogo 1.x only when it is not a valid document and carries a 1.x
/// marker. Anything else that does not parse throws the document reader's [JDogoFormatException].
Object? read(String text, {int maxDepth = defaultMaxDepth, int maxCollection = defaultMaxCollection}) {
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final legacy = LegacyReader(maxDepth, maxCollection);
  if (text.trim().startsWith('!JDOGO/2')) return legacy.decodeTyped(text);
  try {
    return decodeDocument(text, maxDepth: maxDepth, maxCollection: maxCollection);
  } on JDogoFormatException {
    if (looksV1(text)) return legacy.decodeV1(text);
    rethrow;
  }
}
