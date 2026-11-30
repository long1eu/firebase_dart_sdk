@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'store_contract.dart';

/// Locked collections of a real gnome-keyring, in session buses and
/// keyrings of their own (a temporary HOME and XDG_RUNTIME_DIR for each
/// test), so nothing of the user's or of the other tests is locked. Needs
/// dbus-run-session, gnome-keyring-daemon and gdbus (libglib2.0-bin).
void main() {
  late Map<String, String> environment;

  setUp(() async {
    final Directory home = await Directory.systemTemp.createTemp('sfs_home');
    final Directory runtime = await Directory.systemTemp.createTemp('sfs_run');
    addTearDown(() async {
      await home.delete(recursive: true);
      await runtime.delete(recursive: true);
    });
    await Process.run('chmod', <String>['700', runtime.path]);
    environment = <String, String>{
      'HOME': home.path,
      'XDG_RUNTIME_DIR': runtime.path,
      'DART': Platform.resolvedExecutable,
      'PUB_CACHE':
          Platform.environment['PUB_CACHE'] ??
          '${Platform.environment['HOME']}/.pub-cache',
    };
  });

  /// Runs linux_locked.dart [mode] in a new session bus, with the login
  /// keyring unlocked by its password when [unlock], else left locked.
  Future<String> session(String mode, {required bool unlock}) async {
    final String start = unlock
        ? 'printf "test\\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null'
        : 'gnome-keyring-daemon --start --components=secrets >/dev/null';
    final ProcessResult result = await Process.run('dbus-run-session', <String>[
      '--',
      'sh',
      '-c',
      '$start && timeout 120 "\$DART" run test/integration/linux_locked.dart $mode',
    ], environment: environment).timeout(const Duration(minutes: 3));
    printOnFailure('$mode: ${result.stdout}\n${result.stderr}');
    expect(result.exitCode, 0);
    print('$mode: ${result.stdout}');
    return '${result.stdout}';
  }

  test(
    'a locked collection reads as locked, not as no secret, and keeps the item',
    skip: integrationSkip(),
    () async {
      final String locked = await session('lock', unlock: true);
      expect(locked, contains('before=value'));
      expect(locked, contains('lock=0 '));
      expect(locked, contains('read=locked'));
      expect(locked, contains('probe=locked'));
      expect(locked, contains('write=locked'));

      // A run that does not unlock the keyring sees it locked too. Its
      // search= line logs whether gnome-keyring still finds the item by its
      // attributes in a keyring loaded locked from disk.
      final String stillLocked = await session('check', unlock: false);
      expect(stillLocked, contains('after=locked'));
      // gnome-keyring finds the item by its attributes there: the read says
      // so, not only that the default collection is locked.
      expect(
        stillLocked,
        contains('a matching item is in a locked collection'),
      );

      // Unlocked again, the item is still there.
      final String unlocked = await session('check', unlock: true);
      expect(unlocked, contains('after=value'));
    },
  );

  test(
    'an item locked in a collection that is not the default reads as locked',
    skip: integrationSkip(),
    () async {
      final String output = await session('nondefault', unlock: true);
      expect(output, contains('before=value'));
      expect(output, contains('alias=0 '));
      expect(output, contains('lock=0 '));
      expect(output, contains('read=locked'));
    },
  );
}
