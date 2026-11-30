import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A text of the program's own: an event, or a constant that goes into a line. A type of its own, so that
/// [log] cannot be handed to what wants a `void Function(String)`, whose texts may be a caller's.
final class Word {
  /// [text] must be a constant of the program, never anything of a request or of an error.
  const Word(this.text);

  /// What is written.
  final String text;
}

/// The most characters of one line. [maxLines] of them fit a pipe (64 KiB) that nobody reads.
const int lineCap = 160;

/// The most lines a process writes.
const int maxLines = 400;

/// The most lines a process writes in a minute.
const int maxLinesAMinute = 60;

/// How many lines [log] writes.
final class LogLimit {
  int _window = -1;
  int _lines = 0;
  int _total = 0;

  /// Counts a line in the minute [window], or refuses it.
  bool admit(int window) {
    if (window != _window) {
      _window = window;
      _lines = 0;
    }
    if (_total >= maxLines || _lines >= maxLinesAMinute) {
      return false;
    }
    _lines++;
    _total++;
    return true;
  }
}

final LogLimit _limit = LogLimit();
Future<bool> _last = Future<bool>.value(true);
final Stopwatch _clock = Stopwatch()..start();

/// One line of JSON on stdout: an event, and [Word]s, numbers, booleans, or the types of whatever else is
/// given (so of an error its type). Never a text of an error, a stack or anything of a request.
///
/// At most [maxLinesAMinute] lines a minute, so that a flood does not become a bill, and [maxLines] in all,
/// each at most [lineCap] long: a write to a stdout that nobody reads blocks the isolate once the pipe is
/// full. A stdout that is closed costs lines, never requests. It never throws, whatever it is given. The
/// future completes when the line is written, or with false when it was over a limit or could not be.
Future<bool> log(
  Word event, [
  Map<String, Object> more = const <String, Object>{},
]) {
  if (!_limit.admit(_clock.elapsed.inMinutes)) {
    return Future<bool>.value(false);
  }
  final String line = lineOf(event, more);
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

/// What [log] writes.
String lineOf(Word event, Map<String, Object> more) {
  String text(String s) => s.length > 60 ? s.substring(0, 60) : s;
  final String whole = jsonEncode(<String, Object>{
    'event': text(event.text),
    for (final MapEntry<String, Object>(:String key, :Object value)
        in more.entries)
      text(key): switch (value) {
        Word(text: final String t) => text(t),
        final bool b => b,
        final num n when n.isFinite => n,
        final Type t => text('$t'),
        _ => text('${value.runtimeType}'),
      },
  });
  return whole.length < lineCap && !_notAscii.hasMatch(whole)
      ? '$whole\n'
      : '${jsonEncode(<String, Object>{'event': text(event.text).replaceAll(_notAscii, '?'), 'cut': true})}\n';
}

final RegExp _notAscii = RegExp(r'[^\x20-\x7e]');
