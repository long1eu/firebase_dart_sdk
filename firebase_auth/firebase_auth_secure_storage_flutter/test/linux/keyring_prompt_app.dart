// The app of keyring_prompt_test.sh, copied there as lib/main.dart of a new
// Flutter Linux app: one write of a session through SecureAuthStorage (so
// through the keyring gate, then the plugin), a read back, and a timer that
// prints every second to show the app is not frozen while a keyring prompt
// is open. It prints lines the script reads:
//
//   [<seconds>] tick <n>
//   [<seconds>] result=stored
//   [<seconds>] read=<value>
//   [<seconds>] result=error code=<code> unavailable=<true|false>
//   [<seconds>] ticks=<n>
//
// Environment: GATE_TIMEOUT (seconds, default the package's 60), VALUE (what
// to write, default a new value), LINGER (seconds to stay after the result,
// default 0), READ_ONLY=1 (read and print, no write).

import 'dart:async';
import 'dart:io';

import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const Center(
      child: Text('keyring prompt check', textDirection: TextDirection.ltr),
    ),
  );
  final Stopwatch clock = Stopwatch()..start();
  void log(String line) => stdout.writeln(
    '[${(clock.elapsedMilliseconds / 1000).toStringAsFixed(1)}] $line',
  );
  int ticks = 0;
  Timer.periodic(const Duration(seconds: 1), (_) => log('tick ${++ticks}'));

  final Map<String, String> env = Platform.environment;
  final int? timeout = int.tryParse(env['GATE_TIMEOUT'] ?? '');
  if (timeout != null) {
    // ignore: invalid_use_of_visible_for_testing_member
    SecureAuthStorage.keyringGateTimeout = Duration(seconds: timeout);
  }
  final SecureAuthStorage storage = SecureAuthStorage(
    namespace: 'keyring-prompt-check',
  );
  final String value =
      env['VALUE'] ?? 'session-${DateTime.now().microsecondsSinceEpoch}';
  try {
    if (env['READ_ONLY'] != '1') {
      await storage.write('session', value);
      log('result=stored');
    }
    log('read=${await storage.read('session')}');
  } on SecureAuthStorageException catch (e) {
    log('result=error code=${e.code} unavailable=${e.isUnavailable}');
    log('error=$e');
  }
  await Future<void>.delayed(
    Duration(seconds: int.tryParse(env['LINGER'] ?? '') ?? 0),
  );
  log('ticks=$ticks');
  // exit() does not wait for stdout, which goes to a file.
  await stdout.flush();
  exit(0);
}
