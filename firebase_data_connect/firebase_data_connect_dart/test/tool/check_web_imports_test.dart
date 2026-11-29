// tool/check_web_imports.dart: follows the web branch of the import graph from
// entry libraries and fails when `dart:io`, `dart:ffi` or a `--forbid` prefix is reached.
//
// Each case builds a temporary package with a hand-written `.dart_tool/package_config.json` (no
// `pub get`) and runs the tool in a separate process, as CI does.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

final File _tool = File('../../tool/check_web_imports.dart').absolute;

/// What one run printed and returned.
typedef _Run = ({int exitCode, String out, String err});

_Run _check(List<String> arguments) {
  final ProcessResult result = Process.runSync(
    Platform.resolvedExecutable,
    <String>[_tool.path, ...arguments],
  );
  return (
    exitCode: result.exitCode,
    out: '${result.stdout}',
    err: '${result.stderr}',
  );
}

/// A temporary workspace with one application package `app` and any number of dependencies.
final class _Workspace {
  _Workspace()
    : root = Directory.systemTemp.createTempSync('check_web_imports_test_');

  final Directory root;
  final Map<String, String> _packages = <String, String>{};

  /// The directory of the package `app`.
  String get app => '${root.path}/app';

  /// Writes [source] to `lib/<path>` of the package [package] and registers the package.
  void lib(String package, String path, String source) {
    _packages[package] = '${root.path}/$package';
    final File file = File('${root.path}/$package/lib/$path')
      ..parent.createSync(recursive: true);
    file.writeAsStringSync(source);
  }

  /// Writes pubspec.yaml and the package config of every registered package.
  void finish({bool packageConfig = true}) {
    for (final String name in _packages.keys) {
      File(
        '${_packages[name]}/pubspec.yaml',
      ).writeAsStringSync('name: $name\n');
    }
    if (!packageConfig) {
      return;
    }
    final Directory tool = Directory('$app/.dart_tool')
      ..createSync(recursive: true);
    File('${tool.path}/package_config.json').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'configVersion': 2,
        'packages': <Map<String, String>>[
          for (final String name in _packages.keys)
            <String, String>{
              'name': name,
              'rootUri': Uri.directory(_packages[name]!).toString(),
              'packageUri': 'lib/',
            },
        ],
      }),
    );
  }

  void delete() => root.deleteSync(recursive: true);
}

void main() {
  late _Workspace ws;

  setUp(() {
    ws = _Workspace();
  });

  tearDown(() => ws.delete());

  group('dart:io and dart:ffi', () {
    test('a clean package exits 0 and prints the OK line', () {
      ws.lib('app', 'app.dart', "import 'dart:async';\nimport 'src/a.dart';\n");
      ws.lib('app', 'src/a.dart', "import 'dart:convert';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 0, reason: '${run.out}${run.err}');
      expect(
        run.out.trim(),
        'OK: lib/app.dart of app reach neither dart:io nor dart:ffi on the web.',
      );
    });

    test('dart:io reached through two files exits 1 and prints the chain', () {
      ws.lib('app', 'app.dart', "import 'src/a.dart';\n");
      ws.lib('app', 'src/a.dart', "export 'b.dart';\n");
      ws.lib('app', 'src/b.dart', "import 'dart:io';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1);
      final List<String> lines = run.out.trim().split('\n');
      expect(lines.first, 'dart:io is reached on the web through:');
      final List<String> chain = lines
          .sublist(1)
          .map((String l) => l.trim())
          .toList();
      expect(chain, hasLength(4));
      expect(chain[0], endsWith('app/lib/app.dart'));
      expect(chain[1], endsWith('app/lib/src/a.dart'));
      expect(chain[2], endsWith('app/lib/src/b.dart'));
      expect(chain[3], 'dart:io');
      expect(run.out, contains('app/lib/app.dart'));
      expect(run.out, contains('app/lib/src/b.dart'));
      expect(run.out, isNot(contains('OK:')));
    });

    test('dart:ffi is forbidden too, and dart:async is not', () {
      ws.lib('app', 'app.dart', "import 'dart:async';\nimport 'dart:ffi';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1);
      expect(run.out, contains('dart:ffi is reached on the web through:'));
      expect(run.out, isNot(contains('dart:async')));
    });

    test('every forbidden library reached is reported', () {
      ws.lib('app', 'app.dart', "import 'dart:io';\nimport 'dart:ffi';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1);
      expect(run.out, contains('dart:io is reached'));
      expect(run.out, contains('dart:ffi is reached'));
    });

    test('a package it depends on is followed', () {
      ws.lib('app', 'app.dart', "import 'package:dep/dep.dart';\n");
      ws.lib('dep', 'dep.dart', "import 'dart:io';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1);
      expect(run.out, contains('dep/lib/dep.dart'));
    });
  });

  group('conditional imports', () {
    const String conditional = '''
import 'stub.dart'
    if (dart.library.io) 'io.dart'
    if (dart.library.js_interop) 'web.dart';
''';

    test('the io branch is not followed when the web branch is clean', () {
      ws.lib('app', 'app.dart', conditional);
      ws.lib('app', 'stub.dart', '');
      ws.lib('app', 'io.dart', "import 'dart:io';\n");
      ws.lib('app', 'web.dart', '');
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 0, reason: '${run.out}${run.err}');
    });

    test('the web branch is followed', () {
      ws.lib('app', 'app.dart', conditional);
      ws.lib('app', 'stub.dart', '');
      ws.lib('app', 'io.dart', '');
      ws.lib('app', 'web.dart', "import 'dart:io';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1);
      expect(run.out, contains('app/lib/web.dart'));
    });

    test('the first web condition wins, in any of the three spellings', () {
      for (final String condition in <String>[
        'dart.library.js_interop',
        'dart.library.html',
        'dart.library.js',
      ]) {
        ws.lib(
          'app',
          'app.dart',
          "import 'stub.dart' if (dart.library.io) 'io.dart' if ($condition) 'web.dart';\n",
        );
        ws.lib('app', 'stub.dart', "import 'dart:io';\n");
        ws.lib('app', 'io.dart', "import 'dart:io';\n");
        ws.lib('app', 'web.dart', '');
        ws.finish();
        final _Run run = _check(<String>[ws.app]);
        expect(run.exitCode, 0, reason: '$condition: ${run.out}${run.err}');
      }
    });

    test('of two web branches, the first is followed', () {
      ws.lib(
        'app',
        'app.dart',
        "import 'stub.dart' if (dart.library.html) 'a.dart' "
            "if (dart.library.js_interop) 'b.dart';\n",
      );
      ws.lib('app', 'stub.dart', '');
      ws.lib('app', 'a.dart', '');
      ws.lib('app', 'b.dart', "import 'dart:io';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 0, reason: '${run.out}${run.err}');
    });

    test('a raw-string URI is read (CG-4)', () {
      ws.lib('app', 'app.dart', "import r'dart:io';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1, reason: '${run.out}${run.err}');
      expect(run.out, contains('dart:io'));
    });

    test('a directive after a `;` on the same line is read (CG-4)', () {
      ws.lib('app', 'app.dart', "import 'a.dart'; import 'dart:io';\n");
      ws.lib('app', 'a.dart', '');
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1, reason: '${run.out}${run.err}');
      expect(run.out, contains('dart:io'));
    });

    test('without a web branch the default URI is the one the web uses', () {
      ws.lib(
        'app',
        'app.dart',
        "import 'stub.dart' if (dart.library.io) 'io.dart';\n",
      );
      ws.lib('app', 'stub.dart', "import 'dart:io';\n");
      ws.lib('app', 'io.dart', '');
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1);
      expect(run.out, contains('app/lib/stub.dart'));
    });

    test('an export directive is followed like an import', () {
      ws.lib(
        'app',
        'app.dart',
        "export 'stub.dart' if (dart.library.js_interop) 'web.dart';\n",
      );
      ws.lib('app', 'stub.dart', '');
      ws.lib('app', 'web.dart', "import 'dart:ffi';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 1);
      expect(run.out, contains('dart:ffi is reached'));
    });
  });

  group('--forbid', () {
    test('a forbidden prefix reached directly exits 1 and is not followed', () {
      ws.lib('app', 'app.dart', "import 'package:grpc/grpc.dart';\n");
      ws.lib('grpc', 'grpc.dart', "import 'dart:io';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app, '--forbid', 'package:grpc/']);
      expect(run.exitCode, 1);
      expect(
        run.out,
        contains('package:grpc/grpc.dart is reached on the web through:'),
      );
      expect(run.out, contains('app/lib/app.dart'));
      expect(
        run.out,
        isNot(contains('dart:io is reached')),
        reason: 'the prefix is not followed',
      );
    });

    test('a forbidden prefix is recorded before it is resolved', () {
      ws.lib('app', 'app.dart', "import 'package:protobuf/protobuf.dart';\n");
      ws.finish();
      final _Run run = _check(<String>[
        ws.app,
        '--forbid',
        'package:protobuf/',
      ]);
      expect(
        run.exitCode,
        1,
        reason: 'the package config does not know protobuf: ${run.err}',
      );
      expect(run.out, contains('package:protobuf/protobuf.dart is reached'));
    });

    test('a forbidden prefix reached through a conditional import exits 1', () {
      ws.lib(
        'app',
        'app.dart',
        "import 'stub.dart' if (dart.library.js_interop) 'web.dart';\n",
      );
      ws.lib('app', 'stub.dart', '');
      ws.lib('app', 'web.dart', "import 'package:grpc/grpc_web.dart';\n");
      ws.finish();
      final _Run run = _check(<String>[ws.app, '--forbid', 'package:grpc/']);
      expect(run.exitCode, 1);
      expect(run.out, contains('app/lib/web.dart'));
      expect(run.out, contains('package:grpc/grpc_web.dart'));
    });

    test('a forbidden prefix only on the VM branch exits 0', () {
      ws.lib('app', 'app.dart', '''
import 'stub.dart'
    if (dart.library.io) 'io.dart'
    if (dart.library.js_interop) 'web.dart';
''');
      ws.lib('app', 'stub.dart', '');
      ws.lib('app', 'io.dart', "import 'package:grpc/grpc.dart';\n");
      ws.lib('app', 'web.dart', '');
      ws.finish();
      final _Run run = _check(<String>[ws.app, '--forbid', 'package:grpc/']);
      expect(run.exitCode, 0, reason: '${run.out}${run.err}');
    });

    test(
      'the same import is allowed without the flag when the package is known',
      () {
        ws.lib('app', 'app.dart', "import 'package:grpc/grpc.dart';\n");
        ws.lib('grpc', 'grpc.dart', '');
        ws.finish();
        final _Run run = _check(<String>[ws.app]);
        expect(run.exitCode, 0, reason: '${run.out}${run.err}');
      },
    );

    test(
      'a prefix matches by prefix: package:grpc/ does not forbid package:grpc_like/',
      () {
        ws.lib('app', 'app.dart', "import 'package:grpc_like/x.dart';\n");
        ws.lib('grpc_like', 'x.dart', '');
        ws.finish();
        final _Run run = _check(<String>[ws.app, '--forbid', 'package:grpc/']);
        expect(run.exitCode, 0, reason: '${run.out}${run.err}');
      },
    );

    test('the flag is repeatable and dart:io is still checked', () {
      ws.lib(
        'app',
        'app.dart',
        "import 'package:fixnum/fixnum.dart';\nimport 'dart:io';\n",
      );
      ws.finish();
      final _Run run = _check(<String>[
        ws.app,
        '--forbid',
        'package:grpc/',
        '--forbid',
        'package:fixnum/',
      ]);
      expect(run.exitCode, 1);
      expect(run.out, contains('package:fixnum/fixnum.dart is reached'));
      expect(run.out, contains('dart:io is reached'));
    });

    test(
      'a prefix inside a conditional import is read through the branch the web takes',
      () {
        ws.lib('app', 'app.dart', '''
import 'package:protobuf/protobuf.dart'
    if (dart.library.js_interop) 'web.dart';
''');
        ws.lib('app', 'web.dart', '');
        ws.finish();
        final _Run run = _check(<String>[
          ws.app,
          '--forbid',
          'package:protobuf/',
        ]);
        expect(run.exitCode, 0, reason: '${run.out}${run.err}');
      },
    );
  });

  group('arguments and the OK line', () {
    test('the OK line names every forbidden item and every entry', () {
      ws.lib('app', 'app.dart', '');
      ws.lib('app', 'second.dart', '');
      ws.finish();
      final _Run run = _check(<String>[
        ws.app,
        'lib/app.dart',
        'lib/second.dart',
        '--forbid',
        'package:grpc/',
        '--forbid',
        'package:protobuf/',
      ]);
      expect(run.exitCode, 0, reason: '${run.out}${run.err}');
      expect(
        run.out.trim(),
        'OK: lib/app.dart, lib/second.dart of app reach none of dart:io, dart:ffi, '
        'package:grpc/, package:protobuf/ on the web.',
      );
    });

    test(
      'arguments are read left to right: a flag may come first, or between entries',
      () {
        ws.lib('app', 'app.dart', '');
        ws.lib('app', 'second.dart', '');
        ws.finish();
        const String ok =
            'OK: lib/app.dart, lib/second.dart of app reach none of dart:io, dart:ffi, '
            'package:grpc/ on the web.';
        final List<List<String>> orders = <List<String>>[
          <String>[
            '--forbid',
            'package:grpc/',
            ws.app,
            'lib/app.dart',
            'lib/second.dart',
          ],
          <String>[
            ws.app,
            '--forbid',
            'package:grpc/',
            'lib/app.dart',
            'lib/second.dart',
          ],
          <String>[
            ws.app,
            'lib/app.dart',
            '--forbid',
            'package:grpc/',
            'lib/second.dart',
          ],
          <String>[
            ws.app,
            'lib/app.dart',
            'lib/second.dart',
            '--forbid',
            'package:grpc/',
          ],
        ];
        for (final List<String> order in orders) {
          final _Run run = _check(order);
          expect(run.exitCode, 0, reason: '$order: ${run.out}${run.err}');
          expect(run.out.trim(), ok, reason: '$order');
        }
      },
    );

    test(
      'the first argument that is not a flag is the package, whatever comes before it',
      () {
        ws.lib('app', 'app.dart', "import 'dart:io';\n");
        ws.finish();
        final _Run run = _check(<String>['--forbid', 'package:grpc/', ws.app]);
        expect(run.exitCode, 1);
        expect(run.out, contains('dart:io is reached'));
      },
    );

    test('an entry other than the default is the one that is checked', () {
      ws.lib('app', 'app.dart', '');
      ws.lib('app', 'other.dart', "import 'dart:io';\n");
      ws.finish();
      expect(_check(<String>[ws.app]).exitCode, 0);
      expect(_check(<String>[ws.app, 'lib/other.dart']).exitCode, 1);
    });
  });

  group('usage errors exit 2', () {
    test('no argument', () {
      final _Run run = _check(<String>[]);
      expect(run.exitCode, 2);
      expect(run.err, contains('Usage:'));
    });

    test('only flags', () {
      final _Run run = _check(<String>['--forbid', 'package:grpc/']);
      expect(run.exitCode, 2);
      expect(run.err, contains('Usage:'));
    });

    test('--forbid without a value', () {
      ws.lib('app', 'app.dart', '');
      ws.finish();
      expect(_check(<String>[ws.app, '--forbid']).exitCode, 2);
    });

    test('--forbid with an empty value', () {
      ws.lib('app', 'app.dart', '');
      ws.finish();
      expect(_check(<String>[ws.app, '--forbid', '']).exitCode, 2);
    });

    test('an unknown flag', () {
      ws.lib('app', 'app.dart', '');
      ws.finish();
      expect(_check(<String>[ws.app, '--nope']).exitCode, 2);
    });

    test('a directory without pubspec.yaml', () {
      final _Run run = _check(<String>[ws.root.path]);
      expect(run.exitCode, 2);
      expect(run.err, contains('has no pubspec.yaml'));
    });

    test('an entry that does not exist', () {
      ws.lib('app', 'app.dart', '');
      ws.finish();
      final _Run run = _check(<String>[ws.app, 'lib/missing.dart']);
      expect(run.exitCode, 2);
      expect(run.err, contains('does not exist'));
    });

    test('no package config: it says to run pub get', () {
      ws.lib('app', 'app.dart', '');
      ws.finish(packageConfig: false);
      final _Run run = _check(<String>[ws.app]);
      expect(run.exitCode, 2);
      expect(run.err, contains('dart pub get'));
    });

    test(
      'an import of a package the config does not know, without --forbid',
      () {
        ws.lib('app', 'app.dart', "import 'package:unknown/unknown.dart';\n");
        ws.finish();
        final _Run run = _check(<String>[ws.app]);
        expect(run.exitCode, 2);
        expect(run.err, contains('package config does not know'));
      },
    );
  });

  test('this package passes its own web check', () {
    // The package config is here, or at the root of a pub workspace.
    Directory dir = Directory.current.absolute;
    while (!File('${dir.path}/.dart_tool/package_config.json').existsSync()) {
      if (dir.parent.path == dir.path) {
        fail('Run `dart pub get` in this package first.');
      }
      dir = dir.parent;
    }
    final _Run run = _check(<String>[
      '.',
      'lib/firebase_data_connect_dart.dart',
      'lib/flutterfire.dart',
      '--forbid',
      'package:grpc/',
      '--forbid',
      'package:protobuf/',
      '--forbid',
      'package:fixnum/',
    ]);
    expect(run.exitCode, 0, reason: '${run.out}${run.err}');
    expect(
      run.out.trim(),
      'OK: lib/firebase_data_connect_dart.dart, lib/flutterfire.dart of '
      'firebase_data_connect_dart reach none of dart:io, dart:ffi, package:grpc/, '
      'package:protobuf/, package:fixnum/ on the web.',
    );
  });
}
