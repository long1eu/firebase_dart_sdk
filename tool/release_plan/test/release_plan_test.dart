import 'dart:convert';
import 'dart:io';

import 'package:release_plan/release_plan.dart';
import 'package:test/test.dart';

/// An in-memory history: each commit is a full snapshot of the files, the last one is HEAD.
class FakeGit implements Git {
  final List<String> ids = <String>[];
  final List<Map<String, String>> snapshots = <Map<String, String>>[];
  final Map<String, String> tags = <String, String>{};

  /// Records a commit that applies [changes] (null deletes a file) and returns its id.
  String commit(Map<String, String?> changes) {
    final Map<String, String> files = Map<String, String>.of(
      snapshots.isEmpty ? const <String, String>{} : snapshots.last,
    );
    changes.forEach((String path, String? content) {
      if (content == null) {
        files.remove(path);
      } else {
        files[path] = content;
      }
    });
    final String id = 'c${ids.length}'.padRight(12, '0');
    ids.add(id);
    snapshots.add(files);
    return id;
  }

  int _index(String ref) {
    final int i = ref == 'HEAD' ? ids.length - 1 : ids.indexOf(ref);
    if (i < 0) throw StateError('unknown ref $ref');
    return i;
  }

  @override
  Future<List<String>> listFiles(String ref) async =>
      snapshots[_index(ref)].keys.toList();

  @override
  Future<String?> show(String ref, String path) async =>
      snapshots[_index(ref)][path];

  @override
  Future<List<int>?> showBytes(String ref, String path) async =>
      switch (snapshots[_index(ref)][path]) {
        final String s => utf8.encode(s),
        null => null,
      };

  @override
  Future<String?> tagCommit(String tag) async => tags[tag];

  @override
  Future<List<String>> versionLineCommits(String ref, String path) async {
    String? versionLine(int i) => i < 0
        ? null
        : snapshots[i][path]
              ?.split('\n')
              .where((String l) => l.startsWith('version:'))
              .join('\n');
    return <String>[
      for (int i = _index(ref); i >= 0; i--)
        if (versionLine(i) != versionLine(i - 1)) ids[i],
    ];
  }

  @override
  Future<List<String>> changedFiles(
    String base,
    String ref,
    List<String> paths,
  ) async {
    final Map<String, String> a = snapshots[_index(base)];
    final Map<String, String> b = snapshots[_index(ref)];
    bool under(String f) =>
        paths.any((String p) => f == p || f.startsWith('$p/'));
    return (<String>{
      ...a.keys,
      ...b.keys,
    }.where((String f) => under(f) && a[f] != b[f])).toList()..sort();
  }
}

class FakePubDev implements PubDev {
  FakePubDev(this.versions);

  final Map<String, String> versions;

  @override
  Future<String?> latestVersion(String package) async => versions[package];
}

/// pub.dev's archives: the files of `<package>-<version>`, relative to the package.
class FakeArchives implements PubArchives {
  final Map<String, Map<String, String>> archives =
      <String, Map<String, String>>{};
  final List<String> asked = <String>[];

  @override
  Future<Map<String, List<int>>?> files(String package, String version) async {
    asked.add('$package-$version');
    final Map<String, String>? files = archives['$package-$version'];
    return files?.map(
      (String path, String content) =>
          MapEntry<String, List<int>>(path, utf8.encode(content)),
    );
  }
}

/// The published files of [dir] at [ref] of [git], as an archive of them.
Map<String, String> archiveOf(FakeGit git, String ref) => <String, String>{
  for (final MapEntry<String, String> e
      in git.snapshots[git.ids.indexOf(ref)].entries)
    if (e.key.startsWith('$dir/')) e.key.substring(dir.length + 1): e.value,
};

String pubspec(String name, String version, {String extra = ''}) =>
    'name: $name\nversion: $version\n$extra\nenvironment:\n  sdk: ^3.8.0\n';

const String dir = 'core/core_dart';

/// A repository with one package, `core_dart` at 0.3.0, released with a tag.
FakeGit releasedRepo({String changelog = '## 0.3.0\n\n- First.\n'}) {
  final FakeGit git = FakeGit();
  git.commit(<String, String?>{
    '$dir/pubspec.yaml': pubspec('core_dart', '0.3.0'),
    '$dir/lib/core_dart.dart': 'v1',
    '$dir/README.md': 'readme',
    '$dir/CHANGELOG.md': changelog,
    '$dir/test/core_test.dart': 't1',
    'examples/app/pubspec.yaml': pubspec('app', '1.0.0'),
    'tool/x/pubspec.yaml': 'name: x\npublish_to: none\n',
  });
  git.tags['core_dart-v0.3.0'] = git.ids.last;
  return git;
}

Future<PackagePlan> planOf(FakeGit git, Map<String, String> pub) async {
  final Plan plan = await ReleasePlanner(git, FakePubDev(pub)).plan();
  return plan.packages.single;
}

/// A tar archive (ustar) of one file.
List<int> ustar(String path, List<int> content, {int mode = 420}) {
  final List<int> header = List<int>.filled(512, 0);
  void put(int at, String text) {
    final List<int> b = ascii.encode(text);
    header.setRange(at, at + b.length, b);
  }

  String octal(int v, int width) =>
      '${v.toRadixString(8).padLeft(width - 1, '0')}\u0000';
  put(0, path);
  put(100, octal(mode, 8));
  put(108, octal(0, 8));
  put(116, octal(0, 8));
  put(124, octal(content.length, 12));
  put(136, octal(0, 12));
  put(148, '        ');
  put(156, '0');
  put(257, 'ustar\u0000');
  put(263, '00');
  final int sum = header.fold(0, (int a, int b) => a + b);
  put(148, '${sum.toRadixString(8).padLeft(6, '0')}\u0000 ');
  final int pad = (512 - content.length % 512) % 512;
  return <int>[
    ...header,
    ...content,
    ...List<int>.filled(pad, 0),
    ...List<int>.filled(1024, 0),
  ];
}

void main() {
  group('release base', () {
    test('the <package>-v<version> tag', () async {
      final FakeGit git = releasedRepo();
      final String tagged = git.ids.last;
      git.commit(<String, String?>{
        '$dir/lib/core_dart.dart': 'v2',
        '$dir/test/core_test.dart': 't2',
      });
      final PackagePlan p = await planOf(git, <String, String>{
        'core_dart': '0.3.0',
      });
      expect(p.base, tagged);
      expect(p.baseKind, BaseKind.tag);
      expect(p.changed, <String>['$dir/lib/core_dart.dart']);
      expect(p.libChanged, 1);
      expect(p.status, 'changed');
    });

    test('no tag: the commit that set the version', () async {
      final FakeGit git = FakeGit();
      git.commit(<String, String?>{
        '$dir/pubspec.yaml': pubspec('core_dart', '0.1.0'),
        '$dir/lib/core_dart.dart': 'v1',
      });
      final String setter = git.commit(<String, String?>{
        '$dir/pubspec.yaml': pubspec('core_dart', '0.1.1'),
      });
      // Changes the pubspec without touching the version line.
      git.commit(<String, String?>{
        '$dir/pubspec.yaml': pubspec(
          'core_dart',
          '0.1.1',
          extra: 'homepage: x',
        ),
      });
      git.commit(<String, String?>{'$dir/README.md': 'new'});
      final PackagePlan p = await planOf(git, <String, String>{
        'core_dart': '0.1.1',
      });
      expect(p.base, setter);
      expect(p.baseKind, BaseKind.versionCommit);
      expect(p.changed, <String>['$dir/README.md', '$dir/pubspec.yaml']);
      expect(p.libChanged, 0);
    });

    test('no tag and no commit with the version', () async {
      final FakeGit git = releasedRepo();
      git.tags.clear();
      final PackagePlan p = await planOf(git, <String, String>{
        'core_dart': '0.2.9',
      });
      expect(p.base, isNull);
      expect(p.status, 'no base');
      expect(p.flags.single, contains('no core_dart-v0.2.9 tag'));
    });

    test('not on pub.dev', () async {
      final FakeGit git = releasedRepo();
      final PackagePlan p = await planOf(git, <String, String>{});
      expect(p.onPubDev, isFalse);
      expect(p.status, 'not on pub.dev');
      expect(p.base, isNull);
      expect(p.suggested, '0.3.0');
    });

    test(
      'skips examples, tool, publish_to none and other publishers',
      () async {
        final FakeGit git = releasedRepo();
        git.commit(<String, String?>{
          'firebase_auth/firebase_auth_dart/pubspec.yaml': pubspec(
            'firebase_auth_dart',
            '0.0.1',
          ),
          'x/y/pubspec.yaml': 'name: y\nversion: 0.1.0\npublish_to: none\n',
          'x/example/pubspec.yaml': 'name: z_example\n',
        });
        final Plan plan = await ReleasePlanner(
          git,
          FakePubDev(<String, String>{}),
        ).plan();
        expect(plan.packages.map((PackagePlan p) => p.package.name), <String>[
          'core_dart',
        ]);
        expect(plan.skipped.single.name, 'firebase_auth_dart');
      },
    );
  });

  group('pub.dev archive base', () {
    // A version published by hand from a later commit than the one that set the version (the case
    // of _firebase_transport_dart 0.1.0): the version commit is stale, the archive is not.
    FakeGit handPublished() {
      final FakeGit git = FakeGit();
      git.commit(<String, String?>{
        '$dir/pubspec.yaml': pubspec('core_dart', '0.1.0'),
        '$dir/lib/core_dart.dart': 'v1',
        '$dir/CHANGELOG.md': '## 0.1.0\n\n- First.\n',
        '$dir/test/t.dart': 't1',
      });
      // Published by hand from here.
      git.commit(<String, String?>{
        '$dir/lib/core_dart.dart': 'v2',
        '$dir/CHANGELOG.md': '## 0.1.0\n\n- First, fixed.\n',
      });
      return git;
    }

    Future<PackagePlan> planWith(FakeGit git, FakeArchives archives) async =>
        (await ReleasePlanner(
          git,
          FakePubDev(<String, String>{'core_dart': '0.1.0'}),
          archives: archives,
        ).plan()).packages.single;

    test('no tag: compares with the archive, not the version commit', () async {
      final FakeGit git = handPublished();
      final FakeArchives archives = FakeArchives()
        ..archives['core_dart-0.1.0'] = archiveOf(git, git.ids.last);
      // Since then: the version and resolution lines, the CHANGELOG and a test, none published.
      git.commit(<String, String?>{
        '$dir/pubspec.yaml': pubspec(
          'core_dart',
          '0.1.1',
        ).replaceFirst('\n\n', '\nresolution: workspace\n\n'),
        '$dir/CHANGELOG.md': '## Unreleased\n\n- Nothing.\n\n## 0.1.0\n',
        '$dir/test/t.dart': 't2',
      });
      final PackagePlan p = await planWith(git, archives);
      expect(archives.asked, <String>['core_dart-0.1.0']);
      expect(p.baseKind, BaseKind.pubArchive);
      expect(p.baseLabel, 'pub.dev archive');
      expect(p.status, 'unchanged');
      expect(p.bookkeeping, <String>['$dir/CHANGELOG.md', '$dir/pubspec.yaml']);
      expect(p.suggested, isNull);
      // The version commit would have called lib/ changed.
      final PackagePlan old = await planOf(git, <String, String>{
        'core_dart': '0.1.0',
      });
      expect(old.baseKind, BaseKind.versionCommit);
      expect(old.changed, <String>['$dir/lib/core_dart.dart']);
    });

    test('a changed, added or deleted published file is a change', () async {
      final FakeGit git = handPublished();
      final FakeArchives archives = FakeArchives()
        ..archives['core_dart-0.1.0'] = <String, String>{
          ...archiveOf(git, git.ids.last),
          'lib/gone.dart': 'x',
          'test/only_in_archive.dart': 'x',
        };
      git.commit(<String, String?>{
        '$dir/lib/core_dart.dart': 'v3',
        '$dir/lib/src/new.dart': 'n',
        '$dir/README.md': 'r',
      });
      final PackagePlan p = await planWith(git, archives);
      expect(p.changed, <String>[
        '$dir/README.md',
        '$dir/lib/core_dart.dart',
        '$dir/lib/gone.dart',
        '$dir/lib/src/new.dart',
      ]);
      expect(p.libChanged, 3);
      expect(p.suggested, '0.1.1');
    });

    test('files pub leaves out are not compared', () async {
      final FakeGit git = handPublished();
      final FakeArchives archives = FakeArchives()
        ..archives['core_dart-0.1.0'] = archiveOf(git, git.ids.last);
      // Dot files and what a nested .gitignore (or .pubignore) leaves out are not in the archive.
      git.commit(<String, String?>{
        '$dir/example/.gitignore': 'build/\n',
        '$dir/example/build/out.txt': 'x',
        '$dir/example/gcp/.firebaserc': '{}',
        '$dir/example/android/.pubignore': 'local.properties\n',
        '$dir/example/android/.gitignore': 'ignored-because-pubignore-exists\n',
        '$dir/example/android/local.properties': 'sdk.dir=x',
        '$dir/example/main.dart': 'main',
      });
      final PackagePlan p = await planWith(git, archives);
      expect(p.changed, <String>['$dir/example/main.dart']);
    });

    test('a tag is still the base, without a download', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{'$dir/lib/core_dart.dart': 'v2'});
      final FakeArchives archives = FakeArchives();
      final PackagePlan p = (await ReleasePlanner(
        git,
        FakePubDev(<String, String>{'core_dart': '0.3.0'}),
        archives: archives,
      ).plan()).packages.single;
      expect(p.baseKind, BaseKind.tag);
      expect(archives.asked, isEmpty);
    });

    test('no archive on pub.dev: the version commit', () async {
      final FakeGit git = handPublished();
      final PackagePlan p = await planWith(git, FakeArchives());
      expect(p.baseKind, BaseKind.versionCommit);
    });

    test('the table and --check-tag say "pub.dev archive"', () async {
      final FakeGit git = handPublished();
      final FakeArchives archives = FakeArchives()
        ..archives['core_dart-0.1.0'] = archiveOf(git, git.ids.first);
      git.commit(<String, String?>{
        '$dir/pubspec.yaml': pubspec('core_dart', '0.1.1'),
      });
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      Future<int> go(List<String> args) => run(
        args,
        git: git,
        pubDev: FakePubDev(<String, String>{'core_dart': '0.1.0'}),
        archives: archives,
        out: out,
        err: err,
      );
      expect(await go(<String>[]), 0);
      expect(out.toString(), contains('pub.dev archive'));
      expect(await go(<String>['--check-tag', 'core_dart-v0.1.1']), 0);
      expect(
        out.toString(),
        contains('changed since 0.1.0 (pub.dev archive), 1 in lib/'),
      );
    });
  });

  group('HttpPubArchives', () {
    late HttpServer server;
    late List<int> body;
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest r) {
        r.response.add(body);
        r.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    List<String> tempDirs() => Directory.systemTemp
        .listSync()
        .where((FileSystemEntity e) => e.path.contains('release_plan_archive_'))
        .map((FileSystemEntity e) => e.path)
        .toList();

    test('reads the files of an archive and deletes the folder', () async {
      final Directory src = await Directory.systemTemp.createTemp('rp_src_');
      addTearDown(() => src.delete(recursive: true));
      await File('${src.path}/lib/a.dart').create(recursive: true);
      await File('${src.path}/lib/a.dart').writeAsString('a');
      final String tgz = '${src.path}.tgz';
      expect(
        (await Process.run('tar', <String>[
          '-czf',
          tgz,
          '-C',
          src.path,
          'lib',
        ])).exitCode,
        0,
      );
      addTearDown(() => File(tgz).delete());
      body = await File(tgz).readAsBytes();
      final List<String> before = tempDirs();
      final HttpPubArchives archives = HttpPubArchives(
        host: 'http://${server.address.host}:${server.port}',
      );
      addTearDown(archives.close);
      final Map<String, List<int>>? files = await archives.files('p', '1.0.0');
      expect(files!.keys, <String>['lib/a.dart']);
      expect(tempDirs(), before);
    });

    test(
      'a broken archive is the tool error, and the folder is deleted',
      () async {
        body = utf8.encode('not a tarball');
        final List<String> before = tempDirs();
        final HttpPubArchives archives = HttpPubArchives(
          host: 'http://${server.address.host}:${server.port}',
        );
        addTearDown(archives.close);
        await expectLater(
          archives.files('p', '1.0.0'),
          throwsA(
            isA<ReleasePlanException>().having(
              (ReleasePlanException e) => e.message,
              'message',
              contains('tar could not extract'),
            ),
          ),
        );
        expect(tempDirs(), before);
      },
    );

    test(
      'a file it cannot read is the tool error',
      () async {
        // An archive whose one file has mode 000: tar extracts it, reading it fails.
        body = gzip.encode(ustar('lib/secret.dart', utf8.encode('x'), mode: 0));
        final HttpPubArchives archives = HttpPubArchives(
          host: 'http://${server.address.host}:${server.port}',
        );
        addTearDown(archives.close);
        final List<String> before = tempDirs();
        await expectLater(
          archives.files('p', '1.0.0'),
          throwsA(
            isA<ReleasePlanException>().having(
              (ReleasePlanException e) => e.message,
              'message',
              contains('Cannot read the archive'),
            ),
          ),
        );
        expect(tempDirs(), before);
      },
      skip: Platform.isWindows ? 'needs POSIX file modes' : false,
    );
  });

  group('changed files', () {
    test('a file the .pubignore leaves out is not a change', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{
        '$dir/.pubignore': 'test/\n# comment\nexample/README.md\n',
        '$dir/example/README.md': 'index',
      });
      PackagePlan p = await planOf(git, <String, String>{'core_dart': '0.3.0'});
      expect(p.changed, isEmpty);
      expect(p.status, 'unchanged');

      git.commit(<String, String?>{'$dir/example/main.dart': 'main'});
      p = await planOf(git, <String, String>{'core_dart': '0.3.0'});
      expect(p.changed, <String>['$dir/example/main.dart']);
    });

    test(
      'CHANGELOG.md and a version-only pubspec change need no release',
      () async {
        final FakeGit git = releasedRepo();
        git.commit(<String, String?>{
          '$dir/pubspec.yaml': pubspec('core_dart', '0.3.1'),
          '$dir/CHANGELOG.md': '## 0.3.1\n\n- Nothing.\n\n## 0.3.0\n',
        });
        final PackagePlan p = await planOf(git, <String, String>{
          'core_dart': '0.3.0',
        });
        expect(p.changed, isEmpty);
        expect(p.bookkeeping, <String>[
          '$dir/CHANGELOG.md',
          '$dir/pubspec.yaml',
        ]);
      },
    );

    test(
      'a pubspec change of `resolution:` alone needs no release, another change does',
      () async {
        final FakeGit git = releasedRepo();
        git.commit(<String, String?>{
          '$dir/pubspec.yaml': pubspec(
            'core_dart',
            '0.3.0',
            extra: 'resolution: workspace\n',
          ),
        });
        PackagePlan p = await planOf(git, <String, String>{
          'core_dart': '0.3.0',
        });
        expect(p.changed, isEmpty);
        expect(p.bookkeeping, <String>['$dir/pubspec.yaml']);
        expect(p.status, 'unchanged');

        git.commit(<String, String?>{
          '$dir/pubspec.yaml': pubspec(
            'core_dart',
            '0.3.0',
            extra: 'resolution: workspace\ndependencies:\n  meta: ^1.11.0\n',
          ),
        });
        p = await planOf(git, <String, String>{'core_dart': '0.3.0'});
        expect(p.changed, <String>['$dir/pubspec.yaml']);
      },
    );

    test('a deleted published file is a change', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{'$dir/README.md': null});
      final PackagePlan p = await planOf(git, <String, String>{
        'core_dart': '0.3.0',
      });
      expect(p.changed, <String>['$dir/README.md']);
    });
  });

  group('PubIgnore', () {
    final PubIgnore ignore = PubIgnore.parse(
      'test/\n/NOTES.md\nexample/README.md\n*.log\nlib/src/**/gen_*\n!keep.log\n',
    );

    test('matches like a .gitignore', () {
      expect(ignore.ignores('test/a_test.dart'), isTrue);
      expect(ignore.ignores('lib/test/a.dart'), isTrue); // unanchored dir
      expect(ignore.ignores('NOTES.md'), isTrue);
      expect(ignore.ignores('lib/NOTES.md'), isFalse); // anchored
      expect(ignore.ignores('example/README.md'), isTrue);
      expect(ignore.ignores('README.md'), isFalse);
      expect(ignore.ignores('lib/x.log'), isTrue);
      expect(ignore.ignores('lib/keep.log'), isFalse);
      expect(ignore.ignores('lib/src/a/b/gen_x.dart'), isTrue);
      expect(ignore.ignores('lib/src/gen_x.dart'), isTrue);
      expect(ignore.ignores('lib/gen_x.dart'), isFalse);
    });
  });

  group('bump from the CHANGELOG', () {
    Future<PackagePlan> withNotes(String notes, {String pub = '0.3.0'}) async {
      final FakeGit git = releasedRepo();
      // The released commit stands for any released version.
      git.tags['core_dart-v$pub'] = git.ids.last;
      git.commit(<String, String?>{
        '$dir/lib/core_dart.dart': 'v2',
        '$dir/CHANGELOG.md': '$notes\n\n## 0.3.0\n\n- Breaking: old.\n',
      });
      return planOf(git, <String, String>{'core_dart': pub});
    }

    test('a breaking line: the next minor before 1.0', () async {
      final PackagePlan p = await withNotes(
        '## Unreleased\n\n- Fix.\n- **Breaking:** `Foo` is gone.\n',
      );
      expect(p.kind, ChangeKind.breaking);
      expect(p.kindReason, contains('Foo'));
      expect(p.suggested, '0.4.0');
    });

    test('a "Breaking changes" heading', () async {
      final PackagePlan p = await withNotes(
        '## (unreleased)\n\n### Breaking changes\n\n- Renamed.\n',
      );
      expect(p.kind, ChangeKind.breaking);
      expect(p.suggested, '0.4.0');
    });

    test(
      '"Breaking (unreleased API)" and "Not breaking" are not breaking',
      () async {
        final PackagePlan p = await withNotes(
          '## Unreleased\n\n### Breaking (unreleased API)\n\n- Not breaking: it only opens the class.\n'
          '- Adding a subtype is a breaking change and ships only in a major release.\n',
        );
        expect(p.kind, ChangeKind.fix);
        expect(p.suggested, '0.3.1');
      },
    );

    test(
      'a deprecation: the patch version before 1.0, the minor after',
      () async {
        PackagePlan p = await withNotes(
          '## 0.3.1 (unreleased)\n\n- `size` is deprecated; use `length`.\n',
        );
        expect(p.kind, ChangeKind.deprecation);
        expect(p.suggested, '0.3.1');
        expect(p.notes!.plannedVersion, '0.3.1');
        expect(p.flags, isEmpty);

        p = await withNotes(
          '## Unreleased\n\n- `size` is deprecated.\n',
          pub: '1.2.3',
        );
        expect(p.suggested, '1.3.0');
      },
    );

    test('new API', () async {
      final PackagePlan p = await withNotes(
        '## Unreleased\n\n- New: `Foo.bar`.\n',
        pub: '1.2.3',
      );
      expect(p.kind, ChangeKind.newApi);
      expect(p.suggested, '1.3.0');
    });

    test('a fix: the patch version', () async {
      final PackagePlan p = await withNotes(
        '## Unreleased\n\n- The retry waits longer.\n',
      );
      expect(p.kind, ChangeKind.fix);
      expect(p.kindReason, isNull);
      expect(p.suggested, '0.3.1');
    });

    test('a prepared release: the section of the pubspec version', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{
        '$dir/lib/core_dart.dart': 'v2',
        '$dir/pubspec.yaml': pubspec('core_dart', '0.4.0'),
        '$dir/CHANGELOG.md':
            '## 0.4.0\n\n- Breaking: `Foo` is gone.\n\n## 0.3.0\n',
      });
      final PackagePlan p = await planOf(git, <String, String>{
        'core_dart': '0.3.0',
      });
      expect(p.notes!.heading, '0.4.0');
      expect(p.suggested, '0.4.0');
      expect(p.flags, isEmpty);
    });

    test('flags a change without an unreleased section', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{'$dir/lib/core_dart.dart': 'v2'});
      final PackagePlan p = await planOf(git, <String, String>{
        'core_dart': '0.3.0',
      });
      expect(p.flags.single, contains('no unreleased section'));
      expect(p.suggested, '0.3.1');
    });

    test('flags an unreleased section without a change', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{
        '$dir/CHANGELOG.md': '## Unreleased\n\n- Soon.\n\n## 0.3.0\n',
        '$dir/test/core_test.dart': 't2',
      });
      final PackagePlan p = await planOf(git, <String, String>{
        'core_dart': '0.3.0',
      });
      expect(p.changed, isEmpty);
      expect(p.suggested, isNull);
      expect(p.flags.single, contains('no published file changed'));
    });

    test('nextVersion', () {
      expect(nextVersion('0.3.2', ChangeKind.breaking), '0.4.0');
      expect(nextVersion('0.3.2', ChangeKind.newApi), '0.3.3');
      expect(nextVersion('1.3.2', ChangeKind.breaking), '2.0.0');
      expect(nextVersion('1.3.2', ChangeKind.fix), '1.3.3');
      expect(nextVersion('0.1.0-dev.2', ChangeKind.fix), '0.1.0');
    });
  });

  group('--check-tag', () {
    Future<(int, String, String)> check(
      FakeGit git,
      String tag,
      Map<String, String> pub,
    ) async {
      final StringBuffer out = StringBuffer();
      final StringBuffer err = StringBuffer();
      final int code = await run(
        <String>['--check-tag', tag],
        git: git,
        pubDev: FakePubDev(pub),
        out: out,
        err: err,
      );
      return (code, out.toString(), err.toString());
    }

    test('passes for a package with published changes', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{
        '$dir/lib/core_dart.dart': 'v2',
        '$dir/pubspec.yaml': pubspec('core_dart', '0.3.1'),
        '$dir/CHANGELOG.md': '## 0.3.1\n\n- Fix.\n\n## 0.3.0\n',
      });
      git.tags['core_dart-v0.3.1'] = git.ids.last;
      final (int code, String out, String _) = await check(
        git,
        'core_dart-v0.3.1',
        <String, String>{'core_dart': '0.3.0'},
      );
      expect(code, 0);
      expect(out, contains('OK core_dart-v0.3.1'));
    });

    test(
      'fails for a package whose only changes are the version and the changelog',
      () async {
        final FakeGit git = releasedRepo();
        git.commit(<String, String?>{
          '$dir/test/core_test.dart': 't2',
          '$dir/pubspec.yaml': pubspec('core_dart', '0.3.1'),
          '$dir/CHANGELOG.md': '## 0.3.1\n\n- Nothing.\n\n## 0.3.0\n',
        });
        final (int code, String _, String err) = await check(
          git,
          'core_dart-v0.3.1',
          <String, String>{'core_dart': '0.3.0'},
        );
        expect(code, 1);
        expect(err, contains('no changes in its published files'));
      },
    );

    test('fails when the tag is not the pubspec version', () async {
      final FakeGit git = releasedRepo();
      git.commit(<String, String?>{'$dir/lib/core_dart.dart': 'v2'});
      final (int code, String _, String err) = await check(
        git,
        'core_dart-v0.3.1',
        <String, String>{'core_dart': '0.3.0'},
      );
      expect(code, 1);
      expect(err, contains('is at version 0.3.0'));
    });

    test('passes for a package that is not on pub.dev', () async {
      final FakeGit git = releasedRepo();
      final (int code, String out, String _) = await check(
        git,
        'core_dart-v0.3.0',
        <String, String>{},
      );
      expect(code, 0);
      expect(out, contains('not on pub.dev'));
    });

    test('an unknown package or a bad tag is an error', () async {
      final FakeGit git = releasedRepo();
      expect((await check(git, 'other_dart-v0.1.0', <String, String>{})).$1, 2);
      expect((await check(git, 'v0.1.0', <String, String>{})).$1, 2);
    });
  });

  test('--json and the table', () async {
    final FakeGit git = releasedRepo();
    git.commit(<String, String?>{'$dir/lib/core_dart.dart': 'v2'});
    final StringBuffer out = StringBuffer();
    expect(
      await run(
        <String>['--json'],
        git: git,
        pubDev: FakePubDev(<String, String>{'core_dart': '0.3.0'}),
        out: out,
      ),
      0,
    );
    expect(out.toString(), contains('"suggestedVersion": "0.3.1"'));

    out.clear();
    await run(
      <String>[],
      git: git,
      pubDev: FakePubDev(<String, String>{'core_dart': '0.3.0'}),
      out: out,
    );
    expect(out.toString(), contains('core_dart'));
    expect(out.toString(), contains('1 (1)'));
  });
}
