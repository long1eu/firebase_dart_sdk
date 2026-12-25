// FileAuthStorage: an owner-only JSON file, written atomically; and WebAuthStorage is refused on the VM.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('file_auth_storage_'));
  tearDown(() => root.deleteSync(recursive: true));

  final bool posix = Platform.isLinux || Platform.isMacOS;
  int permissions(String path) => FileStat.statSync(path).mode & 0x1ff;

  test('stores, reads and removes values', () async {
    final FileAuthStorage storage = FileAuthStorage(
      '${root.path}/session.json',
    );
    expect(await storage.read('a'), isNull);
    await storage.write('a', 'one');
    await storage.write('b', 'two');
    expect(await storage.read('a'), 'one');
    expect(await FileAuthStorage(storage.path).read('b'), 'two');
    expect(jsonDecode(File(storage.path).readAsStringSync()), <String, Object?>{
      'a': 'one',
      'b': 'two',
    });
    await storage.write('a', null);
    expect(await storage.read('a'), isNull);
    expect(await storage.read('b'), 'two');
    // The last value gone: the file too.
    await storage.write('b', null);
    expect(File(storage.path).existsSync(), isFalse);
    await storage.write('b', null);
  });

  test(
    'the file is readable by its owner only, and a new directory too',
    () async {
      final String path = '${root.path}/new/dir/session.json';
      final FileAuthStorage storage = FileAuthStorage(path);
      await storage.write('k', 'secret');
      expect(permissions(path), 0x180); // 0600
      expect(permissions('${root.path}/new/dir'), 0x1c0); // 0700
    },
    skip: posix ? null : 'POSIX modes (Linux and macOS)',
  );

  test(
    'a world-readable file is replaced by an owner-only one',
    () async {
      final String path = '${root.path}/session.json';
      File(path).writeAsStringSync('{}');
      Process.runSync('chmod', <String>['644', path]);
      expect(permissions(path), 0x1a4);
      await FileAuthStorage(path).write('k', 'secret');
      expect(permissions(path), 0x180);
    },
    skip: posix ? null : 'POSIX modes (Linux and macOS)',
  );

  test('no temporary file is left, and writes keep their order', () async {
    final FileAuthStorage storage = FileAuthStorage('${root.path}/s.json');
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 20; i++) storage.write('k', '$i'),
      storage.write('other', 'x'),
    ]);
    expect(await storage.read('k'), '19');
    expect(await storage.read('other'), 'x');
    expect(
      root.listSync().map((FileSystemEntity e) => e.uri.pathSegments.last),
      <String>['s.json'],
    );
  });

  test(
    'while it is written, the file is never where another user can open it',
    () async {
      Process.runSync('chmod', <String>['755', root.path]);
      final FileAuthStorage storage = FileAuthStorage('${root.path}/s.json');
      // Looks at the directory between the steps of the writes: whatever is not the final file must be a
      // directory that only the owner can enter, and the final file is owner-only from its first moment.
      bool writing = true;
      int stagingSeen = 0;
      final List<String> exposed = <String>[];
      Future<void> watch() async {
        while (writing) {
          for (final FileSystemEntity e in root.listSync()) {
            final FileStat stat = e.statSync();
            if (stat.type == FileSystemEntityType.notFound) {
              continue;
            }
            if (e is Directory) {
              stagingSeen++;
            }
            if (stat.mode & 0x3f != 0 && !(e is Directory && _fresh(e))) {
              exposed.add('${e.path} ${(stat.mode & 0x1ff).toRadixString(8)}');
            }
          }
          await Future<void>.delayed(Duration.zero);
        }
      }

      final Future<void> watching = watch();
      for (int i = 0; i < 20; i++) {
        await storage.write('k', 'secret $i');
      }
      writing = false;
      await watching;
      expect(exposed, isEmpty);
      expect(stagingSeen, greaterThan(0));
      expect(permissions(storage.path), 0x180);
    },
    skip: posix ? null : 'POSIX modes (Linux and macOS)',
  );

  test('a write that fails leaves nothing behind', () async {
    // The path is a directory with something in it: the rename onto it fails.
    final String path = '${root.path}${Platform.pathSeparator}s.json';
    Directory(path).createSync();
    File('$path/keep').writeAsStringSync('x');
    await expectLater(
      FileAuthStorage(path).write('k', 'secret'),
      throwsA(isA<FileSystemException>()),
    );
    expect(root.listSync().map((FileSystemEntity e) => e.path), <String>[path]);
  });

  group(
    'staging directories left by a killed process',
    () {
      // A staging directory as a write leaves it when the process is killed
      // before the rename, with the session in it, last changed [age] ago.
      Directory plant(String name, {Duration age = const Duration(hours: 2)}) {
        final Directory staging = Directory('${root.path}/$name')..createSync();
        File(
          '${staging.path}/session.json',
        ).writeAsStringSync('{"k":"secret"}');
        _backdate(staging.path, age);
        return staging;
      }

      test('an old one of this file is deleted by the next write', () async {
        final Directory left = plant('.session.json.4242_9f3a01bc.d');
        await FileAuthStorage('${root.path}/session.json').write('k', 'v');
        expect(left.existsSync(), isFalse);
        expect(root.listSync().map((FileSystemEntity e) => e.path), <String>[
          '${root.path}/session.json',
        ]);
      });

      test('and by a sign-out, also when there is no session file', () async {
        final Directory left = plant('.session.json.4242_9f3a01bc.d');
        final FileAuthStorage storage = FileAuthStorage(
          '${root.path}/session.json',
        );
        await storage.write('k', null);
        expect(left.existsSync(), isFalse);

        // With a session file, which the sign-out deletes.
        await storage.write('k', 'v');
        final Directory again = plant('.session.json.7_0.d');
        await storage.write('k', null);
        expect(again.existsSync(), isFalse);
        expect(root.listSync(), isEmpty);
      });

      test('a fresh one is left: another process may be writing', () async {
        final Directory fresh = plant(
          '.session.json.4242_9f3a01bc.d',
          age: const Duration(minutes: 30),
        );
        final FileAuthStorage storage = FileAuthStorage(
          '${root.path}/session.json',
        );
        await storage.write('k', 'v');
        await storage.write('k', null);
        expect(fresh.existsSync(), isTrue);
        expect(File('${fresh.path}/session.json').existsSync(), isTrue);
      });

      test('other names are left, however old', () async {
        final List<Directory> others = <Directory>[
          // The staging directories of other session files.
          plant('.session.json.bak.4242_9f3a01bc.d'),
          plant('.other.json.4242_9f3a01bc.d'),
          plant('.xsession.json.4242_9f3a01bc.d'),
          plant('.sessionXjson.4242_9f3a01bc.d'),
          // Not the name of a staging directory.
          plant('.session.json.d'),
          plant('.session.json.4242.d'),
          plant('.session.json.4242_.d'),
          plant('.session.json._9f3a01bc.d'),
          plant('.session.json.4242_9f3a01bcd.d'),
          plant('.session.json.4242_9F3A01BC.d'),
          plant('.session.json.4242_xyz.d'),
          plant('.session.json.4242_9f3a01bc.dd'),
          plant('.session.json.4242_9f3a01bc.d.old'),
          plant('session.json.4242_9f3a01bc.d'),
          plant('x.session.json.4242_9f3a01bc.d'),
          plant('.session.json.backup'),
        ];
        // A file with the name of a staging directory.
        final File file = File('${root.path}/.session.json.1_a.d')
          ..writeAsStringSync('kept');
        _backdate(file.path, const Duration(hours: 2));
        final FileAuthStorage storage = FileAuthStorage(
          '${root.path}/session.json',
        );
        await storage.write('k', 'v');
        await storage.write('k', null);
        for (final Directory other in others) {
          expect(other.existsSync(), isTrue, reason: other.path);
          expect(File('${other.path}/session.json').existsSync(), isTrue);
        }
        expect(file.readAsStringSync(), 'kept');
      });

      test('only next to the session file', () async {
        final Directory sub = Directory('${root.path}/sub')..createSync();
        final Directory inSub = Directory('${sub.path}/.session.json.1_a.d')
          ..createSync();
        _backdate(inSub.path, const Duration(hours: 2));
        await FileAuthStorage('${root.path}/session.json').write('k', 'v');
        expect(inSub.existsSync(), isTrue);
        await FileAuthStorage('${sub.path}/session.json').write('k', 'v');
        expect(inSub.existsSync(), isFalse);
      });

      test('a link with the name of a staging directory is not followed, and '
          'neither is a link inside one', () async {
        final Directory outside = Directory('${root.path}/outside')
          ..createSync();
        final File precious = File('${outside.path}/precious')
          ..writeAsStringSync('kept');
        final Directory home = Directory('${root.path}/home')..createSync();
        // A link to a directory, itself old.
        final Link link = Link('${home.path}/.session.json.4242_9f3a01bc.d')
          ..createSync(outside.path);
        Process.runSync('touch', <String>[
          '-h',
          '-t',
          _stamp(const Duration(hours: 2)),
          link.path,
        ]);
        _backdate(outside.path, const Duration(hours: 2));
        // An old staging directory with a link in it.
        final Directory left = Directory('${home.path}/.session.json.1_a.d')
          ..createSync();
        Link('${left.path}/session.json').createSync(precious.path);
        Link('${left.path}/dir').createSync(outside.path);
        _backdate(left.path, const Duration(hours: 2));

        await FileAuthStorage('${home.path}/session.json').write('k', 'v');
        expect(left.existsSync(), isFalse);
        expect(link.existsSync(), isTrue);
        expect(precious.readAsStringSync(), 'kept');
      });

      test(
        'a directory that cannot be listed does not fail the write',
        () async {
          final Directory home = Directory('${root.path}/home')..createSync();
          final FileAuthStorage storage = FileAuthStorage(
            '${home.path}/session.json',
          );
          await storage.write('k', 'v');
          // Entered and written, not listed.
          Process.runSync('chmod', <String>['300', home.path]);
          addTearDown(
            () => Process.runSync('chmod', <String>['700', home.path]),
          );
          await storage.write('k', 'w');
          expect(await storage.read('k'), 'w');
        },
      );
    },
    skip: Platform.isWindows ? 'needs touch and chmod' : null,
  );

  test('a file that is not JSON counts as empty and is replaced', () async {
    final String path = '${root.path}/s.json';
    File(path).writeAsStringSync('not json');
    final FileAuthStorage storage = FileAuthStorage(path);
    expect(await storage.read('k'), isNull);
    await storage.write('k', 'v');
    expect(await storage.read('k'), 'v');
  });

  test('a FirebaseAuth restores the session a previous one stored', () async {
    final FakeBackend backend = FakeBackend();
    final String path = '${root.path}/session.json';
    final FirebaseAuth first = backend.create(storage: FileAuthStorage(path));
    final UserCredential user = await first.signInAnonymously();
    await first.dispose();
    expect(File(path).readAsStringSync(), contains('refresh:anon-user'));

    final FirebaseAuth second = backend.create(storage: FileAuthStorage(path));
    await second.restore();
    expect(second.uid, user.uid);
    await second.signOut();
    expect(File(path).existsSync(), isFalse);
    await second.dispose();
  });

  test('WebAuthStorage needs a browser', () {
    expect(WebAuthStorage.session, throwsUnsupportedError);
    expect(WebAuthStorage.local, throwsUnsupportedError);
  });
}

/// A staging directory that was created but not restricted yet: it is empty until its mode is 0700.
bool _fresh(Directory directory) {
  try {
    return directory.listSync().isEmpty;
  } on FileSystemException {
    return true;
  }
}

/// `touch -t` stamp of [age] ago.
String _stamp(Duration age) {
  final DateTime t = DateTime.now().subtract(age);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}${two(t.hour)}${two(t.minute)}';
}

/// Sets the modification time of [path] to [age] ago.
void _backdate(String path, Duration age) {
  final ProcessResult result = Process.runSync('touch', <String>[
    '-t',
    _stamp(age),
    path,
  ]);
  if (result.exitCode != 0) {
    throw StateError('touch failed: ${result.stderr}');
  }
}
