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
/// its own; in each, a recording prompter stands in for the real one, and the
/// delete must raise no prompt. Needs dbus-run-session, gnome-keyring-daemon
/// and gdbus (libglib2.0-bin).
void main() {
  const Timeout timeout = Timeout(Duration(minutes: 3));
  group(
    'delete of an item in a locked collection',
    skip: integrationSkip(),
    timeout: timeout,
    () {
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
        // The prompter of gnome-keyring, as the bus starts it: it writes a line
        // for each prompt and exits, so that the prompt fails.
        final File prompter = File(
          '${home.path}/.local/share/dbus-1/services/'
          'org.gnome.keyring.SystemPrompter.service',
        );
        await prompter.create(recursive: true);
        final File script = File('${home.path}/prompter.sh');
        await script.writeAsString('echo prompt >> "${home.path}/prompts"\n');
        await prompter.writeAsString(
          '[D-BUS Service]\n'
          'Name=org.gnome.keyring.SystemPrompter\n'
          'Exec=/bin/sh ${script.path}\n',
        );
      });

      /// Runs [steps] of linux_locked_delete.dart in a session bus of its own.
      Future<List<String>> session(
        List<String> steps, {
        required bool unlock,
        String? busConfig,
      }) async {
        final String start = unlock
            ? 'printf "test\\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null'
            : 'gnome-keyring-daemon --start --components=secrets >/dev/null';
        final ProcessResult result = await Process.run(
          'dbus-run-session',
          <String>[
            if (busConfig != null) '--config-file=$busConfig',
            '--',
            'sh',
            '-c',
            '$start && timeout 120 "\$DART" run test/integration/linux_locked_delete.dart ${steps.join(' ')}',
          ],
          environment: <String, String>{
            'HOME': home.path,
            'XDG_RUNTIME_DIR': runtime.path,
            'XDG_DATA_HOME': '${home.path}/.local/share',
            'PROMPTS': '${home.path}/prompts',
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
            r'(write|read|delete|absent|lock|prompts)=(\w+)',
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
          'absent',
          'prompts',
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
          // A locked default collection may hold it.
          'absent=locked',
          'prompts=0',
        ]);
      });

      test('locked from the start: throws, the item stays', () async {
        expect(await session(<String>['write', 'read'], unlock: true), <String>[
          'write=ok',
          'read=value',
        ]);
        final List<String> locked = await session(<String>[
          'delete',
          'prompts',
        ], unlock: false);
        final List<String> unlocked = await session(<String>[
          'read',
          'delete',
          'read',
        ], unlock: true);
        expect(unlocked, <String>['read=value', 'delete=ok', 'read=null']);
        expect(locked, <String>['delete=locked', 'prompts=0']);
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
        final List<String> locked = await inOtherCollection(<String>[
          'delete',
          'absent',
          'prompts',
        ]);
        final List<String> unlocked = await session(<String>[
          'read',
          'delete',
          'read',
        ], unlock: true);
        expect(unlocked, <String>['read=value', 'delete=ok', 'read=null']);
        expect(locked, <String>['delete=locked', 'absent=ok', 'prompts=0']);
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
          'prompts',
        ]);
        final List<String> unlocked = await session(<String>[
          'read',
          'delete',
          'read',
        ], unlock: true);
        expect(unlocked, <String>['read=value', 'delete=ok', 'read=null']);
        expect(locked, <String>['write=ok', 'delete=locked', 'prompts=0']);
      });

      // Without this, 'prompts=0' above could mean that nothing is recorded.
      test('the recording prompter records the prompt of a read', () async {
        final List<String> lines = await session(<String>[
          'write',
          'lock',
          'prompts',
          'read',
          'prompts',
        ], unlock: true);
        expect(lines.first, 'write=ok');
        expect(lines[2], 'prompts=0');
        expect(lines.last, matches(RegExp(r'^prompts=[1-9]')));
      });

      test('no such item, unlocked: completes', () async {
        expect(
          await session(<String>['delete', 'read', 'prompts'], unlock: true),
          <String>['delete=ok', 'read=null', 'prompts=0'],
        );
      });

      test(
        'the check fails: throws, whether an item was deleted or not',
        () async {
          expect(
            await session(<String>['write', 'read'], unlock: true),
            <String>['write=ok', 'read=value'],
          );
          // ReadAlias is called by the check alone, not by the deletion.
          final File config = File('${home.path}/bus.conf');
          await config.writeAsString(
            '<!DOCTYPE busconfig PUBLIC '
            '"-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
            '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">\n'
            '<busconfig>\n'
            '<include>/usr/share/dbus-1/session.conf</include>\n'
            '<policy context="default">\n'
            '<deny send_interface="org.freedesktop.Secret.Service" '
            'send_member="ReadAlias"/>\n'
            '</policy>\n'
            '</busconfig>\n',
          );
          // The first delete deletes the item, the second finds none.
          final List<String> denied = await session(
            <String>['delete', 'delete', 'prompts'],
            unlock: true,
            busConfig: config.path,
          );
          final List<String> allowed = await session(<String>[
            'read',
            'delete',
          ], unlock: true);
          expect(denied, <String>[
            'delete=unreachable',
            'delete=unreachable',
            'prompts=0',
          ]);
          expect(allowed, <String>['read=null', 'delete=ok']);
        },
      );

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
    },
  );
}
