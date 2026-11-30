import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The most characters of one line.
const int lineCap = 160;

/// How many lines are written: so many a minute, and so many in all.
final class LineLimit {
  /// [aMinute] lines a minute, and [inAll].
  LineLimit(this.aMinute, this.inAll);

  /// The most in a minute.
  final int aMinute;

  /// The most of the process.
  final int inAll;
  int _window = -1;
  int _lines = 0;
  int _total = 0;

  /// Counts a line in the minute [window], or refuses it.
  bool admit(int window) {
    if (window != _window) {
      _window = window;
      _lines = 0;
    }
    if (_total >= inAll || _lines >= aMinute) {
      return false;
    }
    _lines++;
    _total++;
    return true;
  }
}

// What a write to a stdout that nobody reads can fill is a pipe of 64 KiB: it blocks the isolate after
// that. All lines of these three fit. They are apart, so that none starves another.

/// Of a function's own [Log].
final LineLimit functionLines = LineLimit(40, 200);

/// What the server counts: errors of requests.
final LineLimit countedLines = LineLimit(20, 160);

/// The beginning and the end of the process.
final LineLimit lifeLines = LineLimit(40, 40);

final Stopwatch _clock = Stopwatch()..start();
Future<bool> _last = Future<bool>.value(true);

/// Writes [line] on stdout, after the ones before it.
Future<bool> _write(LineLimit limit, String line) {
  if (!limit.admit(_clock.elapsed.inMinutes)) {
    return Future<bool>.value(false);
  }
  // One after the other: stdout throws on a write while another is flushed.
  return _last = _last.then((bool works) async {
    if (!works) {
      return false; // stdout is gone, and stays so
    }
    try {
      stdout.done.ignore();
      stdout.write(line);
      await stdout.flush();
      return true;
    } on Object {
      return false;
    }
  });
}

String _cut(String s) => s.length > 60 ? s.substring(0, 60) : s;
final RegExp _notAscii = RegExp(r'[^\x20-\x7e]');

/// [event] and [more] as a line: numbers, booleans, texts of [words], and the types of whatever else is
/// given (so of an error its type).
String lineOf(String event, Map<String, Object> more, Set<String> words) {
  String word(String s) => words.contains(s) ? s : 'other';
  final String whole = jsonEncode(<String, Object>{
    'event': word(event),
    for (final MapEntry<String, Object>(:String key, :Object value)
        in more.entries)
      word(key): switch (value) {
        final String s => words.contains(s) ? s : 'String',
        final bool b => b,
        final num n when n.isFinite => n,
        final Type t => _cut('$t'),
        _ => _cut('${value.runtimeType}'),
      },
  });
  return whole.length < lineCap && !_notAscii.hasMatch(whole)
      ? '$whole\n'
      : '${jsonEncode(<String, Object>{'event': word(event), 'cut': true})}\n';
}

/// Things that happen often, as one line a minute each: the first at once, the others as a number.
final class Counts {
  /// Written within [_limit].
  Counts(this._limit);

  final LineLimit _limit;
  final Map<String, int> _more = <String, int>{};

  /// Counts what [line] tells, with the number in the place of its argument.
  void add(String key, String Function(int n) line) {
    final int? more = _more[key];
    if (more != null) {
      _more[key] = more + 1;
      return;
    }
    _more[key] = 0;
    unawaited(_write(_limit, line(1)));
    _lines[key] = line;
    Timer(const Duration(minutes: 1), () => _turn(key));
  }

  final Map<String, String Function(int)> _lines =
      <String, String Function(int)>{};

  void _turn(String key) {
    final int more = _more[key]!;
    if (more == 0) {
      _more.remove(key);
      _lines.remove(key);
      return;
    }
    _more[key] = 0;
    unawaited(_write(_limit, _lines[key]!(more)));
    Timer(const Duration(minutes: 1), () => _turn(key));
  }

  /// How many kinds are counted now.
  int get kinds => _more.length;

  /// Writes what was counted and not told.
  void flush() {
    for (final String key in _more.keys.toList()) {
      if (_more[key]! > 0) {
        unawaited(_write(_limit, _lines[key]!(_more[key]!)));
        _more[key] = 0;
      }
    }
  }
}

final Counts _functionCounts = Counts(functionLines);
final Counts _serverCounts = Counts(countedLines);

/// The log of a function: lines of JSON on stdout. It knows the [words] it may write, all of them: whatever
/// else it is given, a text of a request or of an error, is not written. So it may be handed to what
/// wants a `void Function(String)`, as [Log.count] is: what is no word counts as `other`.
///
/// A stdout that is closed costs lines, never requests. Nothing of it throws.
final class Log {
  /// May write [words], at most 100, each of letters, digits, `_`, `-`, `.` and at most 60 of them. They are
  /// constants of the program. Throws an [ArgumentError] otherwise.
  Log(Set<String> words)
    : words = Set<String>.unmodifiable(<String>{...words, 'other', 'n'}) {
    if (words.length > 100 ||
        !words.every(RegExp(r'^[A-Za-z0-9_.-]{1,60}$').hasMatch)) {
      throw ArgumentError('words');
    }
  }

  /// What may be written.
  final Set<String> words;

  /// One line, at most 40 a minute and 200 in all. For what happens once or rarely: what a caller can
  /// cause is for [count]. The future completes when the line is written, or with false when it was
  /// over a limit or could not be.
  Future<bool> line(
    String event, [
    Map<String, Object> more = const <String, Object>{},
  ]) => _write(functionLines, lineOf(event, more, words));

  /// What happens for a request: the first at once, the others as a number, one line a minute.
  void count(String event) {
    final String word = words.contains(event) ? event : 'other';
    _functionCounts.add(
      word,
      (int n) => lineOf(word, <String, Object>{'n': n}, words),
    );
  }
}

const Set<String> _serverWords = <String>{
  'listening', 'exit', 'stuck', 'request', 'uncaught', 'callback', //
  'mustEnd', 'answer', 'server', 'build', 'dart', 'active', 'type', 'n',
};

/// The beginning and the end of the process. Its texts are the server's own.
Future<bool> logLife(
  String event, [
  Map<String, Object> more = const <String, Object>{},
]) => _write(
  lifeLines,
  lineOf(event, more, <String>{
    ..._serverWords,
    ...more.values.whereType<String>(),
  }),
);

/// An error of the server's side of a request, by its type only.
void logError(String event, Object error) {
  String type;
  try {
    type = _cut('${error.runtimeType}');
  } on Object {
    type = 'other'; // a getter of its own that throws
  }
  final bool many = _serverCounts.kinds >= 40;
  final String shown = many ? 'other' : type;
  _serverCounts.add(
    '$event $shown',
    (int n) => lineOf(
      event,
      <String, Object>{'type': shown, 'n': n},
      <String>{..._serverWords, shown},
    ),
  );
}

/// Writes what was counted: the process ends.
void flushCounts() {
  _functionCounts.flush();
  _serverCounts.flush();
}
