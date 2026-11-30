import 'dart:async';
import 'dart:io';

import 'log.dart';

bool _started = false;

/// Tells [guardProcess] that the server listens: an error outside every request is logged (its type
/// only) from now on, and ends the process before.
void serverStarted() => _started = true;

/// The zone value that gets the errors of a zone that nobody catches, as a `void Function(Object)`.
final Object strayError = Object();

/// Runs [boot], around everything else in `main`. If it ever ends, the process ends with 70.
void guardProcess(Future<void> Function() boot) {
  void ofProcess(Object e) {
    log('uncaught', <String, Object>{'type': '${e.runtimeType}'});
    if (!_started) {
      exit(70);
    }
  }

  // One error zone for the whole process. Where an error came from is told by the zone's values.
  Zone.current
      .fork(
        specification: ZoneSpecification(
          handleUncaughtError: (_, _, Zone from, Object e, _) =>
              (from[strayError]! as void Function(Object))(e),
        ),
        zoneValues: <Object?, Object?>{strayError: ofProcess},
      )
      .runGuarded(() async {
        try {
          await boot();
        } finally {
          exit(70); // around runFunctions
        }
      });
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
