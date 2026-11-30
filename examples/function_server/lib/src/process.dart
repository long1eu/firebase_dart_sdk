import 'dart:async';
import 'dart:io';

import 'log.dart';

bool _started = false;

/// Tells [guardProcess] that the server listens: an error outside every request is logged (its type
/// only) from now on, and ends the process before.
void serverStarted() => _started = true;

/// The error zone of [guardProcess].
Zone? get guardedZone => _guarded;
Zone? _guarded;

/// Runs [boot], around everything else in `main`, which must be this one expression: what was made before
/// is outside. If it ever ends, the process ends with 70.
void guardProcess(Future<void> Function() boot) {
  // One error zone for the whole process.
  runZonedGuarded(
    () async {
      _guarded = Zone.current.errorZone;
      try {
        await boot();
      } finally {
        exit(70); // around runFunctions
      }
    },
    (Object e, _) {
      logError('uncaught', e);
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
