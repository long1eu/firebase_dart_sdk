// A release round: publishes every package whose pubspec version at one commit is not on pub.dev
// yet, one `<package>-v<version>` tag at a time, in dependency order, after one confirmation.
//
// It builds on release_plan.dart (the list of packages, their pub.dev versions and `--check-tag`)
// and, like it, keeps git, GitHub (`gh`), pub.dev and the clock behind interfaces, so that the tests
// run without a network, a repository or real tags. See tool/README.md.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'release_plan.dart';
import 'semver.dart';

// ---------------------------------------------------------------------------------------------
// What the round needs from the outside

/// One line that `git grep` found.
typedef GrepHit = ({String path, int line, String text});

/// The git commands of a round, on top of the ones release_plan reads with.
abstract interface class RoundGit implements Git {
  /// Fetches the remote's branches and tags.
  Future<void> fetch();

  /// The commit [ref] names. Throws a [ReleasePlanException] when it names none.
  Future<String> resolve(String ref);

  /// Whether [commit] is [ref] or an ancestor of it.
  Future<bool> isAncestor(String commit, String ref);

  /// The commit the tag points at on the remote, or null when the remote has no such tag.
  Future<String?> remoteTagCommit(String tag);

  /// Creates the tag on the remote, pointing at [commit]. No local tag is made.
  Future<void> pushTag(String tag, String commit);

  /// The lines of the files under [path] at [ref] that match the extended regular expression
  /// [pattern].
  Future<List<GrepHit>> grep(String ref, String pattern, String path);
}

/// A GitHub Actions run, as `gh run list` and `gh run view` give it.
class WorkflowRun {
  WorkflowRun({
    required this.id,
    required this.status,
    required this.conclusion,
    required this.url,
    required this.headSha,
    this.headBranch = '',
    this.createdAt = '',
  });

  factory WorkflowRun.fromJson(Map<String, Object?> json) => WorkflowRun(
    id: json['databaseId']! as int,
    status: (json['status'] as String?) ?? '',
    conclusion: (json['conclusion'] as String?) ?? '',
    url: (json['url'] as String?) ?? '',
    headSha: (json['headSha'] as String?) ?? '',
    headBranch: (json['headBranch'] as String?) ?? '',
    createdAt: (json['createdAt'] as String?) ?? '',
  );

  final int id;

  /// `queued`, `in_progress`, `waiting`, `completed`, ...
  final String status;

  /// `success`, `failure`, `cancelled`, ... once [status] is `completed`, else empty.
  final String conclusion;
  final String url;
  final String headSha;

  /// The branch or, for a tag push, the tag.
  final String headBranch;
  final String createdAt;

  bool get completed => status == 'completed';
  bool get succeeded => completed && conclusion == 'success';
}

/// The GitHub queries of a round.
abstract interface class GitHub {
  /// The latest run of `ci.yml` for a push to main on [commit], or null when there is none.
  Future<WorkflowRun?> ciRun(String commit);

  /// The runs of `publish.yml` for the tag [tag], newest first.
  Future<List<WorkflowRun>> publishRuns(String tag);

  /// The run [id] as it is now.
  Future<WorkflowRun> run(int id);

  /// The log of the failed steps of run [id] (`gh run view --log-failed`).
  Future<String> failedLog(int id);
}

/// What pub prints when the package's pub.dev admin page does not allow publishing from GitHub
/// Actions.
const String githubPublishingDisabled = 'publishing from github is not enabled';

/// The versions of a package on pub.dev.
abstract interface class PubVersions implements PubDev {
  /// Every version of [package] on pub.dev, or null when pub.dev has no such package. Never
  /// cached: the round polls it.
  Future<List<String>?> versions(String package);

  /// The versions of [package] that are retracted on pub.dev: pub does not pick them for a new
  /// resolution, so they meet no constraint for the order.
  Future<Set<String>> retractedVersions(String package);
}

/// Time, so that the tests do not wait.
abstract interface class Clock {
  DateTime now();
  Future<void> sleep(Duration duration);
}

class SystemClock implements Clock {
  const SystemClock();

  @override
  DateTime now() => DateTime.now();

  @override
  Future<void> sleep(Duration duration) => Future<void>.delayed(duration);
}

/// How long the round waits, and how often it looks.
class RoundTimings {
  const RoundTimings({
    this.poll = const Duration(seconds: 15),
    this.runAppears = const Duration(minutes: 5),
    this.runCompletes = const Duration(minutes: 45),
    this.pubDevShows = const Duration(minutes: 10),
  });

  /// Between two looks at a run or at pub.dev.
  final Duration poll;

  /// From the tag push until its publish.yml run shows up.
  final Duration runAppears;

  /// Until that run completes (its two jobs time out after 10 and 20 minutes, plus queueing).
  final Duration runCompletes;

  /// From a successful run until pub.dev lists the version: pub.dev says it can take up to ten
  /// minutes.
  final Duration pubDevShows;
}

// ---------------------------------------------------------------------------------------------
// Pubspecs and the order

/// The package names under the top-level [section] (`dependencies`, `dev_dependencies`) of a
/// pubspec.
Set<String> pubspecSection(String pubspec, String section) =>
    pubspecConstraints(pubspec, section).keys.toSet();

/// The packages under the top-level [section] of a pubspec with their version constraint, as
/// written (quotes kept): the inline value (`^0.2.0`, `'>=0.2.0 <0.4.0'`), or the `version:` of a
/// map; null when there is none (a path, git or sdk dependency without a version).
Map<String, String?> pubspecConstraints(String pubspec, String section) =>
    <String, String?>{
      for (final DependencyEntry e in dependencyEntries(pubspec, section))
        e.name: e.constraint,
    };

/// One dependency of a pubspec section, with the line (0-based) that holds its constraint.
typedef DependencyEntry = ({String name, String? constraint, int? line});

/// The dependencies under the top-level [section] of [pubspec], in order.
List<DependencyEntry> dependencyEntries(String pubspec, String section) {
  final List<DependencyEntry> out = <DependencyEntry>[];
  final List<String> lines = pubspec.split('\n');
  bool inside = false;
  int? indent;
  String? current;
  int? nested;
  void close() {
    if (current != null) {
      out.add((name: current!, constraint: null, line: null));
      current = null;
    }
  }

  for (int i = 0; i < lines.length; i++) {
    final String line = _stripComment(lines[i]);
    if (line.trim().isEmpty) continue;
    final int lead = line.length - line.trimLeft().length;
    if (lead == 0) {
      close();
      inside = line.trimRight() == '$section:';
      indent = null;
      continue;
    }
    if (!inside) continue;
    indent ??= lead;
    if (lead == indent) {
      close();
      final RegExpMatch? m = RegExp(
        r'^\s*([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*?)\s*$',
      ).firstMatch(line);
      if (m == null) continue;
      if (m.group(2)!.isEmpty) {
        current = m.group(1);
        nested = null;
      } else {
        out.add((name: m.group(1)!, constraint: m.group(2), line: i));
      }
      continue;
    }
    if (current != null && lead > indent) {
      nested ??= lead;
      if (lead != nested) continue;
      final RegExpMatch? m = RegExp(
        r'^\s*version\s*:\s*(.+?)\s*$',
      ).firstMatch(line);
      if (m != null) {
        out.add((name: current!, constraint: m.group(1), line: i));
        current = null;
      }
    }
  }
  close();
  return out;
}

/// [line] without a trailing ` # comment`; a whole-line comment becomes empty.
String _stripComment(String line) {
  if (line.trimLeft().startsWith('#')) return '';
  return line.replaceFirst(RegExp(r'\s+#.*$'), '');
}

/// An edge of the order: [from] needs [to] on pub.dev first. [met] is a dev edge whose constraint
/// a version already on pub.dev meets: it orders the round for a hand publish only.
typedef Edge = ({String from, String to, bool dev, bool met});

/// The packages of [pubspecs] (name to pubspec) that each one needs on pub.dev first, through
/// `dependencies` or `dev_dependencies`, among the packages of [pubspecs] only. With [published] (a
/// package's versions on pub.dev, without the retracted ones), a dependency whose constraint some
/// published version already satisfies is no edge: pub resolves it today, so either order
/// publishes. A constraint this tool cannot read counts as an edge.
///
/// A dev dependency is always an edge, marked [Edge.dev] (and [Edge.met] when pub.dev already
/// meets its constraint): a tag publish resolves it inside the repository, but a hand publish
/// (publish_first_version.sh) resolves it from pub.dev, together with the rest of the round, so it
/// needs the round's version there first (cloud_functions_dart_platform failed by hand while its
/// dev dependency firebase_auth_dart_platform 0.3.2 was not out yet).
List<Edge> roundEdges(
  Map<String, String> pubspecs, {
  Map<String, List<String>> published = const <String, List<String>>{},
}) {
  final List<Edge> edges = <Edge>[];
  for (final String name in pubspecs.keys.toList()..sort()) {
    final String pubspec = pubspecs[name]!;
    final Map<String, String?> deps = pubspecConstraints(
      pubspec,
      'dependencies',
    );
    final Map<String, String?> dev = pubspecConstraints(
      pubspec,
      'dev_dependencies',
    );
    for (final String to in <String>{
      ...deps.keys,
      ...dev.keys,
    }.toList()..sort()) {
      if (to == name || !pubspecs.containsKey(to)) continue;
      final bool isDev = !deps.containsKey(to);
      final bool met = constraintMetOnPubDev(
        isDev ? dev[to] : deps[to],
        published[to],
      );
      if (met && !isDev) continue;
      edges.add((from: name, to: to, dev: isDev, met: met));
    }
  }
  return edges;
}

/// Whether some version of [versions] (on pub.dev) satisfies [constraint] (as a pubspec writes it;
/// null is a dependency without a version, which any version satisfies). False when [versions] is
/// null or empty, or the constraint cannot be read.
bool constraintMetOnPubDev(String? constraint, List<String>? versions) {
  if (versions == null || versions.isEmpty) return false;
  if (constraint == null) return true;
  final VersionConstraint? c = VersionConstraint.tryParse(constraint);
  return c != null && c.allowsAny(versions);
}

/// A cycle of the order through a dev dependency, and the package of it that goes [first], before
/// its dev dependency is on pub.dev.
typedef DevCycle = ({String first, List<String> cycle});

/// [names] in an order where every package comes after the packages it needs ([edges]); ties go
/// by name. A cycle of `dependencies` alone throws a [ReleasePlanException] naming it. A cycle
/// through a dev dependency does not: a tag publish resolves dev dependencies inside the
/// repository, so the order keeps every other edge and adds the cycle to [devCycles].
List<String> dependencyOrder(
  Iterable<String> names,
  List<Edge> edges, {
  List<DevCycle>? devCycles,
}) {
  final List<String> all = names.toSet().toList()..sort();
  Map<String, Set<String>> needsOf({required bool dev}) {
    final Map<String, Set<String>> needs = <String, Set<String>>{
      for (final String n in all) n: <String>{},
    };
    for (final Edge e in edges) {
      if ((dev || !e.dev) &&
          needs.containsKey(e.from) &&
          needs.containsKey(e.to)) {
        needs[e.from]!.add(e.to);
      }
    }
    return needs;
  }

  final Map<String, Set<String>> hard = needsOf(dev: false);
  final Map<String, Set<String>> every = needsOf(dev: true);
  final List<String> order = <String>[];
  final Set<String> done = <String>{};
  String? ready(Map<String, Set<String>> needs) => all
      .where((String n) => !done.contains(n) && done.containsAll(needs[n]!))
      .firstOrNull;
  while (order.length < all.length) {
    String? next = ready(every);
    if (next == null) {
      // Break the cycle at a package on it, so that no dev edge off the cycle is dropped.
      final List<String> candidates = <String>[
        for (final String n in all)
          if (!done.contains(n) && done.containsAll(hard[n]!)) n,
      ];
      if (candidates.isEmpty) {
        throw ReleasePlanException(
          'The packages need each other: ${_cycle(hard, done).join(' -> ')}. pub cannot publish '
          'either before the other; break the cycle (a dev dependency can go through a path '
          'override that is not published) or publish one by hand.',
        );
      }
      List<String>? cycle;
      for (final String c in candidates) {
        cycle = _cycleThrough(every, done, c);
        if (cycle != null) {
          next = c;
          break;
        }
      }
      next ??= candidates.first;
      devCycles?.add((first: next, cycle: cycle ?? _cycle(every, done, next)));
    }
    order.add(next);
    done.add(next);
  }
  return order;
}

/// A cycle of [needs] among the packages not [done] that goes through [start], or null.
List<String>? _cycleThrough(
  Map<String, Set<String>> needs,
  Set<String> done,
  String start,
) {
  final Set<String> seen = <String>{};
  List<String>? walk(String at) {
    for (final String n in needs[at]!.toList()..sort()) {
      if (done.contains(n)) continue;
      if (n == start) return <String>[at, start];
      if (!seen.add(n)) continue;
      final List<String>? rest = walk(n);
      if (rest != null) return <String>[at, ...rest];
    }
    return null;
  }

  return walk(start);
}

List<String> _cycle(
  Map<String, Set<String>> needs,
  Set<String> done, [
  String? start,
]) {
  // Every package left has an unpublished need that is left too, so walking needs finds a cycle.
  String at = start ?? needs.keys.firstWhere((String n) => !done.contains(n));
  final List<String> path = <String>[];
  while (!path.contains(at)) {
    path.add(at);
    at = (needs[at]!.where((String n) => !done.contains(n)).toList()..sort())
        .first;
  }
  return <String>[...path.sublist(path.indexOf(at)), at];
}

// ---------------------------------------------------------------------------------------------
// The checks before any tag

/// The package folders that publish.yml may publish: its `for candidate in ...; do` list.
List<String> publishAllowList(String publishYml) {
  final RegExpMatch? m = RegExp(
    r'for candidate in\s*\\?\s*\n([\s\S]*?);\s*do',
  ).firstMatch(publishYml);
  if (m == null) return const <String>[];
  return m
      .group(1)!
      .split(RegExp(r'[\s\\]+'))
      .where((String s) => s.isNotEmpty)
      .toList();
}

/// Whether [changelog] has a `## <version>` heading (as publish.yml checks it) that does not still
/// say `(unreleased)`.
bool hasVersionHeading(String changelog, String version) =>
    versionHeadingLine(const LineSplitter().convert(changelog), version) >= 0;

/// A line that keeps the old-version check off itself.
const String ignoreMarker = 'release-round: ignore';

/// The `<version>` of [line] as a whole version, not part of a longer one (0.3.3 is not in
/// 10.3.3, 0.3.31 or 0.3.3-dev.1).
RegExp versionToken(String version) =>
    RegExp('(?<![\\w.])${RegExp.escape(version)}(?![\\w.+-])');

/// The hits of [hits] (lines of lib/) that hold [oldVersion] inside a string literal: a version
/// constant left at the previous release. Comments and lines with [ignoreMarker] are left out.
List<GrepHit> oldVersionLiterals(List<GrepHit> hits, String oldVersion) {
  final RegExp token = versionToken(oldVersion);
  return <GrepHit>[
    for (final GrepHit h in hits)
      if (!h.text.trimLeft().startsWith('//') &&
          !h.text.contains(ignoreMarker) &&
          _inStringLiteral(h.text, token))
        h,
  ];
}

bool _inStringLiteral(String line, RegExp token) {
  for (final RegExpMatch m in token.allMatches(line)) {
    final String before = line.substring(0, m.start);
    final String after = line.substring(m.end);
    for (final String q in const <String>["'", '"']) {
      if (q.allMatches(before).length.isOdd && after.contains(q)) return true;
    }
  }
  return false;
}

/// The pattern for the version constants of lib/: `packageVersion` (lib/src/version.dart),
/// `sdkVersion` (cloud_firestore_dart's core/version.dart) and `clientVersion`
/// (firebase_auth_providers_dart's firebase_auth.dart), assigned a literal.
const String versionConstantPattern =
    r'(^|[^A-Za-z0-9_$])(packageVersion|sdkVersion|clientVersion)[[:space:]]*=[^>=]';

/// The constants of [hits] whose literal holds a version other than [version].
List<(GrepHit, String)> versionConstantMismatches(
  List<GrepHit> hits,
  String version,
) {
  final RegExp literal = RegExp(r'''['"]([^'"]*)['"]''');
  final RegExp anyVersion = RegExp(r'(?<![\w.])\d+\.\d+\.\d+(?:-[\w.]+)?');
  final List<(GrepHit, String)> out = <(GrepHit, String)>[];
  for (final GrepHit h in hits) {
    final String? value = literal.firstMatch(h.text)?.group(1);
    if (value == null) continue;
    final String? found = anyVersion.firstMatch(value)?.group(0);
    if (found != null && found != version) out.add((h, found));
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// The round

/// One package of the round.
class RoundPackage {
  RoundPackage(this.package, this.pubVersion);

  final Package package;

  /// The latest version on pub.dev before the round.
  final String pubVersion;

  String get name => package.name;
  String get version => package.version!;
  String get tag => '$name-v$version';
}

/// What [ReleaseRound.prepare] found.
class RoundPlan {
  RoundPlan({
    required this.ref,
    required this.commit,
    required this.ciRun,
    required this.order,
    required this.edges,
    required this.problems,
    required this.notes,
    required this.existingTags,
    this.skipped = const <String>[],
  });

  final String ref;
  final String commit;
  final WorkflowRun? ciRun;

  /// The packages to publish, in the order to tag them.
  final List<RoundPackage> order;
  final List<Edge> edges;

  /// What stops the round before any tag, one line each.
  final List<String> problems;

  /// What the maintainer should know but does not stop the round.
  final List<String> notes;

  /// Tags of [order] that the remote already has at [commit] (an earlier, interrupted round).
  final Set<String> existingTags;

  /// The packages of the round that `--skip` leaves out, by name.
  final List<String> skipped;

  bool get ok => problems.isEmpty;
}

/// Stops the round at a package.
class RoundFailure implements Exception {
  RoundFailure(this.package, this.message, {this.runUrl, this.handCommand});

  final RoundPackage package;
  final String message;
  final String? runUrl;

  /// The command that publishes the package by hand, when pub.dev refused the run because
  /// publishing from GitHub is not enabled for it.
  final String? handCommand;

  @override
  String toString() => message;
}

class ReleaseRound {
  ReleaseRound({
    required this.git,
    required this.gitHub,
    required this.pub,
    required this.out,
    this.clock = const SystemClock(),
    this.timings = const RoundTimings(),
    this.archives,
  });

  final RoundGit git;
  final GitHub gitHub;
  final PubVersions pub;
  final StringSink out;
  final Clock clock;
  final RoundTimings timings;

  /// pub.dev's archives, the release_plan base of a version without a tag.
  final PubArchives? archives;

  /// Reads everything at [ref] and runs every check; pushes nothing. [from] drops the packages
  /// before it in the order; [skip] drops those packages wherever they are.
  Future<RoundPlan> prepare({
    String ref = 'origin/main',
    String mainRef = 'origin/main',
    String? from,
    Iterable<String> skip = const <String>[],
  }) async {
    final List<String> problems = <String>[];
    final List<String> notes = <String>[];
    final String commit = await git.resolve(ref);

    // The commit: on main, and main's CI passed on it.
    if (!await git.isAncestor(commit, mainRef)) {
      problems.add('$ref ($commit) is not on $mainRef');
    }
    final WorkflowRun? ci = await gitHub.ciRun(commit);
    if (ci == null) {
      problems.add('no ci.yml run for a push to main on $commit');
    } else if (!ci.succeeded) {
      problems.add(
        'the ci.yml run on $commit has not succeeded '
        '(${ci.completed ? ci.conclusion : ci.status}): ${ci.url}',
      );
    }

    // The packages whose pubspec version is not on pub.dev.
    final ReleasePlanner planner = ReleasePlanner(
      git,
      pub,
      ref: commit,
      archives: archives,
    );
    final Plan plan = await planner.plan();
    final List<RoundPackage> members = <RoundPackage>[];
    final Map<String, List<String>> published = <String, List<String>>{};
    final Set<String> unpublishedFirst = <String>{};
    for (final PackagePlan p in plan.packages) {
      final String version = p.package.version!;
      if (!p.onPubDev) {
        unpublishedFirst.add(p.package.name);
        notes.add(
          '${p.package.name} $version is not on pub.dev: its first version is published by hand '
          '(tool/publish_first_version.sh), not in this round',
        );
        continue;
      }
      final List<String> versions = await pub.versions(p.package.name) ?? [];
      final Set<String> retracted = await pub.retractedVersions(p.package.name);
      published[p.package.name] = <String>[
        for (final String v in versions)
          if (!retracted.contains(v)) v,
      ];
      if (versions.contains(version) || p.pubVersion == version) {
        if (p.needsRelease) {
          notes.add(
            '${p.package.name} has changes since ${p.pubVersion} but its pubspec is still at '
            '$version: not in this round',
          );
        }
        continue;
      }
      members.add(RoundPackage(p.package, p.pubVersion!));
    }

    // The order.
    final Map<String, String> pubspecs = <String, String>{};
    for (final RoundPackage m in members) {
      pubspecs[m.name] = (await git.show(
        commit,
        '${m.package.dir}/pubspec.yaml',
      ))!;
    }
    final List<Edge> edges = roundEdges(pubspecs, published: published);
    List<RoundPackage> order;
    try {
      final List<DevCycle> devCycles = <DevCycle>[];
      final List<String> names = dependencyOrder(
        pubspecs.keys,
        edges,
        devCycles: devCycles,
      );
      for (final DevCycle c in devCycles) {
        notes.add(
          'a cycle through dev dependencies, ignored for the order: ${c.cycle.join(' -> ')}. '
          'Fine for tag publishes (publish.yml resolves dev dependencies inside the repository); '
          '${c.first} goes first, so it cannot be published by hand '
          '(publish_first_version.sh) before its dev dependencies are on pub.dev',
        );
      }
      order = <RoundPackage>[
        for (final String n in names) members.firstWhere((m) => m.name == n),
      ];
    } on ReleasePlanException catch (e) {
      problems.add(e.message);
      order = members;
    }
    // A package --skip leaves out is not published, so what it needs does not matter here.
    for (final RoundPackage m in members.where((m) => !skip.contains(m.name))) {
      for (final String first in unpublishedFirst) {
        if (pubspecSection(pubspecs[m.name]!, 'dependencies').contains(first) ||
            pubspecSection(
              pubspecs[m.name]!,
              'dev_dependencies',
            ).contains(first)) {
          problems.add(
            '${m.name} needs $first, which is not on pub.dev: publish it by hand first',
          );
        }
      }
    }

    // --from and --skip.
    final List<RoundPackage> round = order;
    final Set<String> fromLeftOut = <String>{};
    if (from != null) {
      final int at = order.indexWhere((RoundPackage m) => m.name == from);
      if (at < 0) {
        problems.add(
          '--from $from: $from is not in this round (already on pub.dev at its pubspec version, '
          'or not a published package)',
        );
      } else {
        fromLeftOut.addAll(order.take(at).map((RoundPackage m) => m.name));
        if (fromLeftOut.isNotEmpty) {
          notes.add('--from $from: left out ${fromLeftOut.join(', ')}');
        }
      }
    }
    final Set<String> skipped = <String>{};
    for (final String s in skip) {
      if (!plan.packages.any((PackagePlan p) => p.package.name == s)) {
        problems.add('--skip $s: $s is not a package of this repository');
      } else if (!round.any((RoundPackage m) => m.name == s)) {
        problems.add(
          '--skip $s: $s is not in this round (already on pub.dev at its pubspec version, or '
          'not on pub.dev at all)',
        );
      } else {
        skipped.add(s);
      }
    }
    order = <RoundPackage>[
      for (final RoundPackage m in round)
        if (!fromLeftOut.contains(m.name) && !skipped.contains(m.name)) m,
    ];
    final Set<String> kept = order.map((RoundPackage m) => m.name).toSet();
    for (final Edge e in edges) {
      if (!kept.contains(e.from) || e.met) continue;
      if (fromLeftOut.contains(e.to)) {
        problems.add(
          '--from $from leaves out ${e.to}, which ${e.from} needs and which is not on pub.dev '
          'at its pubspec version yet',
        );
      } else if (skipped.contains(e.to)) {
        problems.add(
          '--skip ${e.to} leaves out ${e.to}, which ${e.from} needs and which is not on pub.dev '
          'at its pubspec version yet',
        );
      }
    }

    // Automated publishing. pub.dev does not show a package's admin settings, so this is a guess: a
    // latest version without its tag in the repository was published by hand, and a package that was
    // only ever published by hand may not have publishing from GitHub turned on.
    final List<String> byHand = <String>[
      for (final RoundPackage m in order)
        if (await git.tagCommit('${m.name}-v${m.pubVersion}') == null)
          '${m.name} (${m.pubVersion})',
    ];
    if (byHand.isNotEmpty) {
      notes.add(
        'probably no automated publishing on pub.dev yet: ${byHand.join(', ')}. Their latest '
        'version has no <package>-v<version> tag here, so it was published by hand (a guess: '
        'pub.dev does not show its admin settings). Before tagging, check '
        'https://pub.dev/packages/<package>/admin > Automated publishing (tool/README.md, "Owner '
        'setup, once", step 3)',
      );
    }

    // The checks of each package.
    final List<String> allowed = publishAllowList(
      await git.show(commit, '.github/workflows/publish.yml') ?? '',
    );
    final Set<String> existing = <String>{};
    for (final RoundPackage m in order) {
      problems.addAll(
        await _checkPackage(m, commit, planner, allowed, existing),
      );
    }

    return RoundPlan(
      ref: ref,
      commit: commit,
      ciRun: ci,
      order: order,
      edges: edges,
      problems: problems,
      notes: notes,
      existingTags: existing,
      skipped: skipped.toList()..sort(),
    );
  }

  Future<List<String>> _checkPackage(
    RoundPackage m,
    String commit,
    ReleasePlanner planner,
    List<String> allowed,
    Set<String> existing,
  ) async {
    final List<String> problems = <String>[];
    final String dir = m.package.dir;
    if (!allowed.contains(dir)) {
      problems.add(
        '${m.name}: $dir is not in the `for candidate in` list of .github/workflows/publish.yml, '
        'which would fail its tag with "No publishable package is named ${m.name}"',
      );
    }

    final TagCheck check = await planner.checkTag(m.tag);
    if (!check.ok) {
      problems.add('${m.name}: --check-tag ${m.tag}: ${check.message}');
    }

    final String? changelog = await git.show(commit, '$dir/CHANGELOG.md');
    if (changelog == null) {
      problems.add('${m.name}: no $dir/CHANGELOG.md');
    } else if (!hasVersionHeading(changelog, m.version)) {
      final String? unreleased = const LineSplitter()
          .convert(changelog)
          .where(
            (String l) =>
                l.startsWith('## ') &&
                l.contains(m.version) &&
                l.toLowerCase().contains('(unreleased)'),
          )
          .firstOrNull;
      problems.add(
        unreleased == null
            ? '${m.name}: $dir/CHANGELOG.md has no "## ${m.version}" heading'
            : '${m.name}: $dir/CHANGELOG.md still says "$unreleased"; make it "## ${m.version}"',
      );
    } else if (versionSection(
      changelog,
      m.version,
    )!.any((String l) => l.trim() == changelogPlaceholder)) {
      problems.add(
        '${m.name}: the "## ${m.version}" section of $dir/CHANGELOG.md still has the placeholder '
        '"$changelogPlaceholder" from bump.dart; write the real entry',
      );
    }

    final List<GrepHit> constants = await git.grep(
      commit,
      versionConstantPattern,
      '$dir/lib',
    );
    for (final (GrepHit h, String found) in versionConstantMismatches(
      constants,
      m.version,
    )) {
      problems.add(
        '${m.name}: ${h.path}:${h.line} says $found, the pubspec says ${m.version}: '
        '${h.text.trim()}',
      );
    }
    final List<GrepHit> old = oldVersionLiterals(
      await git.grep(commit, RegExp.escape(m.pubVersion), '$dir/lib'),
      m.pubVersion,
    );
    for (final GrepHit h in old) {
      problems.add(
        '${m.name}: ${h.path}:${h.line} still has the previous version ${m.pubVersion}: '
        '${h.text.trim()}',
      );
    }

    final String? tagged = await git.remoteTagCommit(m.tag);
    if (tagged != null) {
      if (tagged == commit) {
        existing.add(m.tag);
      } else {
        problems.add(
          '${m.name}: the tag ${m.tag} is already on the remote at $tagged, not at $commit, and '
          '${m.version} is not on pub.dev. If its run is still going, wait for it and run again; '
          'if it failed, an admin deletes the tag (git push origin :refs/tags/${m.tag}) so that '
          'the round can tag this commit',
        );
      }
    }
    return problems;
  }

  /// The plan as text.
  String describe(RoundPlan plan) {
    final StringBuffer b = StringBuffer()
      ..writeln('Release round at ${plan.ref} = ${plan.commit}')
      ..writeln(
        plan.ciRun == null
            ? 'CI: no ci.yml push run on this commit'
            : 'CI: ${plan.ciRun!.completed ? plan.ciRun!.conclusion : plan.ciRun!.status} '
                  '${plan.ciRun!.url}',
      )
      ..writeln();
    if (plan.order.isEmpty) {
      b.writeln(
        plan.skipped.isEmpty
            ? 'Nothing to publish: every pubspec version is on pub.dev.'
            : 'Nothing to publish: every other pubspec version is on pub.dev.',
      );
    } else {
      b.writeln('Tags, in this order (each waits for the one before it):');
      final int width = plan.order
          .map((RoundPackage m) => m.tag.length)
          .reduce((int a, int b) => a > b ? a : b);
      for (int i = 0; i < plan.order.length; i++) {
        final RoundPackage m = plan.order[i];
        final List<String> needs = <String>[
          for (final Edge e in plan.edges)
            if (e.from == m.name) e.dev ? '${e.to} (dev)' : e.to,
        ];
        b.writeln(
          '  ${(i + 1).toString().padLeft(2)}. ${m.tag.padRight(width)}  '
          '${m.pubVersion} -> ${m.version}'
          '${needs.isEmpty ? '' : '  after ${needs.join(', ')}'}'
          '${plan.existingTags.contains(m.tag) ? '  (tag already pushed)' : ''}',
        );
      }
    }
    if (plan.skipped.isNotEmpty) {
      b
        ..writeln()
        ..writeln('Skipped (--skip), not tagged in this round:');
      for (final String n in plan.skipped) {
        b.writeln('  - $n');
      }
    }
    if (plan.notes.isNotEmpty) {
      b.writeln();
      for (final String n in plan.notes) {
        b.writeln('note: $n');
      }
    }
    b.writeln();
    if (plan.ok) {
      b.writeln(
        'Checks passed: CI, publish.yml list, --check-tag, CHANGELOG heading, version constants, '
        'no previous version left in lib/.',
      );
    } else {
      b.writeln('Checks failed:');
      for (final String p in plan.problems) {
        b.writeln('  - $p');
      }
    }
    return b.toString();
  }

  /// Tags the packages of [plan] one by one and waits for each to be on pub.dev. Throws a
  /// [RoundFailure] at the first package that does not make it.
  Future<void> publish(RoundPlan plan) async {
    for (final RoundPackage m in plan.order) {
      if ((await pub.versions(m.name) ?? const <String>[]).contains(
        m.version,
      )) {
        out.writeln('${m.tag}: already on pub.dev, skipped');
        continue;
      }
      final String? tagged = await git.remoteTagCommit(m.tag);
      if (tagged == null) {
        out.writeln('${m.tag}: pushing the tag at ${plan.commit}');
        await git.pushTag(m.tag, plan.commit);
      } else if (tagged != plan.commit) {
        throw RoundFailure(
          m,
          'the tag ${m.tag} is on the remote at $tagged, not at ${plan.commit}',
        );
      } else {
        out.writeln('${m.tag}: the tag is already pushed, waiting for its run');
      }
      final WorkflowRun run = await _waitForRun(m, plan.commit);
      out.writeln('${m.tag}: published by ${run.url}, waiting for pub.dev');
      await _waitForPubDev(m, run);
      out.writeln('${m.tag}: ${m.name} ${m.version} is on pub.dev');
    }
  }

  Future<WorkflowRun> _waitForRun(RoundPackage m, String commit) async {
    final DateTime appearBy = clock.now().add(timings.runAppears);
    WorkflowRun? run;
    while (true) {
      run = (await gitHub.publishRuns(
        m.tag,
      )).where((WorkflowRun r) => r.headSha == commit).firstOrNull;
      if (run != null) break;
      if (!clock.now().isBefore(appearBy)) {
        throw RoundFailure(
          m,
          'no "Publish to pub.dev" run started for ${m.tag} within '
          '${timings.runAppears.inMinutes} minutes',
        );
      }
      await clock.sleep(timings.poll);
    }
    out.writeln('${m.tag}: run ${run.url}');
    final DateTime doneBy = clock.now().add(timings.runCompletes);
    String last = '';
    while (true) {
      if (run!.completed) {
        if (run.succeeded) return run;
        String log = '';
        try {
          log = await gitHub.failedLog(run.id);
        } on Object {
          // The log is a hint only; the failure stands without it.
        }
        final bool disabled = log.toLowerCase().contains(
          githubPublishingDisabled,
        );
        throw RoundFailure(
          m,
          'the "Publish to pub.dev" run for ${m.tag} ended with ${run.conclusion}'
          '${disabled ? ': pub.dev says publishing from GitHub is not enabled for ${m.name}' : ''}',
          runUrl: run.url,
          handCommand: disabled
              ? 'CONFIRM=publish tool/publish_first_version.sh ${m.name} $commit'
              : null,
        );
      }
      if (run.status != last) {
        last = run.status;
        out.writeln(
          '${m.tag}: ${run.status}'
          '${run.status == 'waiting' ? ' (the pub.dev environment still asks for an approval: see "Owner setup, once" in tool/README.md)' : ''}',
        );
      }
      if (!clock.now().isBefore(doneBy)) {
        throw RoundFailure(
          m,
          'the run for ${m.tag} did not complete within ${timings.runCompletes.inMinutes} minutes',
          runUrl: run.url,
        );
      }
      await clock.sleep(timings.poll);
      run = await gitHub.run(run.id);
    }
  }

  Future<void> _waitForPubDev(RoundPackage m, WorkflowRun run) async {
    final DateTime by = clock.now().add(timings.pubDevShows);
    while (true) {
      if ((await pub.versions(m.name) ?? const <String>[]).contains(
        m.version,
      )) {
        return;
      }
      if (!clock.now().isBefore(by)) {
        throw RoundFailure(
          m,
          'the run succeeded, but pub.dev does not list ${m.name} ${m.version} after '
          '${timings.pubDevShows.inMinutes} minutes',
          runUrl: run.url,
        );
      }
      await clock.sleep(timings.poll);
    }
  }
}

/// What to print when the round stops at [f].
String failureReport(RoundFailure f, String command) {
  final StringBuffer b = StringBuffer()
    ..writeln('The round stopped at ${f.package.name} ${f.package.version}.')
    ..writeln('  ${f.message}');
  if (f.runUrl != null) b.writeln('  run: ${f.runUrl}');
  if (f.handCommand != null) {
    b
      ..writeln()
      ..writeln(
        'Automated publishing is off for ${f.package.name} on pub.dev. Either turn it on '
        '(https://pub.dev/packages/${f.package.name}/admin) and rerun the run, or publish this '
        'version by hand from the same commit:',
      )
      ..writeln('  ${f.handCommand}')
      ..writeln(
        'then run the command below; the round skips a version that is on pub.dev.',
      );
  }
  b
    ..writeln()
    ..writeln(
      'The packages before it are on pub.dev; nothing after it was tagged. To resume:',
    )
    ..writeln(
      '  - if the cause is outside the commit (pub.dev, GitHub, a flaky step): fix it, rerun the '
      'run (gh run rerun <run id> --failed), then',
    )
    ..writeln('      $command --from ${f.package.name}')
    ..writeln(
      '    (the script sees the tag on this commit and waits for its run);',
    )
    ..writeln(
      '  - if the fix needs a new commit: an admin deletes the tag '
      '(git push origin :refs/tags/${f.package.tag}), merge the fix, wait for CI on main, then run '
      'the same command on the new main. Packages already on pub.dev are skipped.',
    );
  return b.toString();
}

// ---------------------------------------------------------------------------------------------
// The real git, gh and pub.dev

Future<ProcessResult> _run(String exe, List<String> args, String root) =>
    Process.run(exe, args, workingDirectory: root, stdoutEncoding: utf8);

Future<String> _ok(String exe, List<String> args, String root) async {
  final ProcessResult r = await _run(exe, args, root);
  if (r.exitCode != 0) {
    throw ReleasePlanException(
      '$exe ${args.join(' ')} failed: ${(r.stderr as String).trim()}',
    );
  }
  return r.stdout as String;
}

/// [RoundGit] by running `git` in [root], with the remote [remote].
class ProcessRoundGit extends ProcessGit implements RoundGit {
  ProcessRoundGit(super.root, {this.remote = 'origin'});

  final String remote;

  @override
  Future<void> fetch() async {
    await _ok('git', <String>['fetch', '-q', '--tags', remote], root);
  }

  @override
  Future<String> resolve(String ref) async => (await _ok('git', <String>[
    'rev-parse',
    '--verify',
    '$ref^{commit}',
  ], root)).trim();

  @override
  Future<bool> isAncestor(String commit, String ref) async =>
      (await _run('git', <String>[
        'merge-base',
        '--is-ancestor',
        commit,
        ref,
      ], root)).exitCode ==
      0;

  @override
  Future<String?> remoteTagCommit(String tag) async {
    final String text = await _ok('git', <String>[
      'ls-remote',
      '--tags',
      remote,
      'refs/tags/$tag',
      'refs/tags/$tag^{}',
    ], root);
    String? plain;
    String? peeled;
    for (final String line in const LineSplitter().convert(text)) {
      final List<String> parts = line.split('\t');
      if (parts.length != 2) continue;
      if (parts[1] == 'refs/tags/$tag^{}') peeled = parts[0];
      if (parts[1] == 'refs/tags/$tag') plain = parts[0];
    }
    return peeled ?? plain;
  }

  @override
  Future<void> pushTag(String tag, String commit) async {
    await _ok('git', <String>[
      'push',
      '-q',
      remote,
      '$commit:refs/tags/$tag',
    ], root);
  }

  @override
  Future<List<GrepHit>> grep(String ref, String pattern, String path) async {
    final ProcessResult r = await _run('git', <String>[
      'grep',
      '-n',
      '-I',
      '-E',
      '-e',
      pattern,
      ref,
      '--',
      path,
    ], root);
    if (r.exitCode == 1) return const <GrepHit>[];
    if (r.exitCode != 0) {
      throw ReleasePlanException(
        'git grep failed: ${(r.stderr as String).trim()}',
      );
    }
    final List<GrepHit> hits = <GrepHit>[];
    for (final String line in const LineSplitter().convert(
      r.stdout as String,
    )) {
      // <ref>:<path>:<line>:<text>
      final String rest = line.substring(ref.length + 1);
      final RegExpMatch? m = RegExp(r'^(.*?):(\d+):(.*)$').firstMatch(rest);
      if (m == null) continue;
      hits.add((
        path: m.group(1)!,
        line: int.parse(m.group(2)!),
        text: m.group(3)!,
      ));
    }
    return hits;
  }
}

/// [GitHub] by running `gh` in [root].
class ProcessGitHub implements GitHub {
  ProcessGitHub(this.root);

  final String root;

  static const String _fields =
      'databaseId,status,conclusion,url,headSha,headBranch,createdAt';

  List<WorkflowRun> _runs(String json) => <WorkflowRun>[
    for (final Object? r in jsonDecode(json) as List<Object?>)
      WorkflowRun.fromJson(
        (r! as Map<Object?, Object?>).cast<String, Object?>(),
      ),
  ];

  @override
  Future<WorkflowRun?> ciRun(String commit) async => _runs(
    await _ok('gh', <String>[
      'run',
      'list',
      '--workflow',
      'ci.yml',
      '--event',
      'push',
      '--branch',
      'main',
      '--commit',
      commit,
      '--limit',
      '1',
      '--json',
      _fields,
    ], root),
  ).firstOrNull;

  @override
  Future<List<WorkflowRun>> publishRuns(String tag) async => _runs(
    await _ok('gh', <String>[
      'run',
      'list',
      '--workflow',
      'publish.yml',
      '--branch',
      tag,
      '--limit',
      '20',
      '--json',
      _fields,
    ], root),
  ).where((WorkflowRun r) => r.headBranch == tag).toList();

  @override
  Future<String> failedLog(int id) =>
      _ok('gh', <String>['run', 'view', '$id', '--log-failed'], root);

  @override
  Future<WorkflowRun> run(int id) async => WorkflowRun.fromJson(
    (jsonDecode(
              await _ok('gh', <String>[
                'run',
                'view',
                '$id',
                '--json',
                _fields,
              ], root),
            )
            as Map<Object?, Object?>)
        .cast<String, Object?>(),
  );
}

/// [PubVersions] over HTTPS (`https://pub.dev/api/packages/<name>`). [latestVersion] (for
/// release_plan) is cached per package; [versions] never is.
class HttpPubVersions implements PubVersions {
  HttpPubVersions({this.host = 'https://pub.dev'});

  final String host;
  final Map<String, Future<Map<String, Object?>?>> _cache =
      <String, Future<Map<String, Object?>?>>{};
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'release_round (firebase_dart_sdk tool)';

  Future<Map<String, Object?>?> _get(String package) async {
    final Uri uri = Uri.parse('$host/api/packages/$package');
    try {
      final HttpClientRequest request = await _client.getUrl(uri);
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.pub.v2+json',
      );
      final HttpClientResponse response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final String body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 30));
      if (response.statusCode == 404) return null;
      if (response.statusCode != 200) {
        throw ReleasePlanException(
          'pub.dev answered ${response.statusCode} for $package',
        );
      }
      return (jsonDecode(body) as Map<Object?, Object?>)
          .cast<String, Object?>();
    } on ReleasePlanException {
      rethrow;
    } on Object catch (e) {
      throw ReleasePlanException('Cannot ask pub.dev about $package: $e');
    }
  }

  @override
  Future<String?> latestVersion(String package) async {
    final Map<String, Object?>? json = await (_cache[package] ??= _get(
      package,
    ));
    if (json == null) return null;
    if (json case {'latest': {'version': final String version}}) return version;
    throw ReleasePlanException('pub.dev gave no latest version for $package');
  }

  @override
  Future<List<String>?> versions(String package) async {
    final Map<String, Object?>? json = await _get(package);
    if (json == null) return null;
    return <String>[
      for (final Object? v in (json['versions'] as List<Object?>?) ?? const [])
        if (v case {'version': final String version}) version,
    ];
  }

  @override
  Future<Set<String>> retractedVersions(String package) async {
    final Map<String, Object?>? json = await _get(package);
    if (json == null) return const <String>{};
    return <String>{
      for (final Object? v in (json['versions'] as List<Object?>?) ?? const [])
        if (v case {'version': final String version, 'retracted': true})
          version,
    };
  }

  void close() => _client.close(force: true);
}

// ---------------------------------------------------------------------------------------------
// Command line

const String roundUsage = '''
Usage: dart tool/release_plan/bin/release_round.dart [options]

Publishes every package whose pubspec version at --ref is not on pub.dev yet: shows the plan, asks
once, then pushes one <package>-v<version> tag at a time in dependency order and waits for its
"Publish to pub.dev" run and for pub.dev to list the version before the next tag.

  --ref <ref>          the commit every tag points at (default origin/main, after a fetch); it must
                       be on origin/main and main's ci.yml run on it must have succeeded
  --from <package>     start at this package of the order (to resume after a failure)
  --skip <package>     leave this package out of the round; repeatable. Refused when a package
                       left in needs its unpublished version
  --dry-run            print the plan and the checks; push nothing
  --yes                do not ask for the confirmation
  --repo <dir>         the repository (default: the one of the current directory)
  -h, --help           this text

Exit codes: 0 done (or a dry run that passed), 1 a check or a publish failed, 2 an error.''';

/// Runs the command line with [args]; returns the exit code. The named arguments replace the real
/// git, gh, pub.dev, clock and terminal in tests.
Future<int> runRound(
  List<String> args, {
  RoundGit? git,
  GitHub? gitHub,
  PubVersions? pub,
  PubArchives? archives,
  Clock clock = const SystemClock(),
  RoundTimings timings = const RoundTimings(),
  Future<String?> Function()? readLine,
  StringSink? out,
  StringSink? err,
}) async {
  out ??= stdout;
  err ??= stderr;
  String ref = 'origin/main';
  String? repo;
  String? from;
  final List<String> skip = <String>[];
  bool dryRun = false;
  bool yes = false;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    String value() {
      if (i + 1 >= args.length) throw ReleasePlanException('$a needs a value');
      return args[++i];
    }

    try {
      switch (a) {
        case '--ref':
          ref = value();
        case '--from':
          from = value();
        case '--skip':
          skip.add(value());
        case '--repo':
          repo = value();
        case '--dry-run':
          dryRun = true;
        case '--yes':
          yes = true;
        case '-h' || '--help':
          out.writeln(roundUsage);
          return 0;
        default:
          throw ReleasePlanException('Unknown argument: $a');
      }
    } on ReleasePlanException catch (e) {
      err
        ..writeln(e.message)
        ..writeln(roundUsage);
      return 2;
    }
  }

  HttpPubVersions? http;
  HttpPubArchives? httpArchives;
  try {
    String root = repo ?? '.';
    if (git == null || gitHub == null) {
      root = (await _ok('git', <String>[
        'rev-parse',
        '--show-toplevel',
      ], root)).trim();
    }
    git ??= ProcessRoundGit(root);
    gitHub ??= ProcessGitHub(root);
    if (pub == null) {
      pub = http = HttpPubVersions();
      archives ??= httpArchives = HttpPubArchives();
    }
    final ReleaseRound round = ReleaseRound(
      git: git,
      gitHub: gitHub,
      pub: pub,
      out: out,
      clock: clock,
      timings: timings,
      archives: archives,
    );

    await git.fetch();
    final RoundPlan plan = await round.prepare(
      ref: ref,
      from: from,
      skip: skip,
    );
    out.write(round.describe(plan));
    if (!plan.ok) {
      err.writeln('\nNothing was pushed.');
      return 1;
    }
    if (plan.order.isEmpty) return 0;
    if (dryRun) {
      out.writeln('\nDry run: nothing was pushed.');
      return 0;
    }
    if (!yes) {
      out.write(
        '\nPush ${plan.order.length} tags at ${_abbrev(plan.commit)} and publish them? '
        'Type "yes": ',
      );
      final String? answer = await (readLine ?? _readStdinLine)();
      if (answer?.trim() != 'yes') {
        err.writeln('Not confirmed. Nothing was pushed.');
        return 1;
      }
    }
    try {
      await round.publish(plan);
    } on RoundFailure catch (f) {
      err.write(
        '\n${failureReport(f, 'dart tool/release_plan/bin/release_round.dart${ref == 'origin/main' ? '' : ' --ref $ref'}${skip.map((String s) => ' --skip $s').join()}')}',
      );
      return 1;
    }
    out.writeln(
      '\nDone: ${plan.order.length} packages are on pub.dev at ${_abbrev(plan.commit)}.',
    );
    return 0;
  } on ReleasePlanException catch (e) {
    err.writeln('error: ${e.message}');
    return 2;
  } finally {
    http?.close();
    httpArchives?.close();
  }
}

Future<String?> _readStdinLine() async {
  if (!stdin.hasTerminal) return null;
  return stdin.readLineSync();
}

String _abbrev(String commit) =>
    commit.length > 10 ? commit.substring(0, 10) : commit;
