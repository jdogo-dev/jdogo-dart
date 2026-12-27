<p align="center">
  <a href="https://jdogo.dev">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://jdogo.dev/assets/readme/hero-dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="https://jdogo.dev/assets/readme/hero-light.svg">
      <img alt="JDogo: 67 tokens vs TOON 83 and JSON 121 for the same five records" src="https://jdogo.dev/assets/readme/hero.svg" width="100%">
    </picture>
  </a>
</p>

<p align="center">
  <a href="https://pub.dev/packages/jdogo"><img src="https://raw.githubusercontent.com/jdogo-dev/jdogo/main/docs/images/readme/badges/pubdev.svg" alt="pub.dev v3.1.1"></a>
  <a href="https://dart.dev"><img src="https://raw.githubusercontent.com/jdogo-dev/jdogo/main/docs/images/readme/badges/dart-ver.svg" alt="Dart 3.5+ | Flutter"></a>
  <a href="https://github.com/jdogo-dev/jdogo-spec"><img src="https://raw.githubusercontent.com/jdogo-dev/jdogo/main/docs/images/readme/badges/spec.svg" alt="Spec 2.3.2"></a>
  <a href="https://www.apache.org/licenses/LICENSE-2.0"><img src="https://raw.githubusercontent.com/jdogo-dev/jdogo/main/docs/images/readme/badges/license.svg" alt="Apache-2.0"></a>
  <a href="https://jdogo.dev/docs/sdk/dart"><img src="https://raw.githubusercontent.com/jdogo-dev/jdogo/main/docs/images/readme/badges/docs.svg" alt="Docs"></a>
  <a href="https://youtu.be/r4_eN3yPzdk"><img src="https://raw.githubusercontent.com/jdogo-dev/jdogo/main/docs/images/readme/badges/youtube.svg" alt="Watch Official Film"></a>
</p>

<p align="center">
  <strong>JDogo for Dart & Flutter</strong> — Smaller payloads over mobile networks, half the LLM tokens, zero dependencies.<br>
  Android, iOS, macOS, Windows, Linux, and Web · Byte-identical across 11 languages · Dart 3.5+.
</p>

<p align="center">
  <a href="https://jdogo.dev/playground"><strong>Playground</strong></a> ·
  <a href="https://jdogo.dev/docs/sdk/dart">Dart Docs</a> ·
  <a href="https://jdogo.dev/benchmarks">Benchmarks</a> ·
  <a href="https://jdogo.dev/docs/sdks">All 11 Languages</a>
</p>


<p align="center">
  <a href="https://youtu.be/r4_eN3yPzdk">
    <img src="https://raw.githubusercontent.com/jdogo-dev/jdogo/main/docs/images/readme/launch-film-thumb.jpg" alt="Watch JDogo 3.0 Official Launch Film on YouTube (−53.6% tokens, smaller than Avro, zero code changes)" width="85%">
  </a><br>
  <sub><a href="https://youtu.be/r4_eN3yPzdk">▶ Watch the official JDogo 3.0 launch film on YouTube (1:47)</a></sub>
</p>

---

## Install & Quick Start

```bash
dart pub add jdogo      # or: flutter pub add jdogo
```

```dart
import 'package:jdogo/jdogo.dart' as jdogo;

final text = jdogo.encode([
  {'id': 1001, 'status': 'shipped', 'total': 20},
  {'id': 1002, 'status': 'pending', 'total': 25.5},
]);
// @id,status,total
// 1001,shipped,20
// 1002,pending,25.5

final rows = jdogo.decode(text) as List; // exact list of maps, keys in order
```

Objects with a `toJson()` method (including `json_serializable` and `DateTime` as ISO-8601) encode directly.

---

## Why Dart & Flutter apps use JDogo

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://jdogo.dev/assets/readme/wire-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://jdogo.dev/assets/readme/wire-light.svg">
    <img alt="Wire size after gzip across 200 payloads: JDogo 332 KB vs Avro 417 KB vs JSON 480 KB" src="https://jdogo.dev/assets/readme/wire.svg" width="100%">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://jdogo.dev/assets/readme/sdk-speed-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://jdogo.dev/assets/readme/sdk-speed-light.svg">
    <img alt="JDogo 3.0.1 codec throughput across all 10 SDKs" src="https://jdogo.dev/assets/readme/sdk-speed.svg" width="100%">
  </picture>
</p>

- **−53.6% LLM prompt tokens** vs. minified JSON and **−30.9%** vs. TOON 4.4 (`o200k`).
- **−66.0% raw bytes** and **−30.8% after gzip** vs. minified JSON—ideal for bandwidth-sensitive Flutter apps talking to Python, Go, Rust, or Java backends.
- **200/200 lossless round trips** with `BigInt` support and zero migration (any JSON is valid JDogo).
- **14.1 MB/s encode · 26.8 MB/s decode** on Dart AOT.

---

## Modes, timestamps & security limits

```dart
// Readable mode or delta-encoded UTC timestamps (+t / +t3):
final logs = jdogo.encode(events, timeDeltas: true);
final readable = jdogo.encode(events, mode: jdogo.Mode.readable);

// Safe by default (Spec 2.3.2): depth <= 64, collection <= 100k, expansion <= 50M chars
final data = jdogo.decode(untrusted, maxExpansion: 50000000);
```

Full API & examples: **[jdogo.dev/docs/sdk/dart](https://jdogo.dev/docs/sdk/dart)**.

---

## Compute (exact answers over a table)

`package:jdogo/compute.dart`: a model answers with a short query expression instead of a number, and the package evaluates it over the rows, exactly and without running model text. The same grammar, results and schema card as the Python, TypeScript and Java SDKs.

```dart
import 'package:jdogo/compute.dart';

final prompt = formatComputePrompt('Total shipped amount?', rows); // schema card, not the rows
final expr = parseComputeAnswer(modelReply); // e.g. 'sum(amount) where status = "SHIPPED"'
final result = runCompute(expr!, rows); // exact: 0.1 + 0.2 is 0.3, totals past 2^53 keep every digit
verifyResult(expr, rows, result.value); // 'passed', 'mismatch: ...' or 'not checked: ...'
```

A total that no number holds exactly comes back as its digits in a `String`; Infinity or NaN in an aggregate is an error ("out of range").

`formatComputePrompt(question, rows, view: ComputeView.full)` puts the rows themselves in the prompt, as readable JDogo, instead of the schema card: more input tokens, but the model sees the values.

---

## Not in this release

This package is the codec and compute. The other AI helpers of the other SDKs (`ask()`, the prompt builder and its instructions, the optimizer, MCP, context sync), the streaming reader and writer, and writing JDogo 1.x text are not included. Compute is its own library here: call the model yourself and pass its reply to `parseComputeAnswer`.

<details>
<summary><strong>Values and type mapping</strong></summary>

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

</details>

<details>
<summary><strong>Development & testing</strong></summary>

```bash
git clone --recurse-submodules https://github.com/jdogo-dev/jdogo-dart
cd jdogo-dart
dart test
```

</details>

## More from JDogo

This package is one part of JDogo. Around the same format:

- **MCP proxy, no code changes.** [`@jdogo/mcp-proxy`](https://github.com/jdogo-dev/jdogo-mcp-proxy) sits in front of any MCP server in Claude Code, Cursor or Codex: smaller tool results, big tables kept as handles the agent asks exact questions of, only the changes on later calls, exported files as handles (`lens`), and opt-in fresh answers in long sessions. Start with `npx -y @jdogo/mcp-proxy init --client codex` (or `claude`, `cursor`).
- **Exact answers.** The compute in this SDK is the same computation and check the proxy's `jdogo_ctx` and `lens` use: the model writes a query, JDogo computes it over every row and checks the result. See [grounded compute](https://jdogo.dev/docs/grounded-compute). Known issue in proxy 4.4.0: arithmetic between columns (`price * qty`) is done in floating point and can be off while the answer says checked; the fix is [in review](https://github.com/jdogo-dev/jdogo-mcp-proxy/pull/34).
- **Measured in long agent sessions.** With data that changed every turn, agents using the proxy's handles and refresh policy answered 316 of 432 questions correctly against 182 with raw JSON (Claude Haiku) and 90 of 96 against 76 (Codex); simulated workloads, limits on the [benchmarks page](https://jdogo.dev/benchmarks#lsTitle).
- **Try it** in the [playground](https://jdogo.dev/playground), or read the [docs](https://jdogo.dev/docs).

## License

[Apache-2.0](LICENSE)
