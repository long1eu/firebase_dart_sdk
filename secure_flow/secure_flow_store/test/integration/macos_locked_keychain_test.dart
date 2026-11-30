@TestOn('mac-os')
library;

import 'dart:io';

import 'package:test/test.dart';

/// The variable that turns this test on. It changes the default keychain and
/// the keychain search list of the user for its run (and puts them back), so
/// it is meant for a CI runner, not a desktop.
const String lockedKeychainVariable = 'SECURE_FLOW_STORE_LOCKED_KEYCHAIN';

/// A locked keychain that cannot prompt: a throwaway keychain is made the
/// default and only keychain of the user, an item is stored in it, it is
/// locked with `security lock-keychain`, and a process without user
/// interaction (SecKeychainSetUserInteractionAllowed(false), as in an SSH
/// session or a daemon) reads and writes it.
void main() {
  test(
    'a locked keychain that cannot prompt is locked, not no secret',
    skip: Platform.environment[lockedKeychainVariable] == '1'
        ? null
        : 'changes the keychains of the user; set $lockedKeychainVariable=1 '
              'on a CI runner',
    () async {
      final Directory dir = await Directory.systemTemp.createTemp('sfs_kc');
      final String keychain = '${dir.path}/throwaway.keychain-db';
      final List<String> searchList = _paths(
        await _security(<String>['list-keychains', '-d', 'user']),
      );
      final List<String> defaults = _paths(
        await _security(<String>['default-keychain', '-d', 'user']),
      );
      addTearDown(() async {
        await _security(<String>[
          'list-keychains',
          '-d',
          'user',
          '-s',
          ...searchList,
        ]);
        if (defaults.isNotEmpty) {
          await _security(<String>[
            'default-keychain',
            '-d',
            'user',
            '-s',
            defaults.first,
          ]);
        }
        await _security(<String>['delete-keychain', keychain], check: false);
        await dir.delete(recursive: true);
      });
      await _security(<String>['create-keychain', '-p', 'test', keychain]);
      await _security(<String>['list-keychains', '-d', 'user', '-s', keychain]);
      await _security(<String>[
        'default-keychain',
        '-d',
        'user',
        '-s',
        keychain,
      ]);
      await _security(<String>['unlock-keychain', '-p', 'test', keychain]);

      expect(await _child('write'), contains('before=value'));
      await _security(<String>['lock-keychain', keychain]);
      final String locked = await _child('locked');
      expect(locked, contains('interaction-off=0'));
      // Never "no secret", never a fallback. macOS 26 on the hosted runner
      // answers errSecAuthFailed (-25293, other) here, not
      // errSecInteractionNotAllowed (-25308, locked): either keeps the item
      // and fails the operation.
      expect(locked, isNot(contains('read=null')));
      expect(locked, matches(RegExp(r'read=(locked|other) ')));
      expect(locked, matches(RegExp('status -(25308|25293)')));
      expect(locked, matches(RegExp(r'probe=(locked|threw) ')));
      expect(locked, matches(RegExp(r'write=(locked|other) ')));

      await _security(<String>['unlock-keychain', '-p', 'test', keychain]);
      expect(await _child('check'), contains('after=value'));
    },
  );
}

Future<String> _child(String mode) async {
  final ProcessResult result = await Process.run(
    Platform.resolvedExecutable,
    <String>['run', 'test/integration/macos_locked_keychain.dart', mode],
  ).timeout(const Duration(minutes: 2));
  print('$mode: ${result.stdout}${result.stderr}');
  expect(result.exitCode, 0);
  return '${result.stdout}';
}

Future<String> _security(List<String> args, {bool check = true}) async {
  final ProcessResult result = await Process.run('security', args);
  if (check) {
    expect(
      result.exitCode,
      0,
      reason: 'security ${args.join(' ')}: ${result.stderr}',
    );
  }
  return '${result.stdout}';
}

/// The quoted paths `security` prints, one per line.
List<String> _paths(String output) => RegExp(
  '"([^"]+)"',
).allMatches(output).map((RegExpMatch m) => m.group(1)!).toList();
