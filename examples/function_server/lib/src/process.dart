import 'dart:async';
import 'dart:io';

import 'log.dart';

bool _started = false;

/// Tells [guardProcess] that the server listens: an error outside every request is logged (its type
/// only) from now on, and ends the process before.
void serverStarted() => _started = true;

/// Runs [boot], around everything else in `main`. If it ever ends, the process ends with 70.
void guardProcess(Future<void> Function() boot) {
  runZonedGuarded(
    () async {
      try {
        await boot();
      } finally {
        exit(70); // around runFunctions
      }
    },
    (Object e, _) {
      log('uncaught', <String, Object>{'type': '${e.runtimeType}'});
      if (!_started) {
        exit(70);
      }
    },
  );
}

/// Runs [serve], around everything in the callback of `runFunctions`. If it ever ends, the process
/// ends with 70: a callback that returned would let the runtime serve the port without our limits.
Future<Never> neverReturn(Future<void> Function() serve) async {
  try {
    await serve();
  } finally {
    exit(70); // in the callback
  }
}
