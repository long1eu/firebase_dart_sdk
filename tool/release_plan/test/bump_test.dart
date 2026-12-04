import 'package:release_plan/bump.dart';
import 'package:release_plan/release_plan.dart';
import 'package:test/test.dart';

/// A working tree in memory.
class FakeTree implements WorkingTree {
  FakeTree(this.files);

  final Map<String, String> files;

  @override
  List<String> list() => files.keys.toList()..sort();

  @override
  String? read(String path) => files[path];

  @override
  void write(String path, String content) => files[path] = content;
}

/// `core_dart` 0.4.4 with a version constant and a client version, `auth_dart` that depends on it,
/// a standalone Flutter example with a dev dependency on it in the long form and path overrides,
/// an example that takes core_dart from pub.dev, and an unrelated package.
FakeTree repo({
  String changelog =
      '# core\n\n## Unreleased\n\n- Fixed.\n\n## 0.4.4\n\n- Old.\n',
}) => FakeTree(<String, String>{
  'pubspec.yaml': 'name: workspace\nworkspace:\n  - core/core_dart\n',
  'core/core_dart/pubspec.yaml':
      'name: core_dart\nversion: 0.4.4 # the version\nresolution: workspace\n\n'
      'dependencies:\n  meta: ^1.11.0\n',
  'core/core_dart/CHANGELOG.md': changelog,
  'core/core_dart/lib/src/version.dart':
      "// 0.4.4\nconst String packageVersion = '0.4.4';\n",
  'core/core_dart/lib/src/client.dart':
      "class C {\n  static const String clientVersion = 'Dart/DartCore/0.4.4/FirebaseCore-dart';\n"
      "  static const String other = '0.4.4';\n}\n",
  'auth/auth_dart/pubspec.yaml':
      'name: auth_dart\nversion: 0.2.0\nresolution: workspace\n\ndependencies:\n  core_dart: ^0.4.2\n'
      "  meta: ^1.11.0\n\ndev_dependencies:\n  test: ^1.25.0\n  other_dart: '>=0.1.0 <0.3.0'\n",
  'auth/auth_flutter/example/pubspec.yaml':
      'name: example\npublish_to: none\n\ndependencies:\n  flutter:\n    sdk: flutter\n\n'
      'dev_dependencies:\n  core_dart:\n    version: ^0.4.0\n  other_dart: ^0.1.0\n',
  'other/other_dart/pubspec.yaml': 'name: other_dart\nversion: 0.1.0\n',
  'auth/auth_flutter/example/pubspec_overrides.yaml':
      'dependency_overrides:\n  core_dart:\n    path: ../../../core/core_dart\n'
      '  other_dart:\n    path: ../../../other/other_dart\n',
  // A published package without an override: raised all the same.
  'id/id_flutter/pubspec.yaml':
      'name: id_flutter\nversion: 0.1.0\n\ndependencies:\n  core_dart: ^0.4.4\n',
  // Takes the packages from pub.dev on purpose.
  'examples/playground/pubspec.yaml':
      'name: playground\npublish_to: none\n\ndependencies:\n  core_dart: ^0.4.0\n'
      '\ndependency_overrides:\n  other_dart:\n    path: ../../other/other_dart\n',
});

BumpTarget core(String version) =>
    BumpTarget('core_dart', 'core/core_dart', version, <String>{'0.4.4'});

void main() {
  test('a fix: version, CHANGELOG and constants; dependents still match', () {
    final FakeTree tree = repo();
    final BumpReport report = bump(tree, <BumpTarget>[core('0.4.5')]);
    expect(
      tree.files['core/core_dart/pubspec.yaml'],
      startsWith('name: core_dart\nversion: 0.4.5 # the version\n'),
    );
    expect(
      tree.files['core/core_dart/CHANGELOG.md'],
      '# core\n\n## 0.4.5\n\n- Fixed.\n\n## 0.4.4\n\n- Old.\n',
    );
    expect(
      tree.files['core/core_dart/lib/src/version.dart'],
      "// 0.4.4\nconst String packageVersion = '0.4.5';\n",
    );
    expect(
      tree.files['core/core_dart/lib/src/client.dart'],
      contains("'Dart/DartCore/0.4.5/FirebaseCore-dart'"),
    );
    // Not a version constant.
    expect(
      tree.files['core/core_dart/lib/src/client.dart'],
      contains("other = '0.4.4'"),
    );
    expect(report.changes.keys, <String>[
      'core/core_dart/pubspec.yaml',
      'core/core_dart/CHANGELOG.md',
      'core/core_dart/lib/src/client.dart',
      'core/core_dart/lib/src/version.dart',
    ]);
    expect(report.warnings, isEmpty);
    expect('$report', contains('version 0.4.4 -> 0.4.5'));
  });

  test('a breaking bump raises the dependents that do not allow it', () {
    final FakeTree tree = repo();
    final BumpReport report = bump(tree, <BumpTarget>[
      core('0.5.0'),
      BumpTarget('other_dart', 'other/other_dart', '0.3.0', <String>{'0.1.0'}),
    ]);
    expect(
      tree.files['auth/auth_dart/pubspec.yaml'],
      contains('  core_dart: ^0.5.0\n'),
    );
    expect(
      tree.files['auth/auth_dart/pubspec.yaml'],
      contains("  other_dart: '>=0.3.0 <0.4.0'\n"),
    );
    expect(
      tree.files['auth/auth_flutter/example/pubspec.yaml'],
      contains('  core_dart:\n    version: ^0.5.0\n  other_dart: ^0.3.0\n'),
    );
    expect(report.changes['auth/auth_dart/pubspec.yaml'], <String>[
      'dependencies: core_dart ^0.4.2 -> ^0.5.0',
      "dev_dependencies: other_dart '>=0.1.0 <0.3.0' -> '>=0.3.0 <0.4.0'",
    ]);
    // other_dart has no CHANGELOG.
    expect(
      report.warnings.single,
      contains('other_dart: no other/other_dart/CHANGELOG.md'),
    );
  });

  test('a constraint already behind the old version is left as is', () {
    final FakeTree tree = repo();
    tree.files['auth/auth_dart/pubspec.yaml'] = tree
        .files['auth/auth_dart/pubspec.yaml']!
        .replaceFirst('core_dart: ^0.4.2', 'core_dart: ^0.3.0');
    final BumpReport report = bump(tree, <BumpTarget>[core('0.4.5')]);
    expect(report.changes.containsKey('auth/auth_dart/pubspec.yaml'), isFalse);
    expect(
      report.warnings.single,
      'auth/auth_dart/pubspec.yaml: dependencies core_dart ^0.3.0 allows neither 0.4.5 nor '
      '0.4.4; left as is',
    );
  });

  test(
    'an unpublished dependent that takes the package from pub.dev is only named',
    () {
      final FakeTree tree = repo();
      final String before = tree.files['examples/playground/pubspec.yaml']!;
      final BumpReport report = bump(tree, <BumpTarget>[core('0.5.0')]);
      expect(tree.files['examples/playground/pubspec.yaml'], before);
      expect(report.notes, <String>[
        'examples/playground/pubspec.yaml: dependencies core_dart ^0.4.0 left as is: it takes '
            'core_dart from pub.dev (no workspace, no path override)',
      ]);
      expect('$report', contains('note: examples/playground/pubspec.yaml'));
      // The member and the example with a path override still move.
      expect(
        tree.files['auth/auth_dart/pubspec.yaml'],
        contains('core_dart: ^0.5.0'),
      );
      expect(
        tree.files['auth/auth_flutter/example/pubspec.yaml'],
        contains('version: ^0.5.0'),
      );
      expect(
        tree.files['id/id_flutter/pubspec.yaml'],
        contains('core_dart: ^0.5.0'),
      );
    },
  );

  test('idempotent: the second run changes nothing', () {
    final FakeTree tree = repo();
    bump(tree, <BumpTarget>[core('0.5.0')]);
    final Map<String, String> once = Map<String, String>.of(tree.files);
    final BumpReport again = bump(tree, <BumpTarget>[core('0.5.0')]);
    expect(again.isEmpty, isTrue);
    expect(tree.files, once);
    expect('$again', contains('Nothing to change'));
  });

  test('no Unreleased section: a placeholder and a warning, every time', () {
    final FakeTree tree = repo(changelog: '# core\n\n## 0.4.4\n\n- Old.\n');
    final BumpReport report = bump(tree, <BumpTarget>[core('0.4.5')]);
    expect(
      tree.files['core/core_dart/CHANGELOG.md'],
      '# core\n\n## 0.4.5\n\n$changelogPlaceholder\n\n## 0.4.4\n\n- Old.\n',
    );
    expect(report.warnings.single, contains('needs a real one'));
    final BumpReport again = bump(tree, <BumpTarget>[core('0.4.5')]);
    expect(again.isEmpty, isTrue);
    expect(again.warnings.single, contains('needs a real one'));
  });

  test('"## <version> (unreleased)" is the section to rename', () {
    final FakeTree tree = repo(
      changelog: '## 0.4.5 (unreleased)\n\n- Fixed.\n\n## 0.4.4\n\n- Old.\n',
    );
    final BumpReport report = bump(tree, <BumpTarget>[core('0.4.5')]);
    expect(
      tree.files['core/core_dart/CHANGELOG.md'],
      '## 0.4.5\n\n- Fixed.\n\n## 0.4.4\n\n- Old.\n',
    );
    expect(report.warnings, isEmpty);
    expect(bump(tree, <BumpTarget>[core('0.4.5')]).isEmpty, isTrue);
  });

  test('a published dependent whose constraint is raised gets a patch bump', () {
    final FakeTree tree = repo();
    tree.files['auth/auth_dart/CHANGELOG.md'] =
        '## Unreleased\n\n- Faster.\n\n## 0.2.0\n\n- First.\n';
    tree.files['auth/auth_dart/lib/src/version.dart'] =
        "const String packageVersion = '0.2.0';\n";
    tree.files['id/id_flutter/CHANGELOG.md'] = '## 0.1.0\n\n- First.\n';
    const Map<String, String> released = <String, String>{
      'core_dart': '0.4.4',
      'auth_dart': '0.2.0',
      'id_flutter': '0.1.0',
    };
    final BumpReport report = bump(tree, <BumpTarget>[
      core('0.5.0'),
    ], released: released);
    expect(
      tree.files['auth/auth_dart/pubspec.yaml'],
      startsWith('name: auth_dart\nversion: 0.2.1\n'),
    );
    expect(
      tree.files['auth/auth_dart/CHANGELOG.md'],
      '## 0.2.1\n\n- Requires core_dart ^0.5.0.\n- Faster.\n\n## 0.2.0\n\n- First.\n',
    );
    expect(
      tree.files['auth/auth_dart/lib/src/version.dart'],
      "const String packageVersion = '0.2.1';\n",
    );
    expect(
      tree.files['id/id_flutter/CHANGELOG.md'],
      '## 0.1.1\n\n- Requires core_dart ^0.5.0.\n\n## 0.1.0\n\n- First.\n',
    );
    expect(report.dependentBumps, <String>[
      'auth_dart 0.2.1: Requires core_dart ^0.5.0.',
      'id_flutter 0.1.1: Requires core_dart ^0.5.0.',
    ]);
    expect('$report', contains('Patch bumps of published dependents'));
    // The unpublished example is raised (it overrides by path) but not bumped.
    expect(
      tree.files['auth/auth_flutter/example/pubspec.yaml'],
      contains('version: ^0.5.0'),
    );
    expect(
      report.warnings.where((String w) => w.contains('placeholder')),
      isEmpty,
    );
    final Map<String, String> once = Map<String, String>.of(tree.files);
    expect(
      bump(tree, <BumpTarget>[core('0.5.0')], released: released).isEmpty,
      isTrue,
    );
    expect(tree.files, once);
  });

  test('a CHANGELOG already at the version is left alone', () {
    final FakeTree tree = repo(
      changelog: '## 0.4.5\n\n- Fixed.\n\n## 0.4.4\n\n- Old.\n',
    );
    final BumpReport report = bump(tree, <BumpTarget>[core('0.4.5')]);
    expect(report.changes.containsKey('core/core_dart/CHANGELOG.md'), isFalse);
    expect(report.warnings, isEmpty);
  });

  group('targets', () {
    PackagePlan plan(String name, String pub, String? suggested) => PackagePlan(
      package: Package(name, 'f/$name', pub),
      pubVersion: pub,
      base: 'c0',
      baseKind: BaseKind.tag,
      changed: suggested == null
          ? const <String>[]
          : <String>['f/$name/lib/x.dart'],
      suggested: suggested,
    );
    final Plan p = Plan('HEAD', <PackagePlan>[
      plan('a', '0.1.0', '0.1.1'),
      plan('b', '0.2.0', null),
    ], const <Skipped>[]);

    test('every changed package by default', () {
      final List<BumpTarget> t = bumpTargets(p, const <String>[]);
      expect(
        t.map((BumpTarget t) => '${t.name} ${t.version} ${t.oldVersions}'),
        <String>['a 0.1.1 {0.1.0}'],
      );
    });

    test('named packages, with a version or the suggested one', () {
      expect(
        bumpTargets(p, <String>[
          'b=0.3.0',
          'a',
        ]).map((BumpTarget t) => '${t.name} ${t.version}'),
        <String>['b 0.3.0', 'a 0.1.1'],
      );
      expect(
        () => bumpTargets(p, <String>['b']),
        throwsA(
          isA<ReleasePlanException>().having(
            (ReleasePlanException e) => e.message,
            'message',
            contains('give the version: b=<version>'),
          ),
        ),
      );
      expect(
        () => bumpTargets(p, <String>['zz']),
        throwsA(isA<ReleasePlanException>()),
      );
      expect(
        () => bumpTargets(p, <String>['a=1.0']),
        throwsA(isA<ReleasePlanException>()),
      );
    });
  });
}
