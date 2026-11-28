// Ported from FlutterFire firebase_data_connect 0.4.2 (commit 6a80b1b),
// lib/src/timestamp.dart. Apache License 2.0; see NOTICE.
//
// Departure from FlutterFire (for the §6 table of docs/data_connect_decisions.md): toJson pads the
// nanoseconds on the left (FlutterFire pads on the right, so 12 ms is written as 120 ms), and
// fromJson floors the seconds of a time before the epoch (FlutterFire truncates toward zero, so
// 1969-12-31T23:59:59.5Z reads as second 0). Both silently changed a value that generated code
// reads and writes back.

final RegExp _timestampPattern = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{0,9})?(Z|[+-]\d{2}:\d{2})$',
);

/// A point in time with nanoseconds: the GraphQL `Timestamp` type.
class Timestamp {
  /// A timestamp of [nanoseconds] within the second plus [seconds] since the epoch (FlutterFire's
  /// argument order).
  Timestamp(this.nanoseconds, this.seconds);

  /// Parses an RFC 3339 timestamp such as `2024-01-02T03:04:05.123456789Z`.
  ///
  /// Throws an [Exception] for any other text.
  Timestamp.fromJson(String date) {
    if (!_timestampPattern.hasMatch(date)) {
      throw Exception('Invalid Date provided!');
    }
    final int milliseconds = DateTime.parse(date).millisecondsSinceEpoch;
    seconds = (milliseconds - milliseconds % 1000) ~/ 1000;
    final int dot = date.indexOf('.');
    if (dot < 0) {
      return;
    }
    final StringBuffer digits = StringBuffer();
    for (int i = dot + 1; i < date.length; i++) {
      if (int.tryParse(date[i]) == null) {
        break;
      }
      digits.write(date[i]);
    }
    if (digits.isNotEmpty) {
      // The fraction's digits are the leading digits of the nanoseconds.
      nanoseconds = int.parse(digits.toString().padRight(9, '0'));
    }
  }

  /// The pattern [Timestamp.fromJson] accepts (FlutterFire's public field).
  final RegExp regex = _timestampPattern;

  /// The nanoseconds within the second.
  int nanoseconds = 0;

  /// The seconds since the epoch.
  int seconds = 0;

  /// The timestamp in UTC, as RFC 3339 text, with nine fraction digits when [nanoseconds] is not
  /// zero.
  String toJson() {
    final String secondsText = DateTime.fromMillisecondsSinceEpoch(
      seconds * 1000,
      isUtc: true,
    ).toIso8601String();
    if (nanoseconds == 0) {
      return secondsText;
    }
    final String nanosText = nanoseconds.toString().padLeft(9, '0');
    return '${secondsText.substring(0, 19)}.${nanosText}Z';
  }

  /// The timestamp as a [DateTime] (microsecond precision).
  DateTime toDateTime() => DateTime.parse(toJson());
}
