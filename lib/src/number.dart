/// Number spelling (spec 2.1 rule 5, spec 2.3 rule 1).
library;

/// The shortest decimal digits that read back as |x|, and n with |x| = 0.d1d2... × 10^n. x must be
/// finite and not zero.
(String, int) shortestDigits(double x) {
  final s = x.abs().toStringAsExponential(); // d.ddde±N, shortest digits
  final e = s.indexOf('e');
  return (s.substring(0, e).replaceFirst('.', ''), int.parse(s.substring(e + 1)) + 1);
}

/// A finite double as ECMAScript's Number.prototype.toString spells it: a plain decimal when
/// 1e-7 <= |x| < 1e21, otherwise d.ddde+N / d.ddde-N (spec 2.3 rule 1.3).
String esNumber(double x) {
  if (x == 0) return '0';
  final (ds, n) = shortestDigits(x);
  final k = ds.length;
  final sign = x < 0 ? '-' : '';
  if (k <= n && n <= 21) return '$sign$ds${'0' * (n - k)}';
  if (0 < n && n <= 21) return '$sign${ds.substring(0, n)}.${ds.substring(n)}';
  if (-6 < n && n <= 0) return '${sign}0.${'0' * -n}$ds';
  final e = n - 1;
  final mantissa = k > 1 ? '${ds[0]}.${ds.substring(1)}' : ds;
  return '$sign${mantissa}e${e >= 0 ? '+' : '-'}${e.abs()}';
}

/// A double as Java's Double.toString spells it: a plain decimal with at least one fraction digit when
/// 1e-3 <= |x| < 1e7, otherwise `d.dddE<exp>`. The readable encoder writes doubles this way.
String javaDouble(double x) {
  if (!x.isFinite) return 'null';
  if (x == 0) return x.isNegative ? '-0.0' : '0.0';
  var (ds, n) = shortestDigits(x);
  ds = ds.replaceFirst(RegExp(r'0+$'), '');
  if (ds.isEmpty) ds = '0';
  final sign = x < 0 ? '-' : '';
  final a = x.abs();
  if (a >= 1e-3 && a < 1e7) {
    if (n <= 0) return '${sign}0.${'0' * -n}$ds';
    if (n >= ds.length) return '$sign$ds${'0' * (n - ds.length)}.0';
    return '$sign${ds.substring(0, n)}.${ds.substring(n)}';
  }
  final frac = ds.length > 1 ? ds.substring(1) : '0';
  return '$sign${ds[0]}.${frac}E${n - 1}';
}

/// A double with no fraction and magnitude below 10^15, which writers spell as an integer (spec 2.3
/// rule 1.1).
bool wholeUnder1e15(double x) => x.isFinite && x == x.truncateToDouble() && x.abs() < 1e15;

/// Writes '0.5' as '.5' and '-0.5' as '-.5' (spec 2.1 rule 5.6).
String dropLeadingZero(String s) {
  if (s.startsWith('0.')) return s.substring(1);
  if (s.startsWith('-0.')) return '-${s.substring(2)}';
  return s;
}

/// A double in a compact document: NaN and infinities as null (spec 2.1 rule 5.4), whole numbers
/// below 10^15 as integers with -0 as 0, anything else in ECMAScript spelling without the leading zero.
String compactDouble(double x) {
  if (!x.isFinite) return 'null';
  if (wholeUnder1e15(x)) return x.toInt().toString();
  return dropLeadingZero(esNumber(x));
}
