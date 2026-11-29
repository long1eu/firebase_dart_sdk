import 'dart:async';
import 'dart:io';

/// Whether the structured-log transport can run here: on the Dart VM, yes.
const bool structuredLogSupported = true;

/// Standard output, where a logging agent reads the lines.
StringSink standardOutput() => stdout;

/// Waits until [sink] handed what was written to the system, and returns the error of that if it failed.
///
/// `stdout` and `stderr` ([Stdout]) are not flushed: their writes are synchronous, and while a flush is pending
/// the program's own `stdout.writeln` throws ("StreamSink is bound to a stream"). Other [IOSink]s are flushed,
/// for at most [timeout]; a flush still pending then counts as done, since the line is in the sink's buffer.
Future<Object?> flushSink(StringSink sink, Duration timeout) async {
  if (sink is Stdout || sink is! IOSink) {
    return null;
  }
  try {
    await sink.flush().timeout(timeout);
    return null;
  } on TimeoutException {
    return null;
  } on Object catch (error) {
    // A broken pipe, a closed file: the line did not get out.
    return error;
  }
}
