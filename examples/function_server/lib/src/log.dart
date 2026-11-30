import 'dart:async';
import 'dart:convert';
import 'dart:io';

int _window = -1;
int _lines = 0;
int _total = 0;
bool _busy = false;
final Stopwatch _clock = Stopwatch()..start();

/// One line of JSON on stdout: an event and constants, numbers or type names. Never a text of an
/// error, a stack or anything of a request.
///
/// At most 60 lines a minute, so that a flood does not become a bill, and 400 in all: a write to a
/// stdout that nobody reads blocks the isolate once the pipe (64 KiB) is full, and these fit. A
/// stdout that is closed costs lines, never requests. The future
/// completes when the line is written, or with false when it was dropped or could not be.
Future<bool> log(
  String event, [
  Map<String, Object> more = const <String, Object>{},
]) async {
  final int window = _clock.elapsed.inMinutes;
  if (window != _window) {
    _window = window;
    _lines = 0;
  }
  if (_busy || _total >= 400 || _lines++ >= 60) {
    return false;
  }
  _busy = true;
  _total++;
  try {
    stdout.done.ignore();
    stdout.writeln(jsonEncode(<String, Object>{'event': event, ...more}));
    await stdout.flush();
    _busy = false;
    return true;
  } on Object {
    return false; // and busy for ever: stdout is gone
  }
}
