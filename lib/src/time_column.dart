/// Time columns (spec 2.2, '+t' and '+t3'): canonical UTC timestamps stored as differences in seconds
/// or milliseconds. Integer calendar arithmetic (proleptic Gregorian, UTC), identical in every SDK, so a
/// timestamp always comes back as the exact same string. DateTime is not used: it accepts and
/// normalizes too much.
library;

const unitSeconds = 0; // '+t':  YYYY-MM-DDTHH:MM:SSZ
const unitMillis = 3; // '+t3': YYYY-MM-DDTHH:MM:SS.sssZ

final _timestamp = RegExp(r'^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]{3}))?Z$');
const _daysInMonth = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];

int _floorDiv(int a, int b) => a ~/ b - (a.remainder(b) != 0 && (a < 0) != (b < 0) ? 1 : 0);

int _daysFromCivil(int y, int m, int d) {
  y -= m <= 2 ? 1 : 0;
  final era = _floorDiv(y, 400);
  final yoe = y - era * 400;
  final doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) ~/ 5 + d - 1;
  final doe = yoe * 365 + yoe ~/ 4 - yoe ~/ 100 + doy;
  return era * 146097 + doe - 719468;
}

(int, int, int) _civilFromDays(int z) {
  z += 719468;
  final era = _floorDiv(z, 146097);
  final doe = z - era * 146097;
  final yoe = (doe - doe ~/ 1460 + doe ~/ 36524 - doe ~/ 146096) ~/ 365;
  final doy = doe - (365 * yoe + yoe ~/ 4 - yoe ~/ 100);
  final mp = (5 * doy + 2) ~/ 153;
  final d = doy - (153 * mp + 2) ~/ 5 + 1;
  final m = mp < 10 ? mp + 3 : mp - 9;
  return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d);
}

final _minSeconds = _daysFromCivil(1, 1, 1) * 86400;
final _maxSeconds = _daysFromCivil(9999, 12, 31) * 86400 + 86399;

/// (unit, value) for a canonical UTC timestamp: seconds since 1970 for 'YYYY-MM-DDTHH:MM:SSZ' (unit 0)
/// or milliseconds for 'YYYY-MM-DDTHH:MM:SS.sssZ' (unit 3); null for anything else, including dates
/// that do not exist, leap seconds and the year 0000.
(int, int)? parseTimestamp(String s) {
  final m = _timestamp.firstMatch(s);
  if (m == null) return null;
  final [y, mo, d, h, mi, sec] = [for (var i = 1; i <= 6; i++) int.parse(m[i]!)];
  if (y < 1 || mo < 1 || mo > 12 || h > 23 || mi > 59 || sec > 59) return null;
  final leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0);
  final dim = mo == 2 && leap ? 29 : _daysInMonth[mo - 1];
  if (d < 1 || d > dim) return null;
  final seconds = _daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + sec;
  return m[7] == null ? (unitSeconds, seconds) : (unitMillis, seconds * 1000 + int.parse(m[7]!));
}

/// The canonical string for a '+t' (unit 0) or '+t3' (unit 3) value; null outside the years 0001-9999.
String? formatTimestamp(int unit, int value) {
  final seconds = unit == unitSeconds ? value : _floorDiv(value, 1000);
  final millis = unit == unitSeconds ? 0 : value - seconds * 1000;
  if (seconds < _minSeconds || seconds > _maxSeconds) return null;
  final days = _floorDiv(seconds, 86400);
  final rem = seconds - days * 86400;
  final (y, mo, d) = _civilFromDays(days);
  String pad(int n, int w) => n.toString().padLeft(w, '0');
  final out =
      '${pad(y, 4)}-${pad(mo, 2)}-${pad(d, 2)}T${pad(rem ~/ 3600, 2)}:${pad(rem ~/ 60 % 60, 2)}:${pad(rem % 60, 2)}';
  return unit == unitMillis ? '$out.${pad(millis, 3)}Z' : '${out}Z';
}

/// The unit when every value is a canonical timestamp of the same precision, else null.
int? timeColumn(List<Object?> vals) {
  int? unit;
  for (final v in vals) {
    if (v is! String) return null;
    final t = parseTimestamp(v);
    if (t == null || (unit != null && t.$1 != unit)) return null;
    unit = t.$1;
  }
  return unit;
}
