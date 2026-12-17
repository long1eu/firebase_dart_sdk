import 'dart:convert';

import 'package:release_plan/release_plan.dart';
import 'package:release_plan/release_round.dart';
import 'package:test/test.dart';

/// Two commits: `c0`, where every package was released (and tagged), and `c1`, the round's target.
class FakeRoundGit implements RoundGit {
  FakeRoundGit(this.released, this.target);

  final Map<String, String> released;
  final Map<String, String> target;
  final Map<String, String> tags = <String, String>{};
  final Map<String, String> remoteTags = <String, String>{};
  final List<String> pushed = <String>[];
  void Function(String tag)? onPush;

  Map<String, String> _at(String ref) => switch (ref) {
    'c0' => released,
    'c1' || 'HEAD' || 'origin/main' => target,
    _ => throw StateError('unknown ref $ref'),
  };

  @override
  Future<void> fetch() async {}

  @override
  Future<String> resolve(String ref) async {
    _at(ref);
    return ref == 'c0' ? 'c0' : 'c1';
  }

  @override
  Future<bool> isAncestor(String commit, String ref) async => true;

  @override
  Future<String?> remoteTagCommit(String tag) async => remoteTags[tag];

  @override
  Future<void> pushTag(String tag, String commit) async {
    pushed.add(tag);
    remoteTags[tag] = commit;
    onPush?.call(tag);
  }

  @override
  Future<List<GrepHit>> grep(String ref, String pattern, String path) async {
    final RegExp re = RegExp(pattern.replaceAll('[[:space:]]', r'\s'));
    final Map<String, String> files = _at(ref);
    return <GrepHit>[
      for (final String f in files.keys.toList()..sort())
        if (f.startsWith('$path/'))
          for (final (int i, String line) in files[f]!.split('\n').indexed)
            if (re.hasMatch(line)) (path: f, line: i + 1, text: line),
    ];
  }

  @override
  Future<List<String>> listFiles(String ref) async => _at(ref).keys.toList();

  @override
  Future<String?> show(String ref, String path) async => _at(ref)[path];

  @override
  Future<List<int>?> showBytes(String ref, String path) async =>
      switch (_at(ref)[path]) {
        final String s => utf8.encode(s),
        null => null,
      };

  @override
  Future<String?> tagCommit(String tag) async => tags[tag];

  @override
  Future<List<String>> versionLineCommits(String ref, String path) async =>
      const <String>[];

  @override
  Future<List<String>> changedFiles(
    String base,
    String ref,
    List<String> paths,
  ) async {
    final Map<String, String> a = _at(base);
    final Map<String, String> b = _at(ref);
    bool under(String f) =>
        paths.any((String p) => f == p || f.startsWith('$p/'));
    return (<String>{
      ...a.keys,
      ...b.keys,
    }.where((String f) => under(f) && a[f] != b[f])).toList()..sort();
  }
}

/// pub.dev: the published versions of each package.
class FakePub implements PubVersions {
  FakePub(this.published);

  final Map<String, List<String>> published;

  @override
  Future<String?> latestVersion(String package) async =>
      published[package]?.last;

  @override
  Future<List<String>?> versions(String package) async =>
      published[package] == null ? null : List<String>.of(published[package]!);

  /// Retracted versions, by package.
  final Map<String, Set<String>> retracted = <String, Set<String>>{};

  @override
  Future<Set<String>> retractedVersions(String package) async =>
      retracted[package] ?? const <String>{};
}

/// pub.dev's archives: every version is the package as it is at `c0`.
class FakeArchives implements PubArchives {
  FakeArchives(this.git);

  final FakeRoundGit git;

  @override
  Future<Map<String, List<int>>?> files(String package, String version) async =>
      <String, List<int>>{
        for (final MapEntry<String, String> e in git.released.entries)
          if (e.key.startsWith('f/$package/'))
            e.key.substring('f/$package/'.length): utf8.encode(e.value),
      };
}

/// GitHub: CI passed on c1 unless [ci] says otherwise; a pushed tag gets a run that goes through
/// [statuses] (one per look) and ends with the conclusion of [conclusions] (default success).
class FakeGitHub implements GitHub {
  WorkflowRun? ci = WorkflowRun(
    id: 1,
    status: 'completed',
    conclusion: 'success',
    url: 'https://ci/1',
    headSha: 'c1',
  );
  final Map<String, List<WorkflowRun>> runs = <String, List<WorkflowRun>>{};
  final Map<int, List<WorkflowRun>> _script = <int, List<WorkflowRun>>{};
  final Map<String, String> conclusions = <String, String>{};

  /// The failed-step log of a run, by tag.
  final Map<String, String> logs = <String, String>{};
  final Map<int, String> _tagOf = <int, String>{};
  int _next = 100;

  /// Starts a run for [tag] at [commit].
  WorkflowRun start(String tag, String commit) {
    final int id = _next++;
    WorkflowRun at(String status, [String conclusion = '']) => WorkflowRun(
      id: id,
      status: status,
      conclusion: conclusion,
      url: 'https://run/$id',
      headSha: commit,
      headBranch: tag,
    );
    _tagOf[id] = tag;
    final WorkflowRun first = at('queued');
    runs.putIfAbsent(tag, () => <WorkflowRun>[]).insert(0, first);
    _script[id] = <WorkflowRun>[
      at('in_progress'),
      at('completed', conclusions[tag] ?? 'success'),
    ];
    return first;
  }

  @override
  Future<WorkflowRun?> ciRun(String commit) async =>
      ci?.headSha == commit ? ci : null;

  @override
  Future<List<WorkflowRun>> publishRuns(String tag) async =>
      runs[tag] ?? const <WorkflowRun>[];

  @override
  Future<String> failedLog(int id) async => logs[_tagOf[id]] ?? '';

  @override
  Future<WorkflowRun> run(int id) async {
    final List<WorkflowRun> s = _script[id]!;
    return s.length > 1 ? s.removeAt(0) : s.first;
  }
}

class FakeClock implements Clock {
  DateTime _now = DateTime.utc(2026);

  @override
  DateTime now() => _now;

  @override
  Future<void> sleep(Duration duration) async => _now = _now.add(duration);
}

/// A pubspec; a dependency is `<name>` (constraint `^0.1.0`) or `<name>: <constraint>`.
String pubspec(
  String name,
  String version, {
  List<String> deps = const <String>[],
  List<String> devDeps = const <String>[],
}) =>
    '''
name: $name
version: $version

environment:
  sdk: ^3.8.0

dependencies:
  # A comment.
  collection: ^1.18.0
${deps.map((String d) => '  ${_dep(d)}').join('\n')}
  flutter:
    sdk: flutter

dev_dependencies:
  test: ^1.25.0
${devDeps.map((String d) => '  ${_dep(d)}\n').join()}''';

String _dep(String d) => d.contains(':') ? d : '$d: ^0.1.0';

String publishYml(List<String> dirs) =>
    '''
jobs:
  publish:
    steps:
      - run: |
          for candidate in \\
${dirs.map((String d) => '            $d').join(' \\\n')}; do
            if [ "\$(basename "\$candidate")" = "\$name" ]; then dir="\$candidate"; fi
          done
''';

/// A package `<name>` in `f/<name>`, released at [from] and prepared at [to] with a change in lib/.
Map<String, String> released(
  String name,
  String from, {
  List<String> deps = const <String>[],
  List<String> devDeps = const <String>[],
}) => <String, String>{
  'f/$name/pubspec.yaml': pubspec(name, from, deps: deps, devDeps: devDeps),
  'f/$name/CHANGELOG.md': '## $from\n\n- First.\n',
  'f/$name/lib/src/version.dart': "const String packageVersion = '$from';\n",
  'f/$name/lib/$name.dart': 'v1\n',
};

Map<String, String> prepared(
  String name,
  String from,
  String to, {
  List<String> deps = const <String>[],
  List<String> devDeps = const <String>[],
}) => <String, String>{
  'f/$name/pubspec.yaml': pubspec(name, to, deps: deps, devDeps: devDeps),
  'f/$name/CHANGELOG.md': '## $to\n\n- Fixed.\n\n## $from\n\n- First.\n',
  'f/$name/lib/src/version.dart': "const String packageVersion = '$to';\n",
  'f/$name/lib/$name.dart': 'v2\n',
};

/// A round of three packages: `a` 0.1.0 -> 0.1.1, `b` 0.2.0 -> 0.2.1 with a dev dependency on
/// `a` ^0.1.1, `c` 0.3.0 -> 0.3.1 with a dependency on `b` ^0.2.1; and `d` 0.4.0, unchanged and
/// published. Each constraint needs the version of the round, so the order is a, b, c.
class Repo {
  Repo() {
    final Map<String, String> before = <String, String>{
      ...released('a', '0.1.0'),
      ...released('b', '0.2.0', devDeps: <String>['a']),
      ...released('c', '0.3.0', deps: <String>['b']),
      ...released('d', '0.4.0'),
    };
    final Map<String, String> after = <String, String>{
      ...before,
      ...prepared('a', '0.1.0', '0.1.1'),
      ...prepared('b', '0.2.0', '0.2.1', devDeps: <String>['a: ^0.1.1']),
      ...prepared('c', '0.3.0', '0.3.1', deps: <String>['b: ^0.2.1']),
      '.github/workflows/publish.yml': publishYml(<String>[
        'f/a',
        'f/b',
        'f/c',
        'f/d',
      ]),
    };
    git = FakeRoundGit(before, after);
    for (final String t in <String>[
      'a-v0.1.0',
      'b-v0.2.0',
      'c-v0.3.0',
      'd-v0.4.0',
    ]) {
      git.tags[t] = 'c0';
    }
    pub = FakePub(<String, List<String>>{
      'a': <String>['0.1.0'],
      'b': <String>['0.2.0'],
      'c': <String>['0.3.0'],
      'd': <String>['0.4.0'],
    });
    // A pushed tag starts a run; pub.dev lists the version once the run succeeded and one more
    // look went by.
    git.onPush = (String tag) => gitHub.start(tag, git.remoteTags[tag]!);
  }

  late final FakeRoundGit git;
  late final FakePub pub;
  final FakeGitHub gitHub = FakeGitHub();
  final FakeClock clock = FakeClock();
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  /// Makes pub.dev list a tag's version once its run has succeeded.
  void publishOnSuccess() {
    final FakeGitHub gh = gitHub;
    final Future<WorkflowRun> Function(int) view = gh.run;
    _views = (int id) async {
      final WorkflowRun r = await view(id);
      if (r.succeeded) {
        final int at = r.headBranch.lastIndexOf('-v');
        pub.published[r.headBranch.substring(0, at)]!.add(
          r.headBranch.substring(at + 2),
        );
      }
      return r;
    };
  }

  Future<WorkflowRun> Function(int)? _views;

  void set(String path, String content) => git.target[path] = content;

  ReleaseRound round() => ReleaseRound(
    git: git,
    gitHub: _PublishingGitHub(gitHub, () => _views),
    pub: pub,
    out: out,
    clock: clock,
    archives: FakeArchives(git),
  );

  Future<int> run(List<String> args, {String? answer}) => runRound(
    args,
    git: git,
    gitHub: _PublishingGitHub(gitHub, () => _views),
    pub: pub,
    clock: clock,
    readLine: () async => answer,
    out: out,
    err: err,
  );
}

class _PublishingGitHub implements GitHub {
  _PublishingGitHub(this.inner, this.views);

  final FakeGitHub inner;
  final Future<WorkflowRun> Function(int)? Function() views;

  @override
  Future<WorkflowRun?> ciRun(String commit) => inner.ciRun(commit);

  @override
  Future<List<WorkflowRun>> publishRuns(String tag) => inner.publishRuns(tag);

  @override
  Future<WorkflowRun> run(int id) => (views() ?? inner.run)(id);

  @override
  Future<String> failedLog(int id) => inner.failedLog(id);
}

Edge edge(String from, String to, {bool dev = false, bool met = false}) =>
    (from: from, to: to, dev: dev, met: met);

void main() {
  group('order', () {
    test('reads dependencies and dev_dependencies, not nested keys', () {
      final String p = pubspec(
        'x',
        '1.0.0',
        deps: <String>['a'],
        devDeps: <String>['b'],
      );
      expect(pubspecSection(p, 'dependencies'), <String>{
        'collection',
        'a',
        'flutter',
      });
      expect(pubspecSection(p, 'dev_dependencies'), <String>{'test', 'b'});
    });

    test(
      'a `resolution: workspace` line ends a section and adds no dependency',
      () {
        final String p =
            pubspec('x', '1.0.0', deps: <String>['a'], devDeps: <String>['b'])
                .replaceFirst(
                  '\ndependencies:',
                  '\nresolution: workspace\n\ndependencies:',
                )
                .replaceFirst(
                  '\ndev_dependencies:',
                  '\nresolution: workspace\ndev_dependencies:',
                );
        expect(pubspecSection(p, 'dependencies'), <String>{
          'collection',
          'a',
          'flutter',
        });
        expect(pubspecSection(p, 'dev_dependencies'), <String>{'test', 'b'});
        expect(pubspecSection(p, 'resolution'), isEmpty);
        expect(
          roundEdges(<String, String>{'x': p, 'a': pubspec('a', '0.1.0')}),
          <Edge>[edge('x', 'a')],
        );
      },
    );

    test('a dev dependency orders the packages too', () {
      final List<Edge> edges = roundEdges(<String, String>{
        'a_platform': pubspec(
          'a_platform',
          '0.2.1',
          devDeps: <String>['z_flutterfire'],
        ),
        'z_flutterfire': pubspec('z_flutterfire', '0.1.3'),
      });
      expect(edges, <Edge>[edge('a_platform', 'z_flutterfire', dev: true)]);
      expect(
        dependencyOrder(<String>['a_platform', 'z_flutterfire'], edges),
        <String>['z_flutterfire', 'a_platform'],
      );
    });

    test('dependencies first, ties by name', () {
      expect(
        dependencyOrder(
          <String>['d', 'c', 'b', 'a'],
          <Edge>[edge('a', 'c'), edge('b', 'c'), edge('c', 'd', dev: true)],
        ),
        <String>['d', 'c', 'a', 'b'],
      );
    });

    test('only edges between the packages of the round count', () {
      final List<Edge> edges = roundEdges(<String, String>{
        'a': pubspec('a', '0.1.0', deps: <String>['outside']),
      });
      expect(edges, isEmpty);
    });

    test(
      'a dependency constraint that a version on pub.dev meets is no edge',
      () {
        final List<Edge> edges = roundEdges(
          <String, String>{
            'x': pubspec('x', '1.0.0', deps: <String>['a: ^0.1.0']),
            'a': pubspec('a', '0.1.1'),
          },
          published: <String, List<String>>{
            'a': <String>['0.1.0'],
          },
        );
        expect(edges, isEmpty);
      },
    );

    test('a dev dependency met on pub.dev still orders, for a hand publish', () {
      // cloud_functions_dart_platform failed by hand: its dev dependency firebase_auth_dart_platform
      // ^0.3.0 was met by 0.3.1 on pub.dev, but 0.3.2 of the same round was not out yet.
      final Map<String, String> pubspecs = <String, String>{
        'functions': pubspec(
          'functions',
          '0.1.1',
          devDeps: <String>['zauth: ^0.3.0'],
        ),
        'zauth': pubspec('zauth', '0.3.2'),
      };
      final List<Edge> edges = roundEdges(
        pubspecs,
        published: <String, List<String>>{
          'zauth': <String>['0.3.1'],
        },
      );
      expect(edges, <Edge>[edge('functions', 'zauth', dev: true, met: true)]);
      expect(dependencyOrder(pubspecs.keys, edges), <String>[
        'zauth',
        'functions',
      ]);
    });

    test('a cycle through dev dependencies is ignored and reported', () {
      final Map<String, String> pubspecs = <String, String>{
        // The two packages of a mutual dev dependency (cloud_firestore_dart_flutterfire and
        // firebase_auth_dart_platform).
        'fs': pubspec('fs', '0.1.6', devDeps: <String>['auth: ^0.2.2']),
        'auth': pubspec('auth', '0.3.0', devDeps: <String>['fs: ^0.1.3']),
        'app': pubspec('app', '1.0.0', deps: <String>['fs: ^0.1.6']),
      };
      final List<Edge> edges = roundEdges(pubspecs);
      expect(edges, <Edge>[
        edge('app', 'fs'),
        edge('auth', 'fs', dev: true),
        edge('fs', 'auth', dev: true),
      ]);
      final List<DevCycle> cycles = <DevCycle>[];
      expect(dependencyOrder(pubspecs.keys, edges, devCycles: cycles), <String>[
        'auth',
        'fs',
        'app',
      ]);
      expect(cycles.single.first, 'auth');
      expect(cycles.single.cycle, <String>['auth', 'fs', 'auth']);
    });

    test('a dev cycle breaks at a package on it, not at a bystander', () {
      // a has a dev dependency on b; b and c on each other. Only one edge of b <-> c needs
      // breaking: a, first by name, still comes after b.
      final List<DevCycle> cycles = <DevCycle>[];
      expect(
        dependencyOrder(
          <String>['a', 'b', 'c'],
          <Edge>[
            edge('a', 'b', dev: true),
            edge('b', 'c', dev: true),
            edge('c', 'b', dev: true),
          ],
          devCycles: cycles,
        ),
        <String>['b', 'a', 'c'],
      );
      expect(cycles.single.first, 'b');
      expect(cycles.single.cycle, <String>['b', 'c', 'b']);
    });

    test('a constraint that no published version meets is an edge', () {
      final Map<String, List<String>> published = <String, List<String>>{
        'a': <String>['0.1.0', '0.2.0-dev.1'],
      };
      List<Edge> edgesFor(String constraint) => roundEdges(<String, String>{
        'x': pubspec('x', '1.0.0', deps: <String>['a: $constraint']),
        'a': pubspec('a', '0.2.0'),
      }, published: published);
      expect(edgesFor('^0.2.0'), <Edge>[edge('x', 'a')]);
      expect(edgesFor('^0.1.1'), <Edge>[edge('x', 'a')]);
      // `<0.2.0` leaves out 0.2.0-dev.1, as in pub.
      expect(edgesFor("'>=0.1.1 <0.2.0'"), <Edge>[edge('x', 'a')]);
      expect(edgesFor('0.2.0'), <Edge>[edge('x', 'a')]);
      // A constraint this tool cannot read keeps the edge.
      expect(edgesFor("'~>0.1.0'"), <Edge>[edge('x', 'a')]);
      expect(edgesFor('^0.1.0'), isEmpty);
      expect(edgesFor("'>=0.1.0 <0.3.0'"), isEmpty);
      expect(edgesFor('any'), isEmpty);
      expect(edgesFor('0.1.0'), isEmpty);
    });

    test('the version of a dependency map', () {
      const String p = '''
name: x
dependencies:
  a:
    hosted: https://pub.dev
    version: ^0.2.0 # pinned
  b:
    path: ../b
  c: '>=0.1.0 <0.3.0'
dev_dependencies:
  d: ^1.0.0
''';
      expect(pubspecConstraints(p, 'dependencies'), <String, String?>{
        'a': '^0.2.0',
        'b': null,
        'c': "'>=0.1.0 <0.3.0'",
      });
      expect(dependencyEntries(p, 'dependencies').first.line, 4);
      expect(pubspecConstraints(p, 'dev_dependencies'), <String, String?>{
        'd': '^1.0.0',
      });
    });

    test('a cycle of dependencies fails and names it', () {
      expect(
        () => dependencyOrder(
          <String>['a', 'b', 'c', 'd'],
          <Edge>[edge('a', 'd'), edge('b', 'c'), edge('c', 'b')],
        ),
        throwsA(
          isA<ReleasePlanException>().having(
            (ReleasePlanException e) => e.message,
            'message',
            contains('b -> c -> b'),
          ),
        ),
      );
    });
  });

  group('checks', () {
    GrepHit hit(String text) => (path: 'lib/x.dart', line: 3, text: text);

    test('the previous version in a string literal', () {
      final List<GrepHit> found = oldVersionLiterals(<GrepHit>[
        hit("const String packageVersion = '0.3.3';"),
        hit("  static const String sdkVersion = '0.3.3';"),
        hit("  static const String clientVersion = 'Dart/DartCore/0.3.3/X';"),
        hit('final String v = "0.3.3";'),
        hit('/// Since 0.3.3.'),
        hit("// '0.3.3'"),
        hit("const String a = '10.3.3';"),
        hit("const String b = '0.3.31';"),
        hit("const String c = '0.3.3-dev.1';"),
        hit("const String d = '0.3.3'; // $ignoreMarker"),
        hit('int x = 0; // 0.3.3'),
      ], '0.3.3');
      expect(found.map((GrepHit h) => h.text), <String>[
        "const String packageVersion = '0.3.3';",
        "  static const String sdkVersion = '0.3.3';",
        "  static const String clientVersion = 'Dart/DartCore/0.3.3/X';",
        'final String v = "0.3.3";',
      ]);
    });

    test('a version constant that is not the pubspec version', () {
      expect(
        versionConstantMismatches(<GrepHit>[
          hit("const String packageVersion = '0.3.4';"),
          hit("static const String clientVersion = 'Dart/DartCore/0.3.3/X';"),
          hit("static const String _clientVersion = '22';"),
        ], '0.3.4').map(((GrepHit, String) m) => m.$2),
        <String>['0.3.3'],
      );
    });

    test('the CHANGELOG heading', () {
      expect(hasVersionHeading('## 0.1.1\n\n- x\n', '0.1.1'), isTrue);
      expect(hasVersionHeading('## [0.1.1] - 2026\n', '0.1.1'), isTrue);
      expect(hasVersionHeading('## 0.1.10\n', '0.1.1'), isFalse);
      expect(hasVersionHeading('## Unreleased\n\n- 0.1.1\n', '0.1.1'), isFalse);
    });

    test('the allow-list of publish.yml', () {
      expect(publishAllowList(publishYml(<String>['f/a', 'g/b'])), <String>[
        'f/a',
        'g/b',
      ]);
    });

    test('a ready round passes', () async {
      final RoundPlan plan = await Repo().round().prepare();
      expect(plan.problems, isEmpty);
      expect(plan.order.map((RoundPackage m) => m.tag), <String>[
        'a-v0.1.1',
        'b-v0.2.1',
        'c-v0.3.1',
      ]);
    });

    test('every problem is listed', () async {
      final Repo repo = Repo();
      repo.gitHub.ci = WorkflowRun(
        id: 1,
        status: 'completed',
        conclusion: 'failure',
        url: 'https://ci/1',
        headSha: 'c1',
      );
      // a: the version constant left at the old version.
      repo.set('f/a/lib/src/version.dart', "const packageVersion = '0.1.0';\n");
      // b: no heading, and the previous version in another file of lib/.
      repo.set('f/b/CHANGELOG.md', '## Unreleased\n\n- Fixed.\n');
      repo.set('f/b/lib/b.dart', "v2\nconst String agent = 'b/0.2.0';\n");
      // c: a version constant ahead of the pubspec, not in publish.yml, a tag elsewhere.
      repo.set('f/c/lib/src/version.dart', "const packageVersion = '0.3.2';\n");
      repo.set(
        '.github/workflows/publish.yml',
        publishYml(<String>['f/a', 'f/b']),
      );
      repo.git.remoteTags['c-v0.3.1'] = 'c0';
      final RoundPlan plan = await repo.round().prepare();
      final String all = plan.problems.join('\n');
      expect(all, contains('the ci.yml run on c1 has not succeeded (failure)'));
      expect(
        all,
        contains(
          'a: f/a/lib/src/version.dart:1 says 0.1.0, the pubspec says 0.1.1',
        ),
      );
      expect(
        all,
        contains(
          'a: f/a/lib/src/version.dart:1 still has the previous version 0.1.0',
        ),
      );
      expect(all, contains('b: f/b/CHANGELOG.md has no "## 0.2.1" heading'));
      expect(
        all,
        contains('b: f/b/lib/b.dart:2 still has the previous version 0.2.0'),
      );
      expect(all, contains('c: f/c/lib/src/version.dart:1 says 0.3.2'));
      expect(all, contains('c: f/c is not in the `for candidate in` list'));
      expect(all, contains('the tag c-v0.3.1 is already on the remote at c0'));
      expect(plan.ok, isFalse);
    });

    test(
      'a mutual dependency met on pub.dev publishes in either order',
      () async {
        final Repo repo = Repo();
        // b and a need each other, but each constraint is met by the version on pub.dev.
        repo.set(
          'f/a/pubspec.yaml',
          pubspec('a', '0.1.1', devDeps: <String>['b: ^0.2.0']),
        );
        repo.set(
          'f/b/pubspec.yaml',
          pubspec('b', '0.2.1', devDeps: <String>['a: ^0.1.0']),
        );
        final RoundPlan plan = await repo.round().prepare();
        expect(plan.problems, isEmpty);
        expect(plan.order.map((RoundPackage m) => m.name), <String>[
          'a',
          'b',
          'c',
        ]);
        expect(plan.edges, <Edge>[
          edge('a', 'b', dev: true, met: true),
          edge('b', 'a', dev: true, met: true),
          edge('c', 'b'),
        ]);
        // Neither one needs the other first, so either may be skipped.
        final RoundPlan skipA = await repo.round().prepare(skip: <String>['a']);
        expect(skipA.problems, isEmpty);
      },
    );

    test('a mutual dev dependency is a note, not a problem', () async {
      final Repo repo = Repo();
      repo.set(
        'f/a/pubspec.yaml',
        pubspec('a', '0.1.1', devDeps: <String>['b: ^0.2.1']),
      );
      final RoundPlan plan = await repo.round().prepare();
      expect(plan.problems, isEmpty);
      expect(plan.order.map((RoundPackage m) => m.name), <String>[
        'a',
        'b',
        'c',
      ]);
      expect(
        plan.notes,
        contains(
          allOf(
            contains(
              'a cycle through dev dependencies, ignored for the order: a -> b -> a',
            ),
            contains('a goes first, so it cannot be published by hand'),
          ),
        ),
      );
    });

    test('a mutual dependency that pub.dev cannot meet still fails', () async {
      final Repo repo = Repo();
      repo.set(
        'f/a/pubspec.yaml',
        pubspec('a', '0.1.1', deps: <String>['b: ^0.2.1']),
      );
      repo.set(
        'f/b/pubspec.yaml',
        pubspec('b', '0.2.1', deps: <String>['a: ^0.1.1']),
      );
      final RoundPlan plan = await repo.round().prepare();
      expect(
        plan.problems.first,
        contains('The packages need each other: a -> b -> a'),
      );
    });

    test('a retracted version meets no constraint', () async {
      final Repo repo = Repo();
      // b's constraint on a is met by a 0.1.0 on pub.dev, unless it is retracted.
      repo.set(
        'f/b/pubspec.yaml',
        pubspec('b', '0.2.1', devDeps: <String>['a: ^0.1.0']),
      );
      expect((await repo.round().prepare()).edges, <Edge>[
        edge('b', 'a', dev: true, met: true),
        edge('c', 'b'),
      ]);
      repo.pub.retracted['a'] = <String>{'0.1.0'};
      expect((await repo.round().prepare()).edges, <Edge>[
        edge('b', 'a', dev: true),
        edge('c', 'b'),
      ]);
    });

    test('a "## <version> (unreleased)" heading fails', () async {
      final Repo repo = Repo();
      repo.set(
        'f/a/CHANGELOG.md',
        '## 0.1.1 (unreleased)\n\n- Fixed.\n\n## 0.1.0\n\n- First.\n',
      );
      final RoundPlan plan = await repo.round().prepare();
      expect(
        plan.problems.single,
        'a: f/a/CHANGELOG.md still says "## 0.1.1 (unreleased)"; make it "## 0.1.1"',
      );
      expect(hasVersionHeading('## 0.1.1 (Unreleased)\n', '0.1.1'), isFalse);
    });

    test('a section with the bump placeholder fails', () async {
      final Repo repo = Repo();
      repo.set(
        'f/a/CHANGELOG.md',
        '## Unreleased\n\n- Later.\n\n## 0.1.1\n\n$changelogPlaceholder\n\n## 0.1.0\n',
      );
      final RoundPlan plan = await repo.round().prepare();
      expect(
        plan.problems.single,
        contains(
          'a: the "## 0.1.1" section of f/a/CHANGELOG.md still has the placeholder',
        ),
      );
    });

    test('names the packages whose latest version has no tag', () async {
      final Repo repo = Repo();
      repo.git.tags.remove('b-v0.2.0');
      final RoundPlan plan = await repo.round().prepare();
      expect(plan.problems, isEmpty);
      final String notes = plan.notes.join('\n');
      expect(
        notes,
        contains('probably no automated publishing on pub.dev yet: b (0.2.0)'),
      );
      expect(notes, contains('a guess'));
      expect(repo.round().describe(plan), contains('note: probably no'));
      repo.git.tags['b-v0.2.0'] = 'c0';
      expect((await repo.round().prepare()).notes, isEmpty);
    });

    test('--check-tag: a package with no change to release', () async {
      final Repo repo = Repo();
      repo.set('f/a/lib/a.dart', 'v1\n');
      repo.git.released.remove('f/a/lib/src/version.dart');
      repo.git.target.remove('f/a/lib/src/version.dart');
      final RoundPlan plan = await repo.round().prepare();
      expect(
        plan.problems.single,
        contains('a: --check-tag a-v0.1.1: a has no changes'),
      );
    });

    test('a dependency on a package that is not on pub.dev', () async {
      final Repo repo = Repo();
      repo.git.target.addAll(released('n', '0.1.0'));
      repo.set(
        'f/a/pubspec.yaml',
        pubspec('a', '0.1.1', devDeps: <String>['n']),
      );
      final RoundPlan plan = await repo.round().prepare();
      expect(
        plan.problems.single,
        contains('a needs n, which is not on pub.dev'),
      );
      expect(plan.notes.first, contains('n 0.1.0 is not on pub.dev'));
    });

    test('--skip leaves out a package that needs one not on pub.dev', () async {
      final Repo repo = Repo();
      repo.git.target.addAll(released('n', '0.1.0'));
      repo.set(
        'f/a/pubspec.yaml',
        pubspec('a', '0.1.1', devDeps: <String>['n']),
      );
      final RoundPlan plan = await repo.round().prepare(skip: <String>['a']);
      expect(plan.problems, isNot(contains(contains('a needs n'))));
      expect(plan.skipped, <String>['a']);
    });
  });

  group('round', () {
    test('tags in order, each after the one before is on pub.dev', () async {
      final Repo repo = Repo()..publishOnSuccess();
      final List<String> seenOnPush = <String>[];
      repo.git.onPush = (String tag) {
        seenOnPush.add(
          '$tag ${repo.pub.published['a']!.join(',')} '
          '${repo.pub.published['b']!.join(',')}',
        );
        repo.gitHub.start(tag, 'c1');
      };
      expect(await repo.run(<String>['--yes']), 0, reason: '${repo.err}');
      expect(repo.git.pushed, <String>['a-v0.1.1', 'b-v0.2.1', 'c-v0.3.1']);
      expect(seenOnPush, <String>[
        'a-v0.1.1 0.1.0 0.2.0',
        'b-v0.2.1 0.1.0,0.1.1 0.2.0',
        'c-v0.3.1 0.1.0,0.1.1 0.2.0,0.2.1',
      ]);
      expect(repo.pub.published['d'], <String>['0.4.0']);
    });

    test('--dry-run pushes nothing', () async {
      final Repo repo = Repo();
      expect(await repo.run(<String>['--dry-run']), 0);
      expect(repo.git.pushed, isEmpty);
      expect(repo.out.toString(), contains('Dry run: nothing was pushed.'));
      expect(
        repo.out.toString(),
        contains('b-v0.2.1  0.2.0 -> 0.2.1  after a (dev)'),
      );
    });

    test('a failed check pushes nothing, even with --yes', () async {
      final Repo repo = Repo();
      repo.gitHub.ci = null;
      expect(await repo.run(<String>['--yes']), 1);
      expect(repo.git.pushed, isEmpty);
    });

    test('no "yes" pushes nothing', () async {
      final Repo repo = Repo();
      expect(await repo.run(<String>[], answer: 'y'), 1);
      expect(repo.git.pushed, isEmpty);
      expect(await repo.run(<String>[]), 1);
      expect(repo.git.pushed, isEmpty);
    });

    test('stops at the first failed run and says how to resume', () async {
      final Repo repo = Repo()..publishOnSuccess();
      repo.gitHub.conclusions['b-v0.2.1'] = 'failure';
      expect(await repo.run(<String>[], answer: 'yes'), 1);
      expect(repo.git.pushed, <String>['a-v0.1.1', 'b-v0.2.1']);
      final String err = repo.err.toString();
      expect(err, contains('The round stopped at b 0.2.1.'));
      expect(err, contains('run: https://run/101'));
      expect(err, contains('release_round.dart --from b'));
    });

    test('publishing from GitHub not enabled: prints the hand command', () async {
      final Repo repo = Repo()..publishOnSuccess();
      repo.gitHub.conclusions['b-v0.2.1'] = 'failure';
      repo.gitHub.logs['b-v0.2.1'] =
          'publish\tpub publish\tPublishing from GitHub is not enabled for package b.';
      expect(await repo.run(<String>['--yes']), 1);
      final String err = repo.err.toString();
      expect(
        err,
        contains('pub.dev says publishing from GitHub is not enabled'),
      );
      expect(
        err,
        contains('CONFIRM=publish tool/publish_first_version.sh b c1'),
      );
      expect(err, contains('release_round.dart --from b'));
    });

    test('another failure prints no hand command', () async {
      final Repo repo = Repo()..publishOnSuccess();
      repo.gitHub.conclusions['b-v0.2.1'] = 'failure';
      repo.gitHub.logs['b-v0.2.1'] = 'error: some test failed';
      expect(await repo.run(<String>['--yes']), 1);
      expect(repo.err.toString(), isNot(contains('publish_first_version')));
    });

    test('pub.dev never lists the version: stops after the timeout', () async {
      final Repo repo = Repo();
      expect(await repo.run(<String>['--yes']), 1);
      expect(repo.git.pushed, <String>['a-v0.1.1']);
      expect(repo.err.toString(), contains('pub.dev does not list a 0.1.1'));
    });

    test('a run that never starts: stops', () async {
      final Repo repo = Repo();
      repo.git.onPush = null;
      expect(await repo.run(<String>['--yes']), 1);
      expect(
        repo.err.toString(),
        contains('no "Publish to pub.dev" run started'),
      );
    });

    test(
      'resume: published packages are skipped, a pushed tag is not pushed again',
      () async {
        final Repo repo = Repo()..publishOnSuccess();
        repo.pub.published['a']!.add('0.1.1');
        repo.git.remoteTags['a-v0.1.1'] = 'c1';
        repo.git.remoteTags['b-v0.2.1'] = 'c1';
        repo.gitHub.start('b-v0.2.1', 'c1');
        expect(await repo.run(<String>['--yes']), 0, reason: '${repo.err}');
        expect(repo.git.pushed, <String>['c-v0.3.1']);
        expect(
          repo.out.toString(),
          contains('b-v0.2.1  0.2.0 -> 0.2.1  (tag already pushed)'),
        );
        expect(repo.out.toString(), isNot(contains('a-v0.1.1  ')));
      },
    );

    test('--from starts later in the order', () async {
      final Repo repo = Repo()..publishOnSuccess();
      repo.set('f/b/pubspec.yaml', pubspec('b', '0.2.1'));
      repo.set('f/c/pubspec.yaml', pubspec('c', '0.3.1'));
      expect(
        await repo.run(<String>['--yes', '--from', 'b']),
        0,
        reason: '${repo.err}',
      );
      expect(repo.git.pushed, <String>['b-v0.2.1', 'c-v0.3.1']);
    });

    test('--from may not leave out a package that a later one needs', () async {
      final Repo repo = Repo();
      final RoundPlan plan = await repo.round().prepare(from: 'b');
      expect(
        plan.problems.single,
        contains('--from b leaves out a, which b needs'),
      );
      final RoundPlan unknown = await repo.round().prepare(from: 'd');
      expect(unknown.problems.single, contains('d is not in this round'));
    });

    test('--skip leaves a package out and the plan names it', () async {
      final Repo repo = Repo()..publishOnSuccess();
      // c needs b, so skipping c leaves a and b.
      expect(
        await repo.run(<String>['--yes', '--skip', 'c']),
        0,
        reason: '${repo.err}',
      );
      expect(repo.git.pushed, <String>['a-v0.1.1', 'b-v0.2.1']);
      expect(
        repo.out.toString(),
        contains('Skipped (--skip), not tagged in this round:\n  - c\n'),
      );
      expect(repo.out.toString(), isNot(contains('c-v0.3.1  ')));
    });

    test('--skip is repeatable', () async {
      final Repo repo = Repo();
      final RoundPlan plan = await repo.round().prepare(
        skip: <String>['b', 'c'],
      );
      expect(plan.problems, isEmpty);
      expect(plan.order.map((RoundPackage m) => m.name), <String>['a']);
      expect(plan.skipped, <String>['b', 'c']);
    });

    test('--skip may not leave out a package that a later one needs', () async {
      final Repo repo = Repo();
      final RoundPlan plan = await repo.round().prepare(skip: <String>['a']);
      expect(
        plan.problems.single,
        contains('--skip a leaves out a, which b needs'),
      );
    });

    test('--skip refuses an unknown package or one not in the round', () async {
      final Repo repo = Repo();
      final RoundPlan unknown = await repo.round().prepare(
        skip: <String>['zz'],
      );
      expect(
        unknown.problems.single,
        contains('--skip zz: zz is not a package of this repository'),
      );
      final RoundPlan notInRound = await repo.round().prepare(
        skip: <String>['d'],
      );
      expect(notInRound.problems.single, contains('d is not in this round'));
      expect(await repo.run(<String>['--dry-run', '--skip', 'zz']), 1);
      expect(repo.git.pushed, isEmpty);
    });

    test('--skip with --from: the resume command keeps the --skip', () async {
      final Repo repo = Repo();
      final RoundPlan plan = await repo.round().prepare(
        from: 'b',
        skip: <String>['c'],
      );
      expect(
        plan.problems.single,
        contains('--from b leaves out a, which b needs'),
      );
      final Repo failing = Repo()..publishOnSuccess();
      failing.gitHub.conclusions['b-v0.2.1'] = 'failure';
      expect(await failing.run(<String>['--yes', '--skip', 'c']), 1);
      expect(failing.git.pushed, <String>['a-v0.1.1', 'b-v0.2.1']);
      expect(
        failing.err.toString(),
        contains('release_round.dart --skip c --from b'),
      );
    });
  });
}
