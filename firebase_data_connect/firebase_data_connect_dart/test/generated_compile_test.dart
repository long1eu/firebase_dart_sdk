// Generated code compiles (see docs/data_connect_decisions.md, D10 and D11): each output of the Data Connect
// generator in fixtures/generated is copied to a temporary application, rewritten with `rewrite_generated`,
// given a pubspec with path dependencies on this package and path overrides for the three internal
// packages, resolved offline and analyzed with `--fatal-infos`.
//
// `plain` and `cache` are also analyzed, as the generator wrote them, against fixtures/stub_runtime,
// a package named `firebase_data_connect` that declares exactly what generated code uses: the
// inventory of the spec (3.8) is complete when the code compiles against both.
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

const Timeout _slow = Timeout(Duration(minutes: 5));

const String _foundation = "import 'package:flutter/foundation.dart';";
const String _meta = "import 'package:meta/meta.dart';";

/// This package (the working directory of `dart test`), as an absolute path.
final String _package = Directory.current.absolute.path;

/// The repository root, two levels above the package.
final String _root = Directory('../..').absolute.resolveSymbolicLinksSync();

String get _overrides =>
    '''
dependency_overrides:
  _firebase_transport_dart:
    path: '$_root/firebase_core/_firebase_transport_dart'
  _firebase_transport_grpc_dart:
    path: '$_root/firebase_core/_firebase_transport_grpc_dart'
  firebase_app_dart:
    path: '$_root/firebase_core/firebase_app_dart'
''';

String _pubspec(String dependencies) =>
    '''
name: generated_app
description: A generated connector, compiled by generated_compile_test.dart.
publish_to: none

environment:
  sdk: ^3.8.0

dependencies:
$dependencies  meta: ^1.11.0

$_overrides''';

/// The application that depends on this package.
String get _ownPubspec =>
    _pubspec("  firebase_data_connect_dart:\n    path: '$_package'\n");

/// The application that depends on the stub runtime.
String get _stubPubspec => _pubspec(
  "  firebase_data_connect:\n    path: '$_package/fixtures/stub_runtime'\n",
);

/// Copies the Dart files of fixtures/generated/[name] to `lib/` of [app].
void _copyFixture(String name, Directory app) {
  final Directory source = Directory('fixtures/generated/$name');
  expect(source.existsSync(), isTrue, reason: '${source.path} is missing');
  final Directory lib = Directory('${app.path}/lib')
    ..createSync(recursive: true);
  int copied = 0;
  for (final FileSystemEntity entity in source.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      final String relative = entity.path.substring(source.path.length + 1);
      final File target = File('${lib.path}/$relative')
        ..parent.createSync(recursive: true);
      target.writeAsStringSync(entity.readAsStringSync());
      copied++;
    }
  }
  expect(copied, greaterThan(0), reason: 'no Dart file in ${source.path}');
}

/// The runtime of the stub has no `package:flutter`: the one `foundation.dart` import (the generator
/// uses only `@immutable` from it) becomes `package:meta/meta.dart`, repeats removed. The
/// `firebase_data_connect` import stays as the generator wrote it.
void _swapFoundationForMeta(Directory app) {
  for (final FileSystemEntity entity in Directory(
    '${app.path}/lib',
  ).listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) {
      continue;
    }
    final Set<String> seen = <String>{};
    final List<String> lines = <String>[];
    for (final String line in entity.readAsStringSync().split('\n')) {
      final String swapped = line.trim() == _foundation ? _meta : line;
      if (swapped.trimLeft().startsWith('import ') &&
          !seen.add(swapped.trim())) {
        continue;
      }
      lines.add(swapped);
    }
    entity.writeAsStringSync(lines.join('\n'));
  }
}

ProcessResult _dart(Directory app, List<String> arguments) => Process.runSync(
  Platform.resolvedExecutable,
  arguments,
  workingDirectory: app.path,
);

String _described(ProcessResult result) => '${result.stdout}\n${result.stderr}';

/// Resolves [app] offline and analyzes it; fails the test with the output when either fails.
void _resolveAndAnalyze(Directory app) {
  final ProcessResult get = _dart(app, <String>['pub', 'get', '--offline']);
  expect(
    get.exitCode,
    0,
    reason: 'dart pub get --offline failed:\n${_described(get)}',
  );
  final ProcessResult analyze = _dart(app, <String>[
    'analyze',
    '--fatal-infos',
  ]);
  expect(
    analyze.exitCode,
    0,
    reason: 'dart analyze --fatal-infos failed:\n${_described(analyze)}',
  );
  expect('${analyze.stdout}', contains('No issues found!'));
}

void main() {
  late Directory app;

  setUp(() {
    app = Directory.systemTemp.createTempSync('generated_compile_test_');
  });

  tearDown(() => app.deleteSync(recursive: true));

  group('rewritten, against firebase_data_connect_dart', () {
    for (final String name in <String>['plain', 'cache', 'ffgen']) {
      test(
        'fixtures/generated/$name compiles after rewrite_generated',
        () {
          _copyFixture(name, app);
          File('${app.path}/pubspec.yaml').writeAsStringSync(_ownPubspec);
          final ProcessResult rewrite = _dart(app, <String>[
            '$_package/bin/rewrite_generated.dart',
            'lib',
          ]);
          expect(rewrite.exitCode, 0, reason: _described(rewrite));
          _resolveAndAnalyze(app);
        },
        timeout: _slow,
      );
    }

    test(
      'the unrewritten fixtures do not compile against it (the rewrite matters)',
      () {
        _copyFixture('plain', app);
        File('${app.path}/pubspec.yaml').writeAsStringSync(_ownPubspec);
        final ProcessResult get = _dart(app, <String>[
          'pub',
          'get',
          '--offline',
        ]);
        expect(get.exitCode, 0, reason: _described(get));
        final ProcessResult analyze = _dart(app, <String>['analyze']);
        expect(analyze.exitCode, isNot(0));
        expect('${analyze.stdout}', contains('uri_does_not_exist'));
      },
      timeout: _slow,
    );
  });

  group('as generated, against fixtures/stub_runtime', () {
    for (final String name in <String>['plain', 'cache']) {
      test(
        'fixtures/generated/$name compiles against the stub (completeness of the inventory)',
        () {
          _copyFixture(name, app);
          _swapFoundationForMeta(app);
          File('${app.path}/pubspec.yaml').writeAsStringSync(_stubPubspec);
          _resolveAndAnalyze(app);
        },
        timeout: _slow,
      );
    }

    test(
      'the stub declares every name of the inventory, with bodies that throw',
      () {
        final String stub = File(
          'fixtures/stub_runtime/lib/firebase_data_connect.dart',
        ).readAsStringSync();
        for (final String name in <String>[
          'class AnyValue',
          'class CacheSettings',
          'enum CacheStorage',
          'enum CallerSDKType',
          'class ConnectorConfig',
          'class FirebaseDataConnect',
          'class MutationRef',
          'class Optional<T>',
          'enum OptionalState',
          'class OperationResult',
          'enum QueryFetchPolicy',
          'class QueryRef',
          'class QueryResult',
          'class Timestamp',
          'typedef Deserializer',
          'typedef Serializer',
          'dynamic defaultSerializer(',
          'String emptySerializer(',
          'DynamicDeserializer<List<T>> listDeserializer<T>(',
          'DynamicSerializer<List<T>> listSerializer<T>(',
          'T nativeFromJson<T>(',
          'dynamic nativeToJson<T>(',
        ]) {
          expect(stub, contains(name), reason: name);
        }
        expect(
          RegExp('UnimplementedError').allMatches(stub).length,
          greaterThan(20),
          reason: 'every body of the stub throws',
        );
      },
    );

    test('the stub declares exactly the inventory and the types its '
        'signatures name, nothing more', () {
      final String stub = File(
        'fixtures/stub_runtime/lib/firebase_data_connect.dart',
      ).readAsStringSync();
      final Set<String> declared = <String>{
        for (final RegExpMatch match in RegExp(
          r'^(?:abstract\s+)?(?:class|enum|typedef)\s+(\w+)',
          multiLine: true,
        ).allMatches(stub))
          match.group(1)!,
        for (final RegExpMatch match in RegExp(
          r'^[A-Za-z][\w<>?, ]*\s(\w+)(?:<\w+>)?\(',
          multiLine: true,
        ).allMatches(stub))
          match.group(1)!,
      };
      expect(declared, <String>{
        // The inventory of the runtime contract for generated code.
        'AnyValue',
        'CacheSettings',
        'CacheStorage',
        'CallerSDKType',
        'ConnectorConfig',
        'Deserializer',
        'FirebaseDataConnect',
        'MutationRef',
        'Optional',
        'OptionalState',
        'OperationResult',
        'QueryFetchPolicy',
        'QueryRef',
        'QueryResult',
        'Serializer',
        'Timestamp',
        'defaultSerializer',
        'emptySerializer',
        'listDeserializer',
        'listSerializer',
        'nativeFromJson',
        'nativeToJson',
        // Named by the signatures of the inventory.
        'DataSource',
        'DynamicDeserializer',
        'DynamicSerializer',
        'OperationRef',
      });
    });
  });
}
