import 'dart:async';
import 'dart:io';

import 'log.dart';

bool _started = false;

/// Tells [guardProcess] that the server listens: an error outside every request is logged (its type
/// only) from now on, and ends the process before.
void serverStarted() => _started = true;

/// The zone value that says that a zone is inside [guardProcess].
final Object guarded = Object();

/// Runs [boot], around everything else in `main`, which must be this one expression: what was made before
/// is outside. If it ever ends, the process ends with 70.
void guardProcess(Future<void> Function() boot) {
  // One error zone for the whole process.
  runZonedGuarded(
    () async {
      try {
        await boot();
      } finally {
        exit(70); // around runFunctions
      }
    },
    (Object e, _) {
      log(const Word('uncaught'), <String, Object>{'type': e.runtimeType});
      if (!_started) {
        exit(70);
      }
    },
    zoneValues: <Object?, Object?>{guarded: true},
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
