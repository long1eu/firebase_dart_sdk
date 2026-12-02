@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'store_contract.dart';

/// A locked collection of a real gnome-keyring, in a session bus and a
/// keyring of their own (a temporary HOME and XDG_RUNTIME_DIR), so nothing
/// of the user's or of the other tests is locked. Needs dbus-run-session,
/// gnome-keyring-daemon and gdbus (libglib2.0-bin).
void main() {
  test(
    'a locked collection reads and deletes as locked, and keeps the item',
    skip: integrationSkip(),
    () async {
      final Directory home = await Directory.systemTemp.createTemp('sfs_home');
      final Directory runtime = await Directory.systemTemp.createTemp(
        'sfs_run',
      );
      addTearDown(() async {
        await home.delete(recursive: true);
        await runtime.delete(recursive: true);
      });
      await Process.run('chmod', <String>['700', runtime.path]);
      final Map<String, String> environment = <String, String>{
        'HOME': home.path,
        'XDG_RUNTIME_DIR': runtime.path,
        'DART': Platform.resolvedExecutable,
        'PUB_CACHE':
            Platform.environment['PUB_CACHE'] ??
            '${Platform.environment['HOME']}/.pub-cache',
      };

      Future<String> session(String mode, {required bool unlock}) async {
        final String start = unlock
            ? 'printf "test\\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null'
            : 'gnome-keyring-daemon --start --components=secrets >/dev/null';
        final ProcessResult
        result = await Process.run('dbus-run-session', <String>[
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

      final String locked = await session('lock', unlock: true);
      expect(locked, contains('before=value'));
      expect(locked, contains('read=locked'));
      expect(locked, contains('probe=locked'));
      expect(locked, contains('write=locked'));
      expect(locked, contains('delete=locked'));

      // A run that does not unlock the keyring sees it locked too.
      final String stillLocked = await session('check', unlock: false);
      expect(stillLocked, contains('after=locked'));

      // Unlocked again, the item is still there.
      final String unlocked = await session('check', unlock: true);
      expect(unlocked, contains('after=value'));
    },
  );
}
