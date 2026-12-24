# Changelog

## 3.1.1 (2026-12-25)

All 11 JDogo SDKs are released together as 3.1.1, on jdogo-spec `471a217`. The only code change is in jdogo-js (TypeScript / JavaScript).

- No changes in this SDK; it is released so every SDK keeps one version.

## 3.1.0 (2026-12-24)

All 11 JDogo SDKs are released together as 3.1.0, on jdogo-spec `471a217` (218 shared compute cases).

- **Compute (`package:jdogo/compute.dart`):** the compute module of the Python, TypeScript and Java SDKs. `runCompute` evaluates a query expression (`count`, `count distinct`, `sum`, `avg`, `min`, `max`, `median`, group-by, `ratio`, `percent`, with `where` filters) over a list of records without running model text; `verifyResult` recomputes it with a separate, simpler evaluator (`passed`, `mismatch`, `not checked`); `generateSchemaCard`, `formatComputePrompt`, `formatRoutingPrompt`, `parseComputeAnswer`, `questionForCompute` and `isNeedRows` build the prompt and read the reply. Dart has no `ask()`, so compute is its own library.
- **Exact sums:** each value adds as the decimal it is written as, so 0.1 + 0.2 is 0.3 and whole totals past 2^53 keep every digit. The result is a number when one holds the total exactly, else its digits as a `String`. `avg` divides the exact total, `median` takes the midpoint without overflow, and Infinity or NaN in an aggregate is an error containing "out of range". `verifyResult` recounts whole sums exactly, so a rounded total is a `mismatch`.
- **Group-by and `verifyResult` use exact totals:** `top` / `bottom` / `rank` group scores for `sum` and `avg` come from the exact total, so 1e14 + 0.001 - 1e14 ranks as 0.001 (it ranked as 0), and only equal scores tie (no 1e-9 tolerance). `verifyResult` recounts decimal sums as written with its own helper and takes `avg` from the exact total, so a correct `avg` of 0.001 / 3 is no longer a `mismatch`.
- **Full-data compute prompt:** `formatComputePrompt(question, data, view: ComputeView.full)` builds the compute prompt with the data itself, as readable JDogo with its row count and the instruction that explains it (rows numbered from 20 rows), instead of the schema card (`ComputeView.schema`, the default). The text is byte for byte the `full` view of Python's `format_compute_prompt` and of TypeScript's and Java's `formatComputePrompt`; tests compare it with 19 prompts written by Python.
- Tests run all 218 shared compute vectors and the compute instructions of spec commit `471a217` (`spec` submodule bumped).

## 3.0.2 (2026-12-08)

Spec 2.3.2. No output changes: every document is written with the same bytes as 3.0.1.

- No code changes.
- Tests run the shared vectors of spec commit `89e5317` (6 new API cases).

## 3.0.1 (2026-12-06)

Spec 2.3.2. No output changes for any value that encoded in 3.0.0.

- **Security: expansion limit (spec 2.3.2 section 8).** Column constants, dictionary entries, prefixes, suffixes and `^` cells let a short document stand for far more data: 0.3 MB could read as 10 GB, and each repeated list or map was copied. `decode` now counts what these copy and throws `JDogoLimitException` past 50,000,000 characters (`maxExpansion`, `defaultMaxExpansion`).
- **`JDogoException`:** one type for every reader error; `JDogoFormatException` and `JDogoLimitException` implement it, so `on JDogoException` catches both.
- **`DateTime` encodes as ISO 8601** (`toIso8601String()`); it threw `ArgumentError` before.
## 3.0.0 (2026-12-05)

The 3.0 names, the same in every JDogo SDK. The format does not change: the bytes are those of 2.4.0 (spec 2.3.1).

- **`encode` takes a mode:** `encode(v, mode: Mode.readable)`, `encode(v, mode: Mode.typed)`; `Mode.compact` is the default. `timeDeltas` with another mode throws an `ArgumentError`.
- **`decode` reads everything** (typed JDogo, documents, any JSON, and JDogo 1.x when the text carries a 1.x marker), as `read` did and as `decode` does in every SDK. In 2.x it read documents and JSON only.
- **`documentOnly: true`** keeps 2.x `decode`: documents and JSON only; typed and 1.x text throw `JDogoFormatException`.
- **Deprecated until 3.1:** `read` (now `decode`) and `encodeTyped` (`encode` with `Mode.typed`). `encodeReadable` stays for its `question` and `denseRows` options.
- Tests run the shared 3.0 API vectors (`spec/fixtures/api_vectors.json`, 56 cases).

## 2.4.0 (2026-12-05)

First release, in step with JDogo 2.4.0 for Python and TypeScript and 2.4.1 for Java.

- The codec for JDogo spec 2.3.1: `encode` (compact, with `timeDeltas` for spec 2.2 time columns), `encodeReadable`, `encodeTyped`, `encodeValue`, `decode` and `read` (typed JDogo and the JDogo 1.x reader as the spec requires).
- Passes every codec vector in jdogo-spec byte for byte: `conformance_encode_vectors` (206 values, 251 readable variants), `conformance_tests`, `conformance_wire_vectors`, `value_vectors`, `number_vectors`, `read_vectors`, `time_vectors` and the 63 shared reader edge cases in `read_edge_cases`.
- Spec 2.3.1 round trips, with Java, Python and TypeScript:
  - Record lines (`@:`) read a list or object followed by another field (`a=[1] b=2` failed), and write a fraction with its leading zero (`b=-0.25`; `-.25` read back as text).
  - The readable encoder quotes a prefix/suffix middle that starts with `~` or `^` (it read back as null or a ditto mark).
  - A top-level string that starts with U+FEFF or `!JDOGO/` is quoted (the BOM was dropped; `"!JDOGO/2 @mode TYPED"` read back as null).
  - Tests run the spec's `round_trip_vectors.json`.
