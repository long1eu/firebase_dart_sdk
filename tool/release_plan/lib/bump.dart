// `bump.dart`: sets the next version of the packages that release_plan finds changed (or the ones
// named), in the working tree: the pubspec version, the CHANGELOG heading, the version constants of
// lib/, and the constraints of the packages of the repository that depend on them. Running it twice
// changes nothing the second time. See tool/README.md.
import 'dart:io';

import 'release_plan.dart';
import 'release_round.dart';
import 'semver.dart';

/// The files of the working tree, by path relative to the repository root (with `/`).
abstract interface class WorkingTree {
  /// Every file path (tracked, and untracked ones that git does not ignore).
  List<String> list();

  /// The content of [path], or null when there is no such file.
  String? read(String path);

  void write(String path, String content);
}

/// One package to bump.
class BumpTarget {
  BumpTarget(this.name, this.dir, this.version, this.oldVersions);

  final String name;

  /// The package directory, relative to the repository root.
  final String dir;

  /// The new version.
  final String version;

  /// The versions a constant of lib/ may still hold: the pubspec version and the latest on pub.dev.
  final Set<String> oldVersions;
}

/// What [bump] changed: the descriptions of the changes, by file, and what needs a person.
class BumpReport {
  final Map<String, List<String>> changes = <String, List<String>>{};
  final List<String> warnings = <String>[];

  /// What was left alone on purpose.
  final List<String> notes = <String>[];

  /// The dependents that got a patch bump because their constraint was raised, one line each.
  final List<String> dependentBumps = <String>[];

  void _add(String path, String change) =>
      changes.putIfAbsent(path, () => <String>[]).add(change);

  bool get isEmpty => changes.isEmpty;

  @override
  String toString() {
    final StringBuffer b = StringBuffer();
    if (changes.isEmpty) {
      b.writeln('Nothing to change: every file already has the new versions.');
    } else {
      b.writeln('Changed:');
      for (final String path in changes.keys.toList()..sort()) {
        b.writeln('  $path');
        for (final String c in changes[path]!) {
          b.writeln('    - $c');
        }
      }
    }
    if (dependentBumps.isNotEmpty) {
      b.writeln(
        'Patch bumps of published dependents whose constraint was raised:',
      );
      for (final String d in dependentBumps) {
        b.writeln('  $d');
      }
    }
    for (final String n in notes) {
      b.writeln('note: $n');
    }
    for (final String w in warnings) {
      b.writeln('warning: $w');
    }
    return b.toString();
  }
}

/// The targets for [args] (`<package>` or `<package>=<version>`; none: every package of [plan] that
/// needs a release), with the versions [plan] suggests. Throws a [ReleasePlanException] for an
/// unknown package, a bad version or a package with nothing to release and no version given.
List<BumpTarget> bumpTargets(Plan plan, List<String> args) {
  BumpTarget target(PackagePlan p, String version) => BumpTarget(
    p.package.name,
    p.package.dir,
    version,
    <String>{?p.package.version, ?p.pubVersion}..remove(version),
  );

  if (args.isEmpty) {
    return <BumpTarget>[
      for (final PackagePlan p in plan.packages)
        if (p.needsRelease && p.suggested != null) target(p, p.suggested!),
    ];
  }
  final List<BumpTarget> out = <BumpTarget>[];
  for (final String arg in args) {
    final int eq = arg.indexOf('=');
    final String name = eq < 0 ? arg : arg.substring(0, eq);
    final PackagePlan? p = plan.packages
        .where((PackagePlan p) => p.package.name == name)
        .firstOrNull;
    if (p == null) {
      throw ReleasePlanException('No published package is named $name');
    }
    final String? version = eq < 0 ? p.suggested : arg.substring(eq + 1);
    if (version == null) {
      throw ReleasePlanException(
        '$name has nothing to release (${p.status}); give the version: $name=<version>',
      );
    }
    if (Version.tryParse(version) == null) {
      throw ReleasePlanException('Not a version: $version ($arg)');
    }
    out.add(target(p, version));
  }
  return out;
}

/// Applies [targets] to [tree]. Idempotent. A dependent's constraint is raised only when the
/// dependent is published (no `publish_to: none`) or resolves the target locally (a workspace
/// member, or a `dependency_overrides` entry in its pubspec or pubspec_overrides.yaml), and the
/// constraint allows an old version of the target (its pubspec or pub.dev version) and not the new
/// one. Other dependents get a note. A published dependent of [released] (name to its latest
/// version on pub.dev) whose `dependencies` constraint was raised and that is not a target gets a
/// patch bump in the same run, with the CHANGELOG entry `- Requires <package> <range>.`, so that
/// its users can take the new version.
BumpReport bump(
  WorkingTree tree,
  List<BumpTarget> targets, {
  Map<String, String> released = const <String, String>{},
}) {
  final BumpReport report = BumpReport();
  final List<String> files = tree.list();
  for (final BumpTarget t in targets) {
    _bumpPubspec(tree, t, report);
    _bumpChangelog(tree, t, report);
    _bumpConstants(tree, files, t, report);
  }
  final List<_Raise> raises = _bumpDependents(tree, files, targets, report);
  final Set<String> named = targets.map((BumpTarget t) => t.name).toSet();
  final Map<String, List<_Raise>> byDependent = <String, List<_Raise>>{};
  for (final _Raise r in raises) {
    if (r.section != 'dependencies' || named.contains(r.dependent)) continue;
    if (!released.containsKey(r.dependent)) continue;
    byDependent.putIfAbsent(r.dependent, () => <_Raise>[]).add(r);
  }
  for (final String name in byDependent.keys.toList()..sort()) {
    final List<_Raise> rs = byDependent[name]!;
    final String dir = rs.first.dir;
    final String pubVersion = released[name]!;
    final String? here = pubspecField(
      tree.read('$dir/pubspec.yaml') ?? '',
      'version',
    );
    // A pubspec already ahead of pub.dev holds the next release: the entry goes there.
    final String version = here != null && here != pubVersion
        ? here
        : nextVersion(pubVersion, ChangeKind.fix);
    final BumpTarget t = BumpTarget(
      name,
      dir,
      version,
      <String>{pubVersion, ?here}..remove(version),
    );
    final List<String> entries = <String>[
      for (final _Raise r in rs)
        '- Requires ${r.package} ${_unquoted(r.raised)}.',
    ];
    _bumpPubspec(tree, t, report);
    _bumpChangelog(tree, t, report, entries: entries);
    _bumpConstants(tree, files, t, report);
    report.dependentBumps.add(
      '$name $version: ${entries.map((String e) => e.substring(2)).join(' ')}',
    );
  }
  return report;
}

String _unquoted(String c) =>
    c.length >= 2 && (c.startsWith("'") || c.startsWith('"'))
    ? c.substring(1, c.length - 1)
    : c;

/// A constraint that [_bumpDependents] raised.
typedef _Raise = ({
  String dependent,
  String dir,
  String section,
  String package,
  String raised,
});

void _bumpPubspec(WorkingTree tree, BumpTarget t, BumpReport report) {
  final String path = '${t.dir}/pubspec.yaml';
  final String? text = tree.read(path);
  if (text == null) {
    report.warnings.add('${t.name}: no $path');
    return;
  }
  final RegExpMatch? m = RegExp(
    r'^version:[ \t]*(\S+)',
    multiLine: true,
  ).firstMatch(text);
  if (m == null) {
    report.warnings.add('${t.name}: $path has no version line');
    return;
  }
  final String old = m.group(1)!;
  if (old == t.version) return;
  tree.write(path, text.replaceRange(m.start, m.end, 'version: ${t.version}'));
  report._add(path, 'version $old -> ${t.version}');
}

void _bumpChangelog(
  WorkingTree tree,
  BumpTarget t,
  BumpReport report, {
  List<String> entries = const <String>[],
}) {
  final String path = '${t.dir}/CHANGELOG.md';
  final String? text = tree.read(path);
  if (text == null) {
    report.warnings.add('${t.name}: no $path');
    return;
  }
  final List<String> lines = text.split('\n');
  // `## 0.3.6 (unreleased)` is an unreleased heading, not the version heading.
  final int unreleased = lines.indexWhere(isUnreleasedHeading);
  final bool hasHeading = versionHeadingLine(lines, t.version) >= 0;
  if (unreleased >= 0 && hasHeading) {
    report.warnings.add(
      '${t.name}: $path has both "${lines[unreleased].trim()}" and "## ${t.version}"; left as is',
    );
    return;
  }
  bool changed = false;
  if (unreleased >= 0) {
    final String old = lines[unreleased].trim();
    lines[unreleased] = '## ${t.version}';
    changed = true;
    report._add(path, '"$old" -> "## ${t.version}"');
  } else if (!hasHeading) {
    int at = lines.indexWhere((String l) => l.startsWith('## '));
    if (at < 0) {
      // After the title, or at the top.
      at = lines.isNotEmpty && lines.first.startsWith('# ') ? 1 : 0;
      while (at < lines.length && lines[at].trim().isEmpty) {
        at++;
      }
    }
    lines.insertAll(at, <String>[
      '## ${t.version}',
      '',
      if (entries.isEmpty) changelogPlaceholder,
      ...entries,
      '',
    ]);
    changed = true;
    report._add(
      path,
      entries.isEmpty
          ? 'added "## ${t.version}" with a placeholder entry'
          : 'added "## ${t.version}" with ${entries.join(' ')}',
    );
  }
  for (final String entry in entries) {
    final int h = versionHeadingLine(lines, t.version);
    int end = h + 1;
    while (end < lines.length && !lines[end].startsWith('## ')) {
      end++;
    }
    if (lines.sublist(h + 1, end).any((String l) => l.trim() == entry)) {
      continue;
    }
    int at = h + 1;
    if (at < lines.length && lines[at].trim().isEmpty) at++;
    lines.insert(at, entry);
    if (at + 1 < lines.length && lines[at + 1].startsWith('## ')) {
      lines.insert(at + 1, '');
    }
    changed = true;
    report._add(path, 'added "$entry" under "## ${t.version}"');
  }
  if (changed) tree.write(path, lines.join('\n'));
  final List<String>? section = versionSection(tree.read(path)!, t.version);
  if (section != null &&
      section.any((String l) => l.trim() == changelogPlaceholder)) {
    report.warnings.add(
      '${t.name}: $path had no unreleased section; "## ${t.version}" has a placeholder entry '
      'that needs a real one (the round refuses it)',
    );
  }
}

final RegExp _constantLine = RegExp(
  versionConstantPattern.replaceAll('[[:space:]]', r'\s'),
);

void _bumpConstants(
  WorkingTree tree,
  List<String> files,
  BumpTarget t,
  BumpReport report,
) {
  for (final String path in files) {
    if (!path.startsWith('${t.dir}/lib/') || !path.endsWith('.dart')) continue;
    final String? text = tree.read(path);
    if (text == null) continue;
    final List<String> lines = text.split('\n');
    bool changed = false;
    for (int i = 0; i < lines.length; i++) {
      final String line = lines[i];
      if (line.trimLeft().startsWith('//') || !_constantLine.hasMatch(line)) {
        continue;
      }
      final List<(GrepHit, String)> found = versionConstantMismatches(<GrepHit>[
        (path: path, line: i + 1, text: line),
      ], t.version);
      if (found.isEmpty) continue;
      final String old = found.single.$2;
      if (!t.oldVersions.contains(old)) {
        report.warnings.add(
          '${t.name}: $path:${i + 1} holds $old, neither the pubspec nor the pub.dev version; '
          'left as is',
        );
        continue;
      }
      lines[i] = line.replaceFirst(versionToken(old), t.version);
      changed = true;
      report._add(path, 'line ${i + 1}: $old -> ${t.version}');
    }
    if (changed) tree.write(path, lines.join('\n'));
  }
}

List<_Raise> _bumpDependents(
  WorkingTree tree,
  List<String> files,
  List<BumpTarget> targets,
  BumpReport report,
) {
  final List<_Raise> raises = <_Raise>[];
  final Map<String, BumpTarget> byName = <String, BumpTarget>{
    for (final BumpTarget t in targets) t.name: t,
  };
  for (final String path in files) {
    if (path != 'pubspec.yaml' && !path.endsWith('/pubspec.yaml')) continue;
    final String? text = tree.read(path);
    if (text == null) continue;
    final bool member = pubspecField(text, 'resolution') == 'workspace';
    // A published package is always raised: its users need the new range, and the round
    // publishes it after the dependency.
    final bool published = pubspecField(text, 'publish_to') != 'none';
    final String dir = path == 'pubspec.yaml'
        ? ''
        : path.substring(0, path.length - 'pubspec.yaml'.length);
    final Set<String> overridden = <String>{
      ...pubspecSection(text, 'dependency_overrides'),
      ...pubspecSection(
        tree.read('${dir}pubspec_overrides.yaml') ?? '',
        'dependency_overrides',
      ),
    };
    final List<String> lines = text.split('\n');
    bool changed = false;
    for (final String section in const <String>[
      'dependencies',
      'dev_dependencies',
    ]) {
      for (final DependencyEntry e in dependencyEntries(text, section)) {
        final BumpTarget? t = byName[e.name];
        if (t == null || e.constraint == null || e.line == null) continue;
        // An unpublished package that is not a workspace member and has no path override for
        // this one takes it from pub.dev on purpose (examples/playground, examples/worker_queue):
        // it moves when the release is out, not before.
        if (!published && !member && !overridden.contains(e.name)) {
          report.notes.add(
            '$path: $section ${e.name} ${e.constraint} left as is: it takes ${e.name} from '
            'pub.dev (no workspace, no path override)',
          );
          continue;
        }
        final VersionConstraint? c = VersionConstraint.tryParse(e.constraint!);
        if (c == null) {
          report.warnings.add(
            '$path: cannot read the constraint ${e.constraint} on ${e.name}; left as is',
          );
          continue;
        }
        final Version v = Version.parse(t.version);
        if (c.allows(v)) continue;
        // A constraint that already left out the old version was left behind on purpose (or
        // before this bump): raising it would make the dependent wait for this release.
        if (t.oldVersions.isNotEmpty && !c.allowsAny(t.oldVersions)) {
          report.warnings.add(
            '$path: $section ${e.name} ${e.constraint} allows neither ${t.version} nor '
            '${(t.oldVersions.toList()..sort()).join(' or ')}; left as is',
          );
          continue;
        }
        final String raised = c.raisedTo(v);
        lines[e.line!] = lines[e.line!].replaceFirst(e.constraint!, raised);
        changed = true;
        report._add(path, '$section: ${e.name} ${e.constraint} -> $raised');
        final String? name = pubspecField(text, 'name');
        if (published && name != null && dir.isNotEmpty) {
          raises.add((
            dependent: name,
            dir: dir.substring(0, dir.length - 1),
            section: section,
            package: e.name,
            raised: raised,
          ));
        }
      }
    }
    if (changed) tree.write(path, lines.join('\n'));
  }
  return raises;
}

// ---------------------------------------------------------------------------------------------
// The real working tree and the command line

/// [WorkingTree] on disk under [root], listing the files with `git ls-files`.
class DiskWorkingTree implements WorkingTree {
  DiskWorkingTree(this.root);

  final String root;

  @override
  List<String> list() {
    final ProcessResult r = Process.runSync('git', <String>[
      'ls-files',
      '--cached',
      '--others',
      '--exclude-standard',
    ], workingDirectory: root);
    if (r.exitCode != 0) {
      throw ReleasePlanException('git ls-files failed: ${r.stderr}');
    }
    return (r.stdout as String)
        .split('\n')
        .where((String l) => l.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  @override
  String? read(String path) {
    final File f = File('$root/$path');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  @override
  void write(String path, String content) =>
      File('$root/$path').writeAsStringSync(content);
}

const String bumpUsage = '''
Usage: dart tool/release_plan/bin/bump.dart [options] [<package>[=<version>] ...]

Sets the next version in the working tree of every package that release_plan finds changed since
its release (or of the packages named; <package>=<version> gives the version): the pubspec
version, the "## Unreleased" heading of CHANGELOG.md (renamed to "## <version>"; without one it
adds "## <version>" with a placeholder entry and warns), the packageVersion, sdkVersion and
clientVersion constants of lib/ that hold the old version, and the constraints of the packages of
the repository that depend on it when the old constraint does not allow the new version. The plan
is read at HEAD, so run it before editing the CHANGELOGs further. Running it again changes nothing.

  --dry-run            print what would change; write nothing
  --repo <dir>         the repository (default: the one of the current directory)
  -h, --help           this text

Exit codes: 0 done, 2 an error.''';

/// Runs the command line; returns the exit code. [git], [pubDev], [archives] and [tree] replace the
/// real ones in tests.
Future<int> runBump(
  List<String> args, {
  Git? git,
  PubDev? pubDev,
  PubArchives? archives,
  WorkingTree? tree,
  StringSink? out,
  StringSink? err,
}) async {
  out ??= stdout;
  err ??= stderr;
  String? repo;
  bool dryRun = false;
  final List<String> names = <String>[];
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    switch (a) {
      case '--repo':
        if (i + 1 >= args.length) {
          err
            ..writeln('--repo needs a value')
            ..writeln(bumpUsage);
          return 2;
        }
        repo = args[++i];
      case '--dry-run':
        dryRun = true;
      case '-h' || '--help':
        out.writeln(bumpUsage);
        return 0;
      default:
        if (a.startsWith('-')) {
          err
            ..writeln('Unknown argument: $a')
            ..writeln(bumpUsage);
          return 2;
        }
        names.add(a);
    }
  }

  HttpPubDev? http;
  HttpPubArchives? httpArchives;
  try {
    String? root;
    if (git == null || tree == null) {
      final ProcessResult top = await Process.run('git', <String>[
        'rev-parse',
        '--show-toplevel',
      ], workingDirectory: repo);
      if (top.exitCode != 0) {
        throw ReleasePlanException('Not in a git repository: ${top.stderr}');
      }
      root = (top.stdout as String).trim();
    }
    git ??= ProcessGit(root!);
    if (pubDev == null) {
      pubDev = http = HttpPubDev();
      archives ??= httpArchives = HttpPubArchives();
    }
    tree ??= DiskWorkingTree(root!);
    final Plan plan = await ReleasePlanner(
      git,
      pubDev,
      archives: archives,
    ).plan();
    final List<BumpTarget> targets = bumpTargets(plan, names);
    if (targets.isEmpty) {
      out.writeln('Nothing to bump: no package changed since its release.');
      return 0;
    }
    for (final BumpTarget t in targets) {
      out.writeln('${t.name}: ${t.version}');
    }
    out.writeln();
    final WorkingTree target = dryRun ? _DryRunTree(tree) : tree;
    out.write(
      bump(
        target,
        targets,
        released: <String, String>{
          for (final PackagePlan p in plan.packages)
            if (p.pubVersion != null) p.package.name: p.pubVersion!,
        },
      ),
    );
    if (dryRun) out.writeln('\nDry run: nothing was written.');
    return 0;
  } on ReleasePlanException catch (e) {
    err.writeln('error: ${e.message}');
    return 2;
  } finally {
    http?.close();
    httpArchives?.close();
  }
}

/// Reads [inner], keeps the writes in memory.
class _DryRunTree implements WorkingTree {
  _DryRunTree(this.inner);

  final WorkingTree inner;
  final Map<String, String> _written = <String, String>{};

  @override
  List<String> list() => inner.list();

  @override
  String? read(String path) => _written[path] ?? inner.read(path);

  @override
  void write(String path, String content) => _written[path] = content;
}
