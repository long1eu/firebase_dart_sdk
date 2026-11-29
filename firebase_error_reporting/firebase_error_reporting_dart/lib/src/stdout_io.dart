import 'dart:async';
import 'dart:io';

/// Whether the structured-log transport can run here: on the Dart VM, yes.
const bool structuredLogSupported = true;

/// Standard output, where a logging agent reads the lines.
StringSink standardOutput() => stdout;

/// Waits until [sink] handed what was written to the system, when it can tell (an [IOSink]); a sink that is
/// already closed or busy is left alone. At most [timeout].
Future<void> flushSink(StringSink sink, Duration timeout) async {
  if (sink is! IOSink) {
    return;
  }
  try {
    await sink.flush().timeout(timeout);
  } on Object {
    // A closed or busy sink: the line was written to it, which is all the transport can do.
  }
}
