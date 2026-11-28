// `dart run firebase_data_connect_dart:rewrite_generated [--check] <directory>` (spec 5.13.3):
// the two import rewrites, repeated-import removal, idempotence, `--check`, every refusal, the
// usage errors, and the all-or-nothing write.
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

const String _dataConnect =
    "import 'package:firebase_data_connect/firebase_data_connect.dart';";
const String _foundation = "import 'package:flutter/foundation.dart';";
const String _compat =
    "import 'package:firebase_data_connect_dart/flutterfire.dart';";
const String _meta = "import 'package:meta/meta.dart';";

final String _script = File('bin/rewrite_generated.dart').absolute.path;

/// What one run of the command printed and returned.
typedef _Run = ({int exitCode, String out, String err});

_Run _run(List<String> arguments) {
  final ProcessResult result = Process.runSync(
    Platform.resolvedExecutable,
    <String>[_script, ...arguments],
  );
  return (
    exitCode: result.exitCode,
    out: '${result.stdout}',
    err: '${result.stderr}',
  );
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('rewrite_generated_test_');
  });

  tearDown(() => dir.deleteSync(recursive: true));

  File write(String name, String text) {
    final File file = File('${dir.path}/$name');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(text);
    return file;
  }

  Map<String, String> snapshot() => <String, String>{
    for (final FileSystemEntity entity in dir.listSync(recursive: true))
      if (entity is File) entity.path: entity.readAsStringSync(),
  };

  List<String> leftovers() => <String>[
    for (final FileSystemEntity entity in dir.listSync(recursive: true))
      if (entity.path.endsWith('.rewrite_generated.tmp')) entity.path,
  ];

  group('rewrite', () {
    test('points the data connect import at the compat library', () {
      final File file = write('a.dart', '$_dataConnect\n\nvoid main() {}\n');
      final _Run run = _run(<String>[dir.path]);
      expect(run.exitCode, 0, reason: run.err);
      expect(file.readAsStringSync(), '$_compat\n\nvoid main() {}\n');
      expect(run.out, contains('1 file(s) changed'));
    });

    test('points flutter/foundation.dart at meta', () {
      final File file = write(
        'a.dart',
        '$_foundation\n@immutable\nclass A {}\n',
      );
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(file.readAsStringSync(), '$_meta\n@immutable\nclass A {}\n');
    });

    test('accepts either quote style and spacing around the directive', () {
      final File file = write('a.dart', '''
import "package:firebase_data_connect/firebase_data_connect.dart";
  import   "package:flutter/foundation.dart"  ;
''');
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(file.readAsStringSync(), '$_compat\n$_meta\n');
    });

    test('rewrites every .dart file below the directory and no other file', () {
      final File top = write('a.dart', '$_dataConnect\n');
      final File nested = write('sub/deeper/b.dart', '$_foundation\n');
      final File note = write('README.md', '$_dataConnect\n');
      final File other = write('sub/c.txt', '$_foundation\n');
      final _Run run = _run(<String>[dir.path]);
      expect(run.exitCode, 0, reason: run.err);
      expect(top.readAsStringSync(), '$_compat\n');
      expect(nested.readAsStringSync(), '$_meta\n');
      expect(note.readAsStringSync(), '$_dataConnect\n');
      expect(other.readAsStringSync(), '$_foundation\n');
      expect(run.out, contains('2 file(s) changed'));
    });

    test('removes a repeated import and keeps the first', () {
      final File file = write('a.dart', '''
library probe;
$_dataConnect
$_foundation
import 'dart:convert';

part 'b.dart';

$_foundation
import 'dart:convert';
''');
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(file.readAsStringSync(), '''
library probe;
$_compat
$_meta
import 'dart:convert';

part 'b.dart';

''');
    });

    test('keeps imports that differ', () {
      final File file = write(
        'a.dart',
        "import 'dart:convert';\nimport 'dart:async';\n$_foundation\n",
      );
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(
        file.readAsStringSync(),
        "import 'dart:convert';\nimport 'dart:async';\n$_meta\n",
      );
    });

    test('removes the repeats of a file that needs no rewrite', () {
      final File file = write(
        'a.dart',
        "import 'dart:convert';\nimport 'dart:convert';\n",
      );
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(file.readAsStringSync(), "import 'dart:convert';\n");
    });

    test('keeps CRLF line ends and a missing final newline', () {
      final File crlf = write(
        'a.dart',
        '$_dataConnect\r\n$_foundation\r\nvoid f() {}\r\n',
      );
      final File bare = write('b.dart', '$_foundation\n$_foundation');
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(crlf.readAsStringSync(), '$_compat\r\n$_meta\r\nvoid f() {}\r\n');
      expect(bare.readAsStringSync(), _meta);
    });

    test('leaves a file without those imports as it is', () {
      final File file = write('a.dart', "import 'dart:io';\nvoid main() {}\n");
      final _Run run = _run(<String>[dir.path]);
      expect(run.exitCode, 0);
      expect(file.readAsStringSync(), "import 'dart:io';\nvoid main() {}\n");
      expect(run.out, contains('0 file(s) changed'));
    });

    test('leaves no temporary file behind', () {
      write('a.dart', '$_dataConnect\n');
      write('b.dart', '$_foundation\n');
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(leftovers(), isEmpty);
    });
  });

  group('idempotence', () {
    test('a second run changes nothing', () {
      write('a.dart', '$_dataConnect\n$_foundation\n$_foundation\n');
      write('sub/b.dart', '$_foundation\n');
      expect(_run(<String>[dir.path]).exitCode, 0);
      final Map<String, String> once = snapshot();
      final _Run again = _run(<String>[dir.path]);
      expect(again.exitCode, 0, reason: again.err);
      expect(again.out, contains('0 file(s) changed'));
      expect(snapshot(), once);
    });

    test('--check passes on a rewritten tree', () {
      write('a.dart', '$_dataConnect\n$_foundation\n');
      expect(_run(<String>[dir.path]).exitCode, 0);
      final _Run check = _run(<String>['--check', dir.path]);
      expect(check.exitCode, 0, reason: '${check.out}${check.err}');
      expect(check.out, isEmpty);
    });
  });

  group('--check', () {
    test('exits 1, names the files that would change and writes nothing', () {
      final File changing = write('a.dart', '$_dataConnect\n');
      final File settled = write('b.dart', "import 'dart:io';\n");
      final Map<String, String> before = snapshot();
      final _Run check = _run(<String>['--check', dir.path]);
      expect(check.exitCode, 1);
      expect(check.out, contains('would change ${changing.path}'));
      expect(check.out, isNot(contains(settled.path)));
      expect(snapshot(), before);
      expect(leftovers(), isEmpty);
    });

    test('also takes the flag after the directory', () {
      write('a.dart', '$_foundation\n');
      expect(_run(<String>[dir.path, '--check']).exitCode, 1);
    });

    test('a file that only has a repeated import would change', () {
      write('a.dart', "import 'dart:io';\nimport 'dart:io';\n");
      expect(_run(<String>['--check', dir.path]).exitCode, 1);
    });

    test('exits 1 for a refused file too, with nothing written', () {
      write('a.dart', "import 'package:flutter/material.dart';\n");
      final _Run check = _run(<String>['--check', dir.path]);
      expect(check.exitCode, 1);
      expect(check.err, contains('refused'));
    });
  });

  group('refusals', () {
    final Map<String, String> refused = <String, String>{
      'another package:flutter library':
          "import 'package:flutter/material.dart';",
      'foundation with show':
          "import 'package:flutter/foundation.dart' show immutable;",
      'foundation with hide':
          "import 'package:flutter/foundation.dart' hide kIsWeb;",
      'foundation with as': "import 'package:flutter/foundation.dart' as f;",
      'foundation with a trailing comment':
          "import 'package:flutter/foundation.dart'; // for @immutable",
      'foundation over two lines':
          "import 'package:flutter/foundation.dart'\n    show immutable;",
      'data connect with show':
          "import 'package:firebase_data_connect/firebase_data_connect.dart' show QueryRef;",
      'data connect with hide':
          "import 'package:firebase_data_connect/firebase_data_connect.dart' hide Timestamp;",
      'data connect with as':
          "import 'package:firebase_data_connect/firebase_data_connect.dart' as dc;",
      'data connect with a trailing comment':
          "import 'package:firebase_data_connect/firebase_data_connect.dart'; // runtime",
      'data connect over two lines':
          "import 'package:firebase_data_connect/firebase_data_connect.dart'\n    show QueryRef;",
      'another firebase_data_connect library':
          "import 'package:firebase_data_connect/src/optional.dart';",
    };
    refused.forEach((String label, String line) {
      test('refuses $label: exit 1, file and line named, nothing written', () {
        final File good = write('a_good.dart', '$_dataConnect\n');
        final File bad = write('b_bad.dart', '// header\n\n$line\n');
        final Map<String, String> before = snapshot();
        final _Run run = _run(<String>[dir.path]);
        expect(run.exitCode, 1);
        expect(run.err, contains('${bad.path}:3:'));
        expect(run.err, isNot(contains(good.path)));
        expect(run.err, contains('no file was written'));
        expect(snapshot(), before, reason: 'a refusal changes no file');
        expect(leftovers(), isEmpty);
      });
    });

    test('names every refused line of every file', () {
      final File first = write(
        'a.dart',
        "import 'package:flutter/material.dart';\nimport 'package:flutter/widgets.dart';\n",
      );
      final File second = write(
        'b.dart',
        "import 'package:firebase_data_connect/firebase_data_connect.dart' as dc;\n",
      );
      final _Run run = _run(<String>[dir.path]);
      expect(run.exitCode, 1);
      expect(run.err, contains('${first.path}:1:'));
      expect(run.err, contains('${first.path}:2:'));
      expect(run.err, contains('${second.path}:1:'));
    });

    test('does not refuse a package whose name only starts with flutter', () {
      final File file = write(
        'a.dart',
        "import 'package:flutter_riverpod/x.dart';\n",
      );
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(
        file.readAsStringSync(),
        "import 'package:flutter_riverpod/x.dart';\n",
      );
    });

    test('does not refuse the other packages of the firebase family', () {
      final File file = write(
        'a.dart',
        "import 'package:firebase_data_connect_dart/flutterfire.dart';\n",
      );
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(
        file.readAsStringSync(),
        "import 'package:firebase_data_connect_dart/flutterfire.dart';\n",
      );
    });
  });

  group('usage', () {
    test('no argument is exit 2 with a usage line', () {
      final _Run run = _run(<String>[]);
      expect(run.exitCode, 2);
      expect(run.err, contains('usage:'));
    });

    test('two directories are exit 2', () {
      final _Run run = _run(<String>[dir.path, dir.path]);
      expect(run.exitCode, 2);
      expect(run.err, contains('usage:'));
    });

    test('--check alone is exit 2', () {
      expect(_run(<String>['--check']).exitCode, 2);
    });

    test('an unknown flag is exit 2', () {
      write('a.dart', '$_dataConnect\n');
      final _Run run = _run(<String>['--write', dir.path]);
      expect(run.exitCode, 2);
      expect(File('${dir.path}/a.dart').readAsStringSync(), '$_dataConnect\n');
    });

    test('a directory that does not exist is exit 2', () {
      final _Run run = _run(<String>['${dir.path}/missing']);
      expect(run.exitCode, 2);
      expect(run.err, contains('is not a directory'));
    });

    test('a file instead of a directory is exit 2', () {
      final File file = write('a.dart', '$_dataConnect\n');
      expect(_run(<String>[file.path]).exitCode, 2);
      expect(file.readAsStringSync(), '$_dataConnect\n');
    });
  });

  group('atomic write', () {
    test(
      'a failed write leaves every file as it was and removes the temporary files',
      () {
        final File first = write('a.dart', '$_dataConnect\n');
        final File second = write('b.dart', '$_foundation\n');
        // The temporary file of b.dart cannot be created: its name is a directory. a.dart's
        // temporary file is written before that, so the cleanup has something to remove.
        Directory('${dir.path}/.b.dart.rewrite_generated.tmp').createSync();
        final _Run run = _run(<String>[dir.path]);
        expect(run.exitCode, 1);
        expect(run.err, contains('writing failed'));
        expect(first.readAsStringSync(), '$_dataConnect\n');
        expect(second.readAsStringSync(), '$_foundation\n');
        expect(
          File('${dir.path}/.a.dart.rewrite_generated.tmp').existsSync(),
          isFalse,
          reason: 'the temporary file of the file written first is removed',
        );
      },
    );

    test('the command succeeds again once the obstacle is gone', () {
      final File first = write('a.dart', '$_dataConnect\n');
      final Directory obstacle = Directory(
        '${dir.path}/.a.dart.rewrite_generated.tmp',
      )..createSync();
      expect(_run(<String>[dir.path]).exitCode, 1);
      obstacle.deleteSync();
      expect(_run(<String>[dir.path]).exitCode, 0);
      expect(first.readAsStringSync(), '$_compat\n');
    });
  });

  group('generated fixtures', () {
    for (final String name in <String>['plain', 'cache', 'ffgen']) {
      test(
        'rewrites a copy of fixtures/generated/$name and then has nothing to do',
        () {
          final Directory source = Directory('fixtures/generated/$name');
          for (final FileSystemEntity entity in source.listSync(
            recursive: true,
          )) {
            if (entity is File && entity.path.endsWith('.dart')) {
              final String relative = entity.path.substring(
                source.path.length + 1,
              );
              write(relative, entity.readAsStringSync());
            }
          }
          final _Run run = _run(<String>[dir.path]);
          expect(run.exitCode, 0, reason: run.err);
          for (final String text in snapshot().values) {
            expect(text, isNot(contains('package:firebase_data_connect/')));
            expect(text, isNot(contains('package:flutter/')));
          }
          expect(_run(<String>['--check', dir.path]).exitCode, 0);
        },
      );
    }

    test(
      'the two foundation imports of an enum output become one meta import',
      () {
        final String original = File(
          'fixtures/generated/plain/probe_connector.dart',
        ).readAsStringSync();
        expect(
          RegExp(RegExp.escape(_foundation)).allMatches(original),
          hasLength(2),
        );
        final File file = write('probe_connector.dart', original);
        expect(_run(<String>[dir.path]).exitCode, 0);
        final String rewritten = file.readAsStringSync();
        expect(
          RegExp(RegExp.escape(_meta)).allMatches(rewritten),
          hasLength(1),
        );
        expect(
          RegExp(RegExp.escape(_compat)).allMatches(rewritten),
          hasLength(1),
        );
      },
    );
  });
}
