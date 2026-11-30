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
    headBranch: 'main',
    event: 'workflow_dispatch',
  );

  /// The jobs of [ci]: all passed unless a test says otherwise.
  List<RunJob> ciJobs = const <RunJob>[
    RunJob(name: 'Changed paths', status: 'completed', conclusion: 'success'),
    RunJob(name: 'Browser', status: 'completed', conclusion: 'success'),
    RunJob(
      name: 'Web size check (allowed to fail)',
      status: 'completed',
      conclusion: 'success',
    ),
  ];
  final Map<String, List<WorkflowRun>> runs = <String, List<WorkflowRun>>{};
  final Map<int, List<WorkflowRun>> _script = <int, List<WorkflowRun>>{};
  final Map<String, String> conclusions = <String, String>{};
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
    final WorkflowRun first = at('queued');
    runs.putIfAbsent(tag, () => <WorkflowRun>[]).insert(0, first);
    _script[id] = <WorkflowRun>[
      at('in_progress'),
      at('completed', conclusions[tag] ?? 'success'),
    ];
    return first;
  }

  @override
  Future<WorkflowRun?> ciRun(String commit) async => ci;

  @override
  Future<List<RunJob>> jobs(int id) async => ciJobs;

  @override
  Future<List<WorkflowRun>> publishRuns(String tag) async =>
      runs[tag] ?? const <WorkflowRun>[];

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
${deps.map((String d) => '  $d: ^0.1.0').join('\n')}
  flutter:
    sdk: flutter

dev_dependencies:
  test: ^1.25.0
${devDeps.map((String d) => '  $d: ^0.1.0\n').join()}''';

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
/// `a`, `c` 0.3.0 -> 0.3.1 with a dependency on `b`; and `d` 0.4.0, unchanged and published.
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
      ...prepared('b', '0.2.0', '0.2.1', devDeps: <String>['a']),
      ...prepared('c', '0.3.0', '0.3.1', deps: <String>['b']),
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
  Future<List<RunJob>> jobs(int id) => inner.jobs(id);

  @override
  Future<List<WorkflowRun>> publishRuns(String tag) => inner.publishRuns(tag);

  @override
  Future<WorkflowRun> run(int id) => (views() ?? inner.run)(id);
}

Edge edge(String from, String to, {bool dev = false}) =>
    (from: from, to: to, dev: dev);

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

    test('a cycle fails and names it', () {
      expect(
        () => dependencyOrder(
          <String>['a', 'b', 'c', 'd'],
          <Edge>[edge('a', 'd'), edge('b', 'c'), edge('c', 'b', dev: true)],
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

    group('the CI run', () {
      WorkflowRun run({
        String event = 'workflow_dispatch',
        String sha = 'c1',
        String status = 'completed',
        String conclusion = 'success',
        String branch = 'main',
      }) => WorkflowRun(
        id: 1,
        status: status,
        conclusion: conclusion,
        url: 'https://ci/1',
        headSha: sha,
        headBranch: branch,
        event: event,
      );

      Future<String> problems(Repo repo) async =>
          (await repo.round().prepare()).problems.join('\n');

      test('no run: the command that starts one is printed', () async {
        final Repo repo = Repo()..gitHub.ci = null;
        expect(
          await problems(repo),
          contains('gh workflow run ci.yml --ref main'),
        );
      });

      test('a push run is refused, even a green one', () async {
        final Repo repo = Repo()..gitHub.ci = run(event: 'push');
        final String all = await problems(repo);
        expect(all, contains('no ci.yml run started by workflow_dispatch'));
        expect(all, contains('gh workflow run ci.yml --ref main'));
      });

      test('a dispatch run on another commit is refused', () async {
        final Repo repo = Repo()..gitHub.ci = run(sha: 'c0');
        expect(
          await problems(repo),
          contains('no ci.yml run started by workflow_dispatch'),
        );
      });

      test('a dispatch run on another branch is refused', () async {
        final Repo repo = Repo()..gitHub.ci = run(branch: 'topic');
        expect(
          await problems(repo),
          contains('no ci.yml run started by workflow_dispatch'),
        );
      });

      test('a run in progress is refused', () async {
        final Repo repo = Repo()
          ..gitHub.ci = run(status: 'in_progress', conclusion: '');
        expect(
          await problems(repo),
          contains('has not completed (in_progress)'),
        );
      });

      test('a failed run is refused', () async {
        final Repo repo = Repo()..gitHub.ci = run(conclusion: 'failure');
        expect(await problems(repo), contains('has not succeeded (failure)'));
      });

      test('a skipped job is refused and named', () async {
        final Repo repo = Repo()
          ..gitHub.ciJobs = const <RunJob>[
            RunJob(name: 'Unit', status: 'completed', conclusion: 'success'),
            RunJob(
              name: 'Secure storage (Windows)',
              status: 'completed',
              conclusion: 'skipped',
            ),
          ];
        expect(
          await problems(repo),
          contains('Secure storage (Windows) (skipped)'),
        );
      });

      test('a cancelled job is refused and named', () async {
        final Repo repo = Repo()
          ..gitHub.ciJobs = const <RunJob>[
            RunJob(
              name: 'Browser',
              status: 'completed',
              conclusion: 'cancelled',
            ),
          ];
        expect(await problems(repo), contains('Browser (cancelled)'));
      });

      test('a failed job that is not allowed to fail is refused', () async {
        final Repo repo = Repo()
          ..gitHub.ciJobs = const <RunJob>[
            RunJob(name: 'Browser', status: 'completed', conclusion: 'failure'),
          ];
        expect(await problems(repo), contains('Browser (failure)'));
      });

      test('a job that ci.yml allows to fail may fail, with a note', () async {
        final Repo repo = Repo()
          ..gitHub.ciJobs = const <RunJob>[
            RunJob(name: 'Unit', status: 'completed', conclusion: 'success'),
            RunJob(
              name: 'Web size check (allowed to fail)',
              status: 'completed',
              conclusion: 'failure',
            ),
          ];
        final RoundPlan plan = await repo.round().prepare();
        expect(plan.problems, isEmpty);
        expect(plan.notes.join('\n'), contains('Web size check'));
      });

      test('a job that is allowed to fail may not be skipped', () async {
        final Repo repo = Repo()
          ..gitHub.ciJobs = const <RunJob>[
            RunJob(
              name: 'Web size check (allowed to fail)',
              status: 'completed',
              conclusion: 'skipped',
            ),
          ];
        expect(await problems(repo), contains('(skipped)'));
      });

      test('a green dispatch run with every job passed is accepted', () async {
        expect(await problems(Repo()), isEmpty);
      });
    });

    test('every problem is listed', () async {
      final Repo repo = Repo();
      repo.gitHub.ci = WorkflowRun(
        id: 1,
        status: 'completed',
        conclusion: 'failure',
        url: 'https://ci/1',
        headSha: 'c1',
        headBranch: 'main',
        event: 'workflow_dispatch',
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
