@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'store_contract.dart';

/// What a delete must do while the item is in a locked collection of a real
/// gnome-keyring: throw (locked), leave the item there, and delete it once
/// the collection is unlocked.
///
/// `secret_password_clear_sync` returns FALSE and no error for a locked item,
/// the same as for an item that does not exist, and TRUE when it deleted one
/// copy and skipped a locked one: its result alone does not tell. A search
/// (`SearchItems`) lists the locked items, also of a keyring loaded from
/// disk.
///
/// Like linux_locked_test.dart, each test has session buses and a keyring of
/// its own. Needs dbus-run-session, gnome-keyring-daemon and gdbus
/// (libglib2.0-bin).
void main() {
  group('delete of an item in a locked collection', skip: integrationSkip(), () {
    late Directory home;
    late Directory runtime;

    setUp(() async {
      home = await Directory.systemTemp.createTemp('sfs_home');
      runtime = await Directory.systemTemp.createTemp('sfs_run');
      addTearDown(() async {
        await home.delete(recursive: true);
        await runtime.delete(recursive: true);
      });
      await Process.run('chmod', <String>['700', runtime.path]);
    });

    /// Runs [steps] of linux_locked_delete.dart in a session bus of its own.
    Future<List<String>> session(
      List<String> steps, {
      required bool unlock,
    }) async {
      final String start = unlock
          ? 'printf "test\\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null'
          : 'gnome-keyring-daemon --start --components=secrets >/dev/null';
      final ProcessResult result = await Process.run(
        'dbus-run-session',
        <String>[
          '--',
          'sh',
          '-c',
          '$start && timeout 120 "\$DART" run test/integration/linux_locked_delete.dart ${steps.join(' ')}',
        ],
        environment: <String, String>{
          'HOME': home.path,
          'XDG_RUNTIME_DIR': runtime.path,
          'XDG_DATA_HOME': '${home.path}/.local/share',
          'DART': Platform.resolvedExecutable,
          'PUB_CACHE':
              Platform.environment['PUB_CACHE'] ??
              '${Platform.environment['HOME']}/.pub-cache',
        },
      ).timeout(const Duration(minutes: 3));
      printOnFailure('$steps: ${result.stdout}\n${result.stderr}');
      expect(result.exitCode, 0);
      // Of the lines, those that end with a step's result: the daemons write
      // to the same stream and may leave an unfinished line before one.
      return <String>[
        for (final RegExpMatch match in RegExp(
          r'(write|read|delete|lock)=(\w+)',
        ).allMatches('${result.stdout}'))
          match[0]!,
      ];
    }

    test('locked in the session: throws, the item stays', () async {
      final List<String> locked = await session(<String>[
        'write',
        'read',
        'lock',
        'delete',
      ], unlock: true);
      final List<String> unlocked = await session(<String>[
        'read',
        'delete',
        'read',
      ], unlock: true);
      expect(unlocked, <String>['read=value', 'delete=ok', 'read=null']);
      expect(locked, <String>[
        'write=ok',
        'read=value',
        'lock=0',
        'delete=locked',
      ]);
    });

    test('locked from the start: throws, the item stays', () async {
      expect(await session(<String>['write', 'read'], unlock: true), <String>[
        'write=ok',
        'read=value',
      ]);
      final List<String> locked = await session(<String>[
        'delete',
      ], unlock: false);
      final List<String> unlocked = await session(<String>[
        'read',
        'delete',
        'read',
      ], unlock: true);
      expect(unlocked, <String>['read=value', 'delete=ok', 'read=null']);
      expect(locked, <String>['delete=locked']);
    });

    // The keyring file of the login collection becomes another, locked
    // collection; `--unlock` makes a new, unlocked login collection.
    Future<List<String>> inOtherCollection(List<String> steps) async {
      final String keyrings = '${home.path}/.local/share/keyrings';
      final File login = File('$keyrings/login.keyring');
      final File other = File('$keyrings/other.keyring');
      await login.rename(other.path);
      final List<String> lines = await session(steps, unlock: true);
      expect(login.existsSync(), isTrue);
      await other.rename(login.path);
      return lines;
    }

    test('in a locked collection that is not the default: throws, the item '
        'stays', () async {
      expect(await session(<String>['write', 'read'], unlock: true), <String>[
        'write=ok',
        'read=value',
      ]);
      final List<String> locked = await inOtherCollection(<String>['delete']);
      final List<String> unlocked = await session(<String>[
        'read',
        'delete',
        'read',
      ], unlock: true);
      expect(unlocked, <String>['read=value', 'delete=ok', 'read=null']);
      expect(locked, <String>['delete=locked']);
    });

    test('one copy unlocked, one in another locked collection: throws, the '
        'locked copy stays', () async {
      expect(await session(<String>['write', 'read'], unlock: true), <String>[
        'write=ok',
        'read=value',
      ]);
      final List<String> locked = await inOtherCollection(<String>[
        'write',
        'delete',
      ]);
      final List<String> unlocked = await session(<String>[
        'read',
        'delete',
        'read',
      ], unlock: true);
      expect(unlocked, <String>['read=value', 'delete=ok', 'read=null']);
      expect(locked, <String>['write=ok', 'delete=locked']);
    });

    test('unlocked: deletes, and a second delete is fine', () async {
      expect(
        await session(<String>[
          'write',
          'delete',
          'read',
          'delete',
        ], unlock: true),
        <String>['write=ok', 'delete=ok', 'read=null', 'delete=ok'],
      );
    });
  });
}
