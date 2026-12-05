# JDogo for Dart and Flutter

JDogo is a compact, lossless text format for JSON-like data, made for LLM prompts and APIs. A list of objects becomes a table whose structure appears once, in a header, and the rows hold only values:

```text
@id+,customer,status,total
1001,Customer 0,shipped,20
1,Customer 1,pending,25
1,Customer 2,shipped,30
```

`id+` stores each id as the difference from the one above.

This package implements **JDogo spec 2.3.2**. It writes the same bytes as the [Java](https://github.com/jdogo-dev/jdogo-java), [Python](https://github.com/jdogo-dev/jdogo-python), [TypeScript](https://github.com/jdogo-dev/jdogo-js), [Go](https://github.com/jdogo-dev/jdogo-go), [Rust](https://github.com/jdogo-dev/jdogo-rust), [C#](https://github.com/jdogo-dev/jdogo-csharp), [Swift](https://github.com/jdogo-dev/jdogo-swift), [PHP](https://github.com/jdogo-dev/jdogo-php) and [Ruby](https://github.com/jdogo-dev/jdogo-ruby) SDKs on every shared vector in [jdogo-spec](https://github.com/jdogo-dev/jdogo-spec), and reads everything they write.

## Install

```sh
dart pub add jdogo      # or: flutter pub add jdogo
```

Dart 3.5 or newer, on the Dart VM and Flutter for Android, iOS, macOS, Windows and Linux. No dependencies.

## Quick start

```dart
import 'package:jdogo/jdogo.dart' as jdogo;

final text = jdogo.encode([
  {'id': 1001, 'status': 'shipped', 'total': 20},
  {'id': 1002, 'status': 'pending', 'total': 25.5},
]);
// @id,status,total
// 1001,shipped,20
// 1002,pending,25.5

final rows = jdogo.decode(text) as List; // the same list of maps, keys in order
```

Objects with a `toJson()` method (for example `json_serializable` classes) are written as what `toJson()` returns.

## Modes

| Function | Writes | Spec |
|---|---|---|
| `encode(v)` | The compact document: column differences (`id+`), dictionaries (`status@a;b`), shared prefixes and suffixes (`email$@example.com`), constants (`n=42`), ditto marks (`^`). The default, lossless format. | 2.0, 2.3 |
| `encode(v, timeDeltas: true)` | The same, with columns of UTC timestamps stored as differences (`ts+t`, `ts+t3`). Readers on spec 2.1 reject them, so turn it on once every reader is on 2.2. | 2.2 |
| `encode(v, mode: Mode.readable)` | Readable JDogo: full keys and values, no differences or dictionaries; wide sparse rows as `@:` record lines. Larger, but easy to read in logs and prompts. `encodeReadable(v, question: q, denseRows: true)` matches the other SDKs' prompt encoder. | 2.3 §3 |
| `encode(v, mode: Mode.typed)` | Typed JDogo: a line `!JDOGO/2 @doc`, then the compact document. | 2.0 §8 |
| `encodeValue(v)` | One value on one line, readable on its own (a context value, a tool payload). | 2.1 §2 |

| Function | Reads |
|---|---|
| `decode(text)` | Everything, as in every JDogo SDK (spec 2.1 §10): ignores a byte-order mark, reads compact, readable and typed JDogo and any JSON, and falls back to the JDogo 1.x reader only when the text is not a valid document and carries a 1.x marker. |

The 3.0 names are the same in every JDogo SDK: `encode` with a `mode` and `decode`. `read` and `encodeTyped` still work but are deprecated until 3.1 (`read` is now `decode`). In 2.x `decode` read documents and JSON only; it now also reads typed and 1.x text, and `decode(text, documentOnly: true)` keeps the 2.x behaviour. `timeDeltas` with a mode other than `Mode.compact` throws an `ArgumentError`.

Malformed text throws a `JDogoFormatException` (a `FormatException`) with the offset; readers never invent values such as nulls for missing cells. Documents nested deeper than 64 levels or with more than 100,000 items in one list throw a `JDogoLimitException` (change the limits with `maxDepth:` and `maxCollection:`). The encoders refuse values nested deeper than 64 levels, so they never write text a reader would reject.

## Values

| JSON | Dart |
|---|---|
| null | `null` |
| true, false | `bool` |
| string | `String` |
| integer | `int`, or `BigInt` beyond 64 bits (kept exactly) |
| other number | `double` |
| list | `List<Object?>` |
| object | `Map<String, Object?>`, keys in order |

`parseJson` and `toJson` convert between JSON text and these values; unlike `jsonDecode`, `parseJson` keeps integers of any size exactly. `jdogoEquals` compares two values (5 and 5.0 are equal, spec 2.1 rule 5.2).

Numbers follow the spec: a whole double below 10^15 is written as an integer, other doubles with the shortest digits in ECMAScript layout (`.5`, `1e-7`, `1e+21`), NaN and infinities as `null`, and a number too large for a double (`1e999`) is a parse error.

**Web:** on Flutter web and `dart compile js`, Dart has one number type, as JavaScript does: `5.0` and `5` are the same value, and integers beyond 2^53 lose precision unless they are `BigInt`. The package works there, but byte-for-byte output is tested on the Dart VM only.

## Not in this release

This package is the codec. The AI helpers of the other SDKs (`ask()` and compute, the prompt builder and its instructions, the optimizer, MCP, context sync), the streaming reader and writer, and writing JDogo 1.x text are not included.

## Development

```bash
git submodule update --init   # the shared fixtures, in spec/
dart pub get
dart analyze
dart test                     # every codec vector in spec/fixtures, byte for byte
```

`JDOGO_SPEC_DIR` points the tests at another checkout of jdogo-spec. `tool/bench.dart` and `tool/fuzz_bridge.dart` are the Dart sides of the cross-language benchmark (`scripts/bench_codecs.py`) and of the cross-language fuzzers in the jdogo hub (`scripts/fuzz_codecs.py --sdks java,py,ts,dart`).

## License

Apache 2.0
