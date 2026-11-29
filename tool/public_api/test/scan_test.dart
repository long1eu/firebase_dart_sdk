import 'dart:io';

import 'package:check_public_api/scan.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  final String script = p.absolute('bin', 'check_public_api.dart');
  late final String fixture;

  // The fixture is copied out of tool/public_api: its analysis_options excludes test/fixture, and an
  // excluded directory has no analysis context.
  setUpAll(() {
    final Directory copy = Directory.systemTemp.createTempSync('api_fixture');
    addTearDown(() => copy.deleteSync(recursive: true));
    fixture = copy.path;
    final String source = p.absolute('test', 'fixture');
    for (final FileSystemEntity e in Directory(
      source,
    ).listSync(recursive: true)) {
      if (e is! File || e.path.contains('.dart_tool')) {
        continue;
      }
      final File target = File(
        p.join(fixture, p.relative(e.path, from: source)),
      );
      target.parent.createSync(recursive: true);
      e.copySync(target.path);
    }
    final ProcessResult r = Process.runSync('dart', <String>[
      'pub',
      'get',
    ], workingDirectory: fixture);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });

  test('reports each kind of exposure once and nothing else', () async {
    final List<String> keys = (await scanPackage(
      fixture,
      'api_fixture',
    )).map((Violation v) => v.key).toList();
    expect(
      keys,
      <String>[
        'api_fixture|Bad.accepts(callback)|internal-type:InternalState',
        'api_fixture|Bad.internal|internal-ctor',
        'api_fixture|Bad.leaks|internal-type:InternalState',
        'api_fixture|Bad.peek|visible-for-testing',
        'api_fixture|Bad.plumbing|internal-annotation',
        'api_fixture|Bad.seam|visible-for-testing',
        'api_fixture|Bad.takes(clock)|visible-for-testing',
        'api_fixture|Bad.field|internal-annotation',
        'api_fixture|Child|internal-type:InternalState',
        'api_fixture|ClockX.tick|internal-annotation',
        'api_fixture|InternalHelper|internal-type:InternalHelper',
        'api_fixture|InternalState|internal-type:InternalState',
        'api_fixture|Marked|internal-annotation',
        'api_fixture|StateFn|internal-type:InternalState',
        'api_fixture|helper|visible-for-testing',
        'api_fixture|makeHelper|internal-type:InternalHelper',
        'api_fixture|topLevel|internal-type:InternalState',
      ]..sort(),
    );
  });

  test('the test seam constructors are not findings', () async {
    final List<Violation> found = await scanPackage(fixture, 'api_fixture');
    expect(found.where((Violation v) => v.path.startsWith('Clean')), isEmpty);
  });

  test('isTestSeam', () {
    expect(isTestSeam('test'), isTrue);
    expect(isTestSeam('forTesting'), isTrue);
    expect(isTestSeam('internal'), isFalse);
    expect(isTestSeam(null), isFalse);
  });

  group('command line', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('api_scan'));
    tearDown(() => tmp.deleteSync(recursive: true));

    ProcessResult run(List<String> args) =>
        Process.runSync('dart', <String>[script, '--no-pub-get', ...args]);

    test('fails on findings that the allow-list does not record', () {
      final File list = File(p.join(tmp.path, 'allow.txt'))
        ..writeAsStringSync('# none\n');
      final ProcessResult r = run(<String>['--allowlist', list.path, fixture]);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('api_fixture|Bad.internal|internal-ctor'));
    });

    test('passes once the findings are recorded, fails on a new one', () {
      final File list = File(p.join(tmp.path, 'allow.txt'));
      expect(
        run(<String>['--update', '--allowlist', list.path, fixture]).exitCode,
        0,
      );
      expect(run(<String>['--allowlist', list.path, fixture]).exitCode, 0);

      final List<String> lines = list.readAsLinesSync()
        ..removeWhere((String l) => l.contains('Bad.internal'));
      list.writeAsStringSync(lines.join('\n'));
      final ProcessResult r = run(<String>['--allowlist', list.path, fixture]);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('Bad.internal'));
    });

    test('a stale line fails and asks for --update', () {
      final File list = File(p.join(tmp.path, 'allow.txt'));
      run(<String>['--update', '--allowlist', list.path, fixture]);
      list.writeAsStringSync(
        '${list.readAsStringSync()}api_fixture|Gone|internal-ctor\n',
      );
      final ProcessResult r = run(<String>['--allowlist', list.path, fixture]);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('api_fixture|Gone|internal-ctor'));
      expect('${r.stderr}', contains('--update'));
    });

    test('an analyzer error under lib/ fails closed', () async {
      final File broken = File(p.join(fixture, 'lib', 'src', 'broken.dart'))
        ..writeAsStringSync('NoSuchType f() => throw 0;\n');
      addTearDown(broken.deleteSync);
      await expectLater(
        scanPackage(fixture, 'api_fixture'),
        throwsA(
          isA<ScanException>().having(
            (ScanException e) => e.problems.single,
            'problem',
            contains('lib/src/broken.dart:1'),
          ),
        ),
      );
      final File list = File(p.join(tmp.path, 'allow.txt'))
        ..writeAsStringSync('');
      final ProcessResult r = run(<String>['--allowlist', list.path, fixture]);
      expect(r.exitCode, 3);
      expect('${r.stderr}', contains('broken.dart'));
      // --update writes nothing either.
      run(<String>['--update', '--allowlist', list.path, fixture]);
      expect(list.readAsStringSync(), isEmpty);
    });

    test('a failing dart pub get fails closed', () {
      final Directory pkg = Directory(p.join(tmp.path, 'unresolvable'))
        ..createSync();
      File(p.join(pkg.path, 'pubspec.yaml')).writeAsStringSync(
        'name: unresolvable\n'
        'environment:\n  sdk: ^3.11.0\n'
        'dependencies:\n  missing:\n    path: ../does_not_exist\n',
      );
      Directory(p.join(pkg.path, 'lib')).createSync();
      final ProcessResult r = Process.runSync('dart', <String>[
        script,
        '--allowlist',
        p.join(tmp.path, 'allow.txt'),
        pkg.path,
      ]);
      expect(r.exitCode, 3);
      expect('${r.stderr}', contains('dart pub get failed'));
    });
  });
}
