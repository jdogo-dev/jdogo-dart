/// JDogo compute: a model answers a question about a table with a small query expression
/// (`count where status = "SHIPPED"`, `sum(amount)`, `top group by team with sum(points)`), and this library
/// evaluates it over the data, exactly and without running model text. The same grammar, results, schema card
/// and answer parsing as the Python, TypeScript and Java SDKs, checked against the shared spec vectors.
///
/// ```dart
/// import 'package:jdogo/compute.dart';
///
/// final rows = [
///   {'status': 'SHIPPED', 'amount': 0.1},
///   {'status': 'SHIPPED', 'amount': 0.2},
///   {'status': 'NEW', 'amount': 5},
/// ];
/// final prompt = formatComputePrompt('Total shipped amount?', rows); // send this to a model
/// final expr = parseComputeAnswer('sum(amount) where status = "SHIPPED"')!; // its reply
/// final result = runCompute(expr, rows); // result.value == 0.3, exactly
/// verifyResult(expr, rows, result.value); // 'passed'
/// ```
///
/// Sums are exact: each value adds as the decimal it is written as, so 0.1 + 0.2 is 0.3 and whole totals past
/// 2^53 keep every digit. A total no number holds exactly comes back as its digits in a String.
library;

export 'src/compute.dart'
    show
        ComputeParseException,
        ComputeResult,
        ComputeView,
        computeInstruction,
        computeRoutingInstruction,
        exactSum,
        findIdColumn,
        formatComputePrompt,
        formatRoutingPrompt,
        generateSchemaCard,
        isGroupByQuery,
        isNeedRows,
        isValidExpression,
        maxDatasetRows,
        parseComputeAnswer,
        questionForCompute,
        rowRefsCap,
        runCompute,
        verifyResult;
