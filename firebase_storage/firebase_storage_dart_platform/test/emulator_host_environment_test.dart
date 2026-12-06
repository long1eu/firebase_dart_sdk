// FIREBASE_STORAGE_EMULATOR_HOST is the default emulator of every instance, and is read by the one
// emulator host rule when the client is created. An environment variable cannot be set in this
// process, so support/refused_environment_child.dart runs in a `flutter test` of its own.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _child = 'test/support/refused_environment_child.dart';

Future<ProcessResult> _run(String value) {
  final String root = Platform.environment['FLUTTER_ROOT']!;
  return Process.run(
    '$root/bin/flutter${Platform.isWindows ? '.bat' : ''}',
    // The expanded reporter, also on CI, where GITHUB_ACTIONS would pick the github one.
    <String>['test', '--no-pub', '--reporter', 'expanded', _child],
    environment: <String, String>{'FIREBASE_STORAGE_EMULATOR_HOST': value},
  );
}

void main() {
  for (final String value in <String>[
    'firebasestorage.googleapis.com:443',
    'firebasestorage%2egoogleapis%2ecom:443',
    'firebase_emulators:9199',
    'user:secret@localhost:9199',
  ]) {
    test(
      '$value is refused when the client is made, and nothing is sent',
      () async {
        final ProcessResult result = await _run(value);
        expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }

  test(
    'the child reads the variable: it fails for an accepted value',
    () async {
      final ProcessResult result = await _run('127.0.0.1:9199');
      expect(result.exitCode, isNot(0));
      expect('${result.stdout}', contains('Some tests failed'));
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
