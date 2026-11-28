import 'dart:async';

import 'package:meta/meta.dart';

/// The severity of a message given to an [AILogger].
enum AILogLevel {
  /// Details of normal operation. This version does not emit it.
  debug,

  /// Notable events of normal operation.
  info,

  /// Something went wrong and the client went on, such as a token provider that failed.
  warning,

  /// Something went wrong and an operation failed. This version does not emit it: a failed
  /// operation throws instead.
  error,
}

/// Receives the log messages of a `FirebaseAI` instance and its models and chats.
///
/// Pass one to the constructor; without it the client is silent. Messages never hold a token, the
/// API key, a request body, a prompt, a response text or a function argument.
typedef AILogger = void Function(AILogLevel level, String message);

/// Gives [message] to [logger] when there is one, and drops anything the logger throws, also an
/// [Error], and the error of a future it returns, so a broken logger never fails a call.
@internal
void safeLog(AILogger? logger, AILogLevel level, String message) {
  if (logger == null) {
    return;
  }
  try {
    final Object? result = logger(level, message) as Object?;
    if (result is Future<Object?>) {
      result.ignore();
    }
  } on Object {
    // A logger is the application's code; its failure must not change the outcome of the call.
    return;
  }
}
