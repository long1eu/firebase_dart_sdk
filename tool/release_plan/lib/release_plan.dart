// Release planning: which published packages changed since their release on pub.dev, the version
// bump their CHANGELOG asks for, and the check that publish.yml runs on a `<package>-v<version>` tag.
//
// Everything is read from git at one ref (never from the working tree), and pub.dev and git are
// behind the [PubDev] and [Git] interfaces so the tests run without a network or a repository.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The files of a package that pub publishes and this tool compares, relative to the package.
const List<String> publishedPaths = <String>[
  'lib',
  'bin',
  'example',
  'pubspec.yaml',
  'README.md',
  'CHANGELOG.md',
  'LICENSE',
  'NOTICE',
];

/// Folders whose packages are never released from this repository.
const List<String> unreleasedFolders = <String>['examples', 'dev', 'tool'];

/// Packages of the repository that have no `publish_to: none` but are not released from here, with
/// the reason.
const Map<String, String> notReleasedFromHere = <String, String>{
  'firebase_auth_dart': 'the name on pub.dev belongs to another publisher',
  'firebase_core_dart': 'the name on pub.dev belongs to another publisher',
  'firebase_auth_vm': 'legacy package, not maintained',
};

/// Looks up the latest version of a package on pub.dev.
abstract interface class PubDev {
  /// The latest version, or null when pub.dev has no such package (HTTP 404). Throws on any other
  /// failure.
  Future<String?> latestVersion(String package);
}

/// The archives pub.dev serves for each published version.
abstract interface class PubArchives {
  /// The files of the archive of [package] [version] (`https://pub.dev/api/archives/<package>-<version>.tar.gz`),
  /// by path relative to the package (with `/`), or null when pub.dev has no such archive (HTTP
  /// 404). Throws on any other failure.
  Future<Map<String, List<int>>?> files(String package, String version);
}

/// The git commands the tool needs.
abstract interface class Git {
  /// Every file path at [ref].
  Future<List<String>> listFiles(String ref);

  /// The content of [path] at [ref], or null when it does not exist there.
  Future<String?> show(String ref, String path);

  /// The bytes of [path] at [ref], or null when it does not exist there.
  Future<List<int>?> showBytes(String ref, String path);

  /// The commit the tag points at, or null when there is no such tag.
  Future<String?> tagCommit(String tag);

  /// The commits reachable from [ref] that add or remove a `version:` line of [path], newest first.
  Future<List<String>> versionLineCommits(String ref, String path);

  /// The files under [paths] that differ between [base] and [ref].
  Future<List<String>> changedFiles(
    String base,
    String ref,
    List<String> paths,
  );
}

/// A failure that stops the tool (exit code 2).
class ReleasePlanException implements Exception {
  ReleasePlanException(this.message);

  final String message;

  @override
  String toString() => message;
}

// ---------------------------------------------------------------------------------------------
// pubspec.yaml, .pubignore and CHANGELOG.md

/// The top-level `key: value` of a pubspec, without quotes and comments, or null.
String? pubspecField(String pubspec, String key) {
  final RegExpMatch? m = RegExp(
    '^$key:[ \\t]*(.*?)[ \\t]*(?:#.*)?\$',
    multiLine: true,
  ).firstMatch(pubspec);
  if (m == null) return null;
  String value = m.group(1)!;
  if (value.length >= 2 &&
      (value.startsWith("'") && value.endsWith("'") ||
          value.startsWith('"') && value.endsWith('"'))) {
    value = value.substring(1, value.length - 1);
  }
  return value.isEmpty ? null : value;
}

/// The pubspec without its `version:` and `resolution:` lines, to tell a version bump from other
/// pubspec changes. `resolution: workspace` only says how this repository resolves the package (in a
/// pub workspace); pub ignores it in a package that is a dependency, so it needs no release.
String _withoutVersion(String pubspec) => pubspec
    .split('\n')
    .where(
      (String line) =>
          !line.startsWith('version:') && !line.startsWith('resolution:'),
    )
    .join('\n')
    .trim();

/// The rules of a `.pubignore` file, which pub reads like a `.gitignore`.
class PubIgnore {
  PubIgnore._(this._rules);

  /// Parses the content of a `.pubignore`.
  factory PubIgnore.parse(String text) {
    final List<_IgnoreRule> rules = <_IgnoreRule>[];
    for (String line in const LineSplitter().convert(text)) {
      line = line.trimRight();
      if (line.isEmpty || line.startsWith('#')) continue;
      bool negated = false;
      if (line.startsWith('!')) {
        negated = true;
        line = line.substring(1);
      } else if (line.startsWith(r'\#') || line.startsWith(r'\!')) {
        line = line.substring(1);
      }
      bool dirOnly = false;
      if (line.endsWith('/')) {
        dirOnly = true;
        line = line.substring(0, line.length - 1);
      }
      if (line.isEmpty) continue;
      // A slash at the start or in the middle anchors the pattern to the package directory.
      final bool anchored = line.contains('/');
      if (line.startsWith('/')) line = line.substring(1);
      rules.add(_IgnoreRule(_globToRegExp(line), negated, dirOnly, anchored));
    }
    return PubIgnore._(rules);
  }

  /// A `.pubignore` that ignores nothing.
  static final PubIgnore none = PubIgnore._(const <_IgnoreRule>[]);

  final List<_IgnoreRule> _rules;

  /// Whether pub leaves [path] (a file, relative to the package, with `/`) out of the archive. A
  /// file in an ignored directory is ignored, as in git.
  bool ignores(String path) {
    final List<String> parts = path.split('/');
    for (int i = 1; i <= parts.length; i++) {
      final String prefix = parts.take(i).join('/');
      final bool isDir = i < parts.length;
      bool ignored = false;
      for (final _IgnoreRule rule in _rules) {
        if (rule.dirOnly && !isDir) continue;
        final String subject = rule.anchored ? prefix : parts[i - 1];
        if (rule.pattern.hasMatch(subject)) ignored = !rule.negated;
      }
      if (ignored) return true;
    }
    return false;
  }
}

/// What pub puts in a package's archive, among the files git has: no file with a path segment that
/// starts with a dot, and nothing that a `.pubignore` (or, in a folder without one, a `.gitignore`)
/// of the package or of a folder in it leaves out. The rules of a nested file apply to the paths
/// below its folder.
class PublishFilter {
  PublishFilter(this._ignores);

  /// The ignore files of the package at [ref], read through [git]; [files] are the paths of the
  /// repository at [ref].
  static Future<PublishFilter> read(
    Git git,
    String ref,
    String packageDir,
    Iterable<String> files,
  ) async {
    final String prefix = '$packageDir/';
    final Map<String, String> pubignores = <String, String>{};
    final Map<String, String> gitignores = <String, String>{};
    for (final String f in files) {
      if (!f.startsWith(prefix)) continue;
      final String rel = f.substring(prefix.length);
      final int slash = rel.lastIndexOf('/');
      final String dir = slash < 0 ? '' : rel.substring(0, slash);
      final String base = rel.substring(slash + 1);
      if (base == '.pubignore') pubignores[dir] = f;
      if (base == '.gitignore') gitignores[dir] = f;
    }
    final Map<String, PubIgnore> ignores = <String, PubIgnore>{};
    for (final String dir in <String>{...pubignores.keys, ...gitignores.keys}) {
      final String? text = await git.show(
        ref,
        pubignores[dir] ?? gitignores[dir]!,
      );
      if (text != null) ignores[dir] = PubIgnore.parse(text);
    }
    return PublishFilter(ignores);
  }

  /// A filter with only the dot rule.
  static final PublishFilter none = PublishFilter(const <String, PubIgnore>{});

  final Map<String, PubIgnore> _ignores;

  /// Whether pub publishes [rel] (relative to the package, with `/`).
  bool publishes(String rel) {
    if (rel.split('/').any((String s) => s.startsWith('.'))) return false;
    for (final MapEntry<String, PubIgnore> e in _ignores.entries) {
      if (e.key.isEmpty) {
        if (e.value.ignores(rel)) return false;
      } else if (rel.startsWith('${e.key}/') &&
          e.value.ignores(rel.substring(e.key.length + 1))) {
        return false;
      }
    }
    return true;
  }
}

class _IgnoreRule {
  _IgnoreRule(this.pattern, this.negated, this.dirOnly, this.anchored);

  final RegExp pattern;
  final bool negated;
  final bool dirOnly;
  final bool anchored;
}

RegExp _globToRegExp(String glob) {
  final StringBuffer out = StringBuffer('^');
  for (int i = 0; i < glob.length; i++) {
    final String c = glob[i];
    if (glob.startsWith('**/', i)) {
      out.write('(?:.*/)?');
      i += 2;
    } else if (glob.startsWith('/**', i) && i + 3 == glob.length) {
      out.write('/.*');
      i += 2;
    } else if (glob.startsWith('**', i)) {
      out.write('.*');
      i += 1;
    } else if (c == '*') {
      out.write('[^/]*');
    } else if (c == '?') {
      out.write('[^/]');
    } else if (c == '[') {
      final int end = glob.indexOf(']', i + 1);
      if (end < 0) {
        out.write(r'\[');
      } else {
        String set = glob.substring(i + 1, end);
        if (set.startsWith('!')) set = '^${set.substring(1)}';
        out.write('[$set]');
        i = end;
      }
    } else if (c == r'\' && i + 1 < glob.length) {
      out.write(RegExp.escape(glob[++i]));
    } else {
      out.write(RegExp.escape(c));
    }
  }
  out.write(r'$');
  return RegExp(out.toString());
}

/// What the CHANGELOG says the next release holds, from the smallest step to the largest.
enum ChangeKind {
  fix('fix'),
  newApi('new API'),
  deprecation('deprecation'),
  breaking('breaking');

  const ChangeKind(this.label);

  /// How the table names it.
  final String label;
}

/// The release notes the CHANGELOG has for the next release.
class PendingNotes {
  PendingNotes(this.heading, this.lines, this.plannedVersion);

  /// The heading, without `## `.
  final String heading;

  /// The lines under the heading, up to the next `## ` heading.
  final List<String> lines;

  /// The version the heading names (`## 0.4.1 (unreleased)`, or a prepared `## 0.4.1`), or null.
  final String? plannedVersion;
}

final RegExp _unreleasedHeading = RegExp(
  r'^##\s+(?:\[?unreleased\]?|\(unreleased\)|(\d+\.\d+\.\d+\S*)\s+\(unreleased\))\s*$',
  caseSensitive: false,
);

/// The placeholder entry that bump.dart puts in a CHANGELOG section it had to add; the round
/// refuses to publish a section that still has it.
const String changelogPlaceholder = '- TODO: describe this release.';

/// The line index of the `## <version>` heading of [lines] (`## 0.3.6`, `## [0.3.6] - date`), not
/// one that still says `(unreleased)`; -1 when there is none.
int versionHeadingLine(List<String> lines, String version) {
  final RegExp heading = RegExp('^## \\[?${RegExp.escape(version)}\\]?( |\$)');
  return lines.indexWhere(
    (String l) =>
        heading.hasMatch(l) && !l.toLowerCase().contains('(unreleased)'),
  );
}

/// The lines under the `## <version>` heading of [changelog] up to the next `## ` heading, or null
/// when [versionHeadingLine] finds none.
List<String>? versionSection(String changelog, String version) {
  final List<String> lines = const LineSplitter().convert(changelog);
  final int at = versionHeadingLine(lines, version);
  if (at < 0) return null;
  final List<String> body = <String>[];
  for (int i = at + 1; i < lines.length && !lines[i].startsWith('## '); i++) {
    body.add(lines[i]);
  }
  return body;
}

/// Whether [line] is a `## Unreleased`, `## (unreleased)` or `## x.y.z (unreleased)` heading.
bool isUnreleasedHeading(String line) =>
    _unreleasedHeading.hasMatch(line.trim());

/// The `## Unreleased`, `## (unreleased)` or `## x.y.z (unreleased)` section of [changelog]. When
/// there is none and [preparedVersion] is given, the `## <preparedVersion>` section: a release that
/// is ready, with the version already set in the pubspec.
PendingNotes? pendingNotes(String changelog, {String? preparedVersion}) {
  final List<String> lines = const LineSplitter().convert(changelog);
  int? start;
  String? planned;
  for (int i = 0; i < lines.length; i++) {
    final RegExpMatch? m = _unreleasedHeading.firstMatch(lines[i].trim());
    if (m != null) {
      start = i;
      planned = m.group(1);
      break;
    }
  }
  if (start == null && preparedVersion != null) {
    final RegExp prepared = RegExp(
      '^##\\s+\\[?${RegExp.escape(preparedVersion)}\\]?(?:\\s|\$)',
    );
    for (int i = 0; i < lines.length; i++) {
      if (prepared.hasMatch(lines[i].trim())) {
        start = i;
        planned = preparedVersion;
        break;
      }
    }
  }
  if (start == null) return null;
  final List<String> body = <String>[];
  for (int i = start + 1; i < lines.length; i++) {
    if (lines[i].startsWith('## ')) break;
    body.add(lines[i]);
  }
  return PendingNotes(lines[start].substring(2).trim(), body, planned);
}

// A line that says the change is breaking: `Breaking: ...`, `- **Breaking** for ...`,
// `### Breaking changes`. Not `Not breaking`, not a sentence that only mentions breaking changes,
// and not `### Breaking (unreleased API)`, which changes API that no release had.
final RegExp _breaking = RegExp(
  r'^\s*(?:[-*+]\s+|#{2,6}\s+)?\**breaking\b(?!\s*\(unreleased)',
  caseSensitive: false,
);
final RegExp _deprecation = RegExp(r'\bdeprecat', caseSensitive: false);
// New API: an `### Added` or `### New` heading, or an entry that starts with Add/Adds/Added/New,
// or says that a type "gains" a member.
final RegExp _newApi = RegExp(
  r'^\s*(?:#{2,6}\s+(?:added|new|features)\b|[-*+]\s+\**(?:adds?|added|new)\b)|\bgains\b',
  caseSensitive: false,
);

/// The largest kind of change in [notes], with the line that decided it (null for a fix).
(ChangeKind, String?) changeKindOf(PendingNotes notes) {
  for (final String line in notes.lines) {
    if (_breaking.hasMatch(line)) return (ChangeKind.breaking, line.trim());
  }
  for (final String line in notes.lines) {
    if (_deprecation.hasMatch(line)) {
      return (ChangeKind.deprecation, line.trim());
    }
  }
  for (final String line in notes.lines) {
    if (_newApi.hasMatch(line)) return (ChangeKind.newApi, line.trim());
  }
  return (ChangeKind.fix, null);
}

/// The version after [version] for a release of [kind]. From 1.0 on: a breaking change increments
/// the major version, a deprecation or new API the minor version, a fix the patch version. Before
/// 1.0 the repository follows docs/support_policy.md: a breaking change increments the minor version
/// (0.3.2 to 0.4.0) and everything else, deprecations and new API included, the patch version
/// (0.3.2 to 0.3.3). A pre-release (0.1.0-dev.2) is followed by its release (0.1.0).
String nextVersion(String version, ChangeKind kind) {
  final RegExpMatch? m = RegExp(
    r'^(\d+)\.(\d+)\.(\d+)([-+].*)?$',
  ).firstMatch(version);
  if (m == null) throw ReleasePlanException('Not a version: $version');
  final int major = int.parse(m.group(1)!);
  final int minor = int.parse(m.group(2)!);
  final int patch = int.parse(m.group(3)!);
  final String? suffix = m.group(4);
  if (suffix != null && suffix.startsWith('-')) return '$major.$minor.$patch';
  if (major == 0) {
    return kind == ChangeKind.breaking
        ? '0.${minor + 1}.0'
        : '0.$minor.${patch + 1}';
  }
  return switch (kind) {
    ChangeKind.breaking => '${major + 1}.0.0',
    ChangeKind.deprecation || ChangeKind.newApi => '$major.${minor + 1}.0',
    ChangeKind.fix => '$major.$minor.${patch + 1}',
  };
}

// ---------------------------------------------------------------------------------------------
// The plan

/// A package of the repository that is published to pub.dev.
class Package {
  Package(this.name, this.dir, this.version);

  final String name;

  /// The package directory, relative to the repository root.
  final String dir;

  /// The version in its pubspec at the ref.
  final String? version;
}

/// Where the comparison starts.
enum BaseKind {
  /// The `<package>-v<version>` tag.
  tag,

  /// The commit that set `version: <version>` in the pubspec (only without [PubArchives]).
  versionCommit,

  /// The archive of the version on pub.dev: there is no tag, so the commit it was published from is
  /// not known (a version published by hand may come from any commit).
  pubArchive,
}

/// What the tool found for one package.
class PackagePlan {
  PackagePlan({
    required this.package,
    required this.pubVersion,
    this.base,
    this.baseKind,
    this.changed = const <String>[],
    this.bookkeeping = const <String>[],
    this.notes,
    this.kind,
    this.kindReason,
    this.suggested,
    this.flags = const <String>[],
  });

  final Package package;

  /// The latest version on pub.dev, or null when the package is not on pub.dev.
  final String? pubVersion;

  /// The commit the comparison starts at, or null when none was found. For a [BaseKind.pubArchive]
  /// base, `<package>-<version>.tar.gz`.
  final String? base;
  final BaseKind? baseKind;

  /// Published files that changed since [base] and need a release (paths relative to the
  /// repository root): everything except CHANGELOG.md, and pubspec.yaml only when more than its
  /// `version:` line changed.
  final List<String> changed;

  /// Published files that changed but need no release on their own: CHANGELOG.md, and a pubspec
  /// whose only change is the version.
  final List<String> bookkeeping;

  final PendingNotes? notes;

  /// The largest change the CHANGELOG describes, and the line that says so.
  final ChangeKind? kind;
  final String? kindReason;

  /// The suggested next version, or null when nothing needs a release.
  final String? suggested;

  /// Things the maintainer should look at.
  final List<String> flags;

  bool get onPubDev => pubVersion != null;

  /// The base for a message: the short commit, or "pub.dev archive".
  String get baseLabel =>
      baseKind == BaseKind.pubArchive ? 'pub.dev archive' : _short(base ?? '-');

  /// The changed files under lib/.
  int get libChanged =>
      changed.where((String f) => f.startsWith('${package.dir}/lib/')).length;

  /// Whether the package has changes to release.
  bool get needsRelease => onPubDev && base != null && changed.isNotEmpty;

  /// One word for the table.
  String get status {
    if (!onPubDev) return 'not on pub.dev';
    if (base == null) return 'no base';
    return changed.isEmpty ? 'unchanged' : 'changed';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'package': package.name,
    'dir': package.dir,
    'status': status,
    'pubVersion': pubVersion,
    'repoVersion': package.version,
    'base': base,
    'baseKind': baseKind?.name,
    'changedFiles': changed,
    'libChanged': libChanged,
    'bookkeepingFiles': bookkeeping,
    'notesHeading': notes?.heading,
    'plannedVersion': notes?.plannedVersion,
    'changeKind': kind?.name,
    'changeKindLine': kindReason,
    'suggestedVersion': suggested,
    'flags': flags,
  };
}

/// A package that was left out, with the reason.
typedef Skipped = ({String name, String dir, String reason});

/// The result of [ReleasePlanner.plan].
class Plan {
  Plan(this.ref, this.packages, this.skipped);

  final String ref;
  final List<PackagePlan> packages;
  final List<Skipped> skipped;

  Map<String, Object?> toJson() => <String, Object?>{
    'ref': ref,
    'packages': <Map<String, Object?>>[
      for (final PackagePlan p in packages) p.toJson(),
    ],
    'skipped': <Map<String, String>>[
      for (final Skipped s in skipped)
        <String, String>{'package': s.name, 'dir': s.dir, 'reason': s.reason},
    ],
  };
}

/// The result of [ReleasePlanner.checkTag].
class TagCheck {
  TagCheck(this.ok, this.message, this.plan);

  final bool ok;
  final String message;
  final PackagePlan? plan;
}

/// Computes the plan from [git] at [ref] and the versions on [pubDev].
class ReleasePlanner {
  ReleasePlanner(this.git, this.pubDev, {this.ref = 'HEAD', this.archives});

  final Git git;
  final PubDev pubDev;
  final String ref;

  /// The archives of pub.dev, the base of a version without a tag. Without it, such a version is
  /// compared with the commit that set its version in the pubspec (the tests that do not need the
  /// archives).
  final PubArchives? archives;

  late final Future<List<String>> _files = git.listFiles(ref);

  /// The packages of the repository at [ref] that may be published: a `<folder>/<package>/pubspec.yaml`
  /// with a version and no `publish_to: none`, outside [unreleasedFolders] and [notReleasedFromHere].
  Future<(List<Package>, List<Skipped>)> packages() async {
    final List<String> pubspecs =
        (await _files)
            .where(
              (String f) =>
                  RegExp(r'^[^/]+/[^/]+/pubspec\.yaml$').hasMatch(f) &&
                  !unreleasedFolders.contains(f.split('/').first),
            )
            .toList()
          ..sort();
    final List<Package> packages = <Package>[];
    final List<Skipped> skipped = <Skipped>[];
    for (final String path in pubspecs) {
      final String dir = path.substring(
        0,
        path.length - '/pubspec.yaml'.length,
      );
      final String pubspec = (await git.show(ref, path))!;
      final String? name = pubspecField(pubspec, 'name');
      if (name == null) continue;
      if (pubspecField(pubspec, 'publish_to') == 'none') continue;
      // pub cannot publish a package without a version (google_sign_in_dart/example).
      final String? version = pubspecField(pubspec, 'version');
      if (version == null) continue;
      final String? reason = notReleasedFromHere[name];
      if (reason != null) {
        skipped.add((name: name, dir: dir, reason: reason));
        continue;
      }
      packages.add(Package(name, dir, version));
    }
    return (packages, skipped);
  }

  /// The plan for every package.
  Future<Plan> plan() async {
    final (List<Package> all, List<Skipped> skipped) = await packages();
    final List<PackagePlan> plans = await Future.wait(all.map(planFor));
    return Plan(ref, plans, skipped);
  }

  /// The plan for one package.
  Future<PackagePlan> planFor(Package package) async {
    final String? pubVersion = await pubDev.latestVersion(package.name);
    final String? changelog = await git.show(
      ref,
      '${package.dir}/CHANGELOG.md',
    );
    final String? prepared = pubVersion != null && package.version != pubVersion
        ? package.version
        : null;
    final PendingNotes? notes = changelog == null
        ? null
        : pendingNotes(changelog, preparedVersion: prepared);

    if (pubVersion == null) {
      return PackagePlan(
        package: package,
        pubVersion: null,
        notes: notes,
        suggested: package.version,
        flags: <String>['first version is published by hand'],
      );
    }

    final PublishFilter ignore = await PublishFilter.read(
      git,
      ref,
      package.dir,
      await _files,
    );
    String? base = await git.tagCommit('${package.name}-v$pubVersion');
    BaseKind? kind = base == null ? null : BaseKind.tag;
    List<String>? diff;
    String? archivedPubspec;
    if (base == null && archives != null) {
      final Map<String, List<int>>? files = await archives!.files(
        package.name,
        pubVersion,
      );
      if (files != null) {
        base = '${package.name}-$pubVersion.tar.gz';
        kind = BaseKind.pubArchive;
        diff = await _archiveDiff(package, files, ignore);
        archivedPubspec = switch (files['pubspec.yaml']) {
          final List<int> bytes => utf8.decode(bytes, allowMalformed: true),
          null => null,
        };
      }
    }
    if (base == null) {
      base = await _versionCommit(package, pubVersion);
      if (base != null) kind = BaseKind.versionCommit;
    }
    if (base == null) {
      return PackagePlan(
        package: package,
        pubVersion: pubVersion,
        notes: notes,
        flags: <String>[
          'no ${package.name}-v$pubVersion tag and no commit sets version $pubVersion',
        ],
      );
    }

    diff ??= await git.changedFiles(base, ref, <String>[
      for (final String p in publishedPaths) '${package.dir}/$p',
    ]);
    final List<String> changed = <String>[];
    final List<String> bookkeeping = <String>[];
    for (final String file in diff) {
      final String rel = file.substring(package.dir.length + 1);
      if (!ignore.publishes(rel)) continue;
      if (rel == 'CHANGELOG.md') {
        bookkeeping.add(file);
      } else if (rel == 'pubspec.yaml' &&
          await _onlyVersionOrResolutionChanged(
            file,
            kind == BaseKind.pubArchive ? null : base,
            archivedPubspec,
          )) {
        bookkeeping.add(file);
      } else {
        changed.add(file);
      }
    }

    final List<String> flags = <String>[];
    ChangeKind? changeKind;
    String? reason;
    String? suggested;
    if (changed.isNotEmpty) {
      if (notes == null) {
        flags.add('changed, but the CHANGELOG has no unreleased section');
        changeKind = ChangeKind.fix;
      } else {
        (changeKind, reason) = changeKindOf(notes);
      }
      suggested = nextVersion(pubVersion, changeKind);
      if (notes?.plannedVersion != null && notes!.plannedVersion != suggested) {
        flags.add('the CHANGELOG plans ${notes.plannedVersion}');
      }
    } else if (notes != null) {
      flags.add(
        'the CHANGELOG has a "## ${notes.heading}" section, but no published file changed',
      );
    }
    return PackagePlan(
      package: package,
      pubVersion: pubVersion,
      base: base,
      baseKind: kind,
      changed: changed,
      bookkeeping: bookkeeping,
      notes: notes,
      kind: changeKind,
      kindReason: reason,
      suggested: suggested,
      flags: flags,
    );
  }

  /// The commit that last set `version: <version>` in the pubspec: of the commits that change the
  /// version line, the oldest of the newest run whose pubspec has that version.
  Future<String?> _versionCommit(Package package, String version) async {
    final String path = '${package.dir}/pubspec.yaml';
    final List<String> commits = await git.versionLineCommits(ref, path);
    String? found;
    for (final String commit in commits) {
      final String? pubspec = await git.show(commit, path);
      final bool matches =
          pubspec != null && pubspecField(pubspec, 'version') == version;
      if (matches) {
        found = commit;
      } else if (found != null) {
        break;
      }
    }
    return found;
  }

  Future<bool> _onlyVersionOrResolutionChanged(
    String path,
    String? base,
    String? archived,
  ) async {
    final String? before = base == null ? archived : await git.show(base, path);
    final String? after = await git.show(ref, path);
    if (before == null || after == null) return false;
    return _withoutVersion(before) == _withoutVersion(after);
  }

  /// The published files of [package] at [ref] that differ from the pub.dev archive [archive]
  /// (paths relative to the repository root), counting only [publishedPaths] that [ignore] keeps.
  Future<List<String>> _archiveDiff(
    Package package,
    Map<String, List<int>> archive,
    PublishFilter ignore,
  ) async {
    bool compared(String rel) =>
        publishedPaths.any((String p) => rel == p || rel.startsWith('$p/'));
    final String prefix = '${package.dir}/';
    // pub already filtered the archive; the repository side gets the same rules here.
    final Set<String> rels = <String>{
      for (final String f in await _files)
        if (f.startsWith(prefix) &&
            compared(f.substring(prefix.length)) &&
            ignore.publishes(f.substring(prefix.length)))
          f.substring(prefix.length),
      for (final String rel in archive.keys)
        if (compared(rel)) rel,
    };
    final List<String> diff = <String>[];
    for (final String rel in rels.toList()..sort()) {
      final List<int>? here = await git.showBytes(ref, '$prefix$rel');
      if (!_sameBytes(here, archive[rel])) diff.add('$prefix$rel');
    }
    return diff;
  }

  /// Checks a `<package>-v<version>` tag before it is published: the version is the pubspec version
  /// at [ref], and the package has changes to release since its latest version on pub.dev. Throws a
  /// [ReleasePlanException] when the tag names no package or the check cannot be made.
  Future<TagCheck> checkTag(String tag) async {
    final int at = tag.lastIndexOf('-v');
    if (at <= 0 || at + 2 >= tag.length) {
      throw ReleasePlanException('Not a <package>-v<version> tag: $tag');
    }
    final String name = tag.substring(0, at);
    final String version = tag.substring(at + 2);
    final (List<Package> all, List<Skipped> _) = await packages();
    final Package? package = all
        .where((Package p) => p.name == name)
        .firstOrNull;
    if (package == null) {
      throw ReleasePlanException('No published package is named $name');
    }
    if (package.version != version) {
      return TagCheck(
        false,
        '$name is at version ${package.version} in ${package.dir}/pubspec.yaml, the tag says $version',
        null,
      );
    }
    final PackagePlan plan = await planFor(package);
    if (!plan.onPubDev) {
      return TagCheck(
        true,
        '$name is not on pub.dev yet: everything in it is new',
        plan,
      );
    }
    if (plan.base == null) {
      throw ReleasePlanException(
        'Cannot find the release of $name ${plan.pubVersion}: ${plan.flags.join('; ')}',
      );
    }
    if (plan.changed.isEmpty) {
      final String more = plan.bookkeeping.isEmpty
          ? ''
          : ' (only ${plan.bookkeeping.join(', ')}, which need no release)';
      return TagCheck(
        false,
        '$name has no changes in its published files since ${plan.pubVersion} '
        '(${plan.baseLabel})$more',
        plan,
      );
    }
    return TagCheck(
      true,
      '$name $version: ${plan.changed.length} published files changed since '
      '${plan.pubVersion} (${plan.baseLabel}), ${plan.libChanged} in lib/',
      plan,
    );
  }
}

String _short(String commit) =>
    commit.length > 10 ? commit.substring(0, 10) : commit;

bool _sameBytes(List<int>? a, List<int>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// ---------------------------------------------------------------------------------------------
// Output

/// The plan as a text table, then the flags and the skipped packages.
String formatTable(Plan plan) {
  final List<List<String>> rows = <List<String>>[
    <String>[
      'package',
      'pub.dev',
      'repo',
      'changed (lib)',
      'next',
      'base',
      'status',
    ],
  ];
  for (final PackagePlan p in plan.packages) {
    rows.add(<String>[
      p.package.name,
      p.pubVersion ?? '-',
      p.package.version ?? '-',
      p.base == null ? '-' : '${p.changed.length} (${p.libChanged})',
      p.suggested == null
          ? '-'
          : p.kind == null
          ? p.suggested!
          : '${p.suggested} (${p.kind!.label})',
      p.base == null
          ? '-'
          : switch (p.baseKind) {
              BaseKind.tag => '${_short(p.base!)} tag',
              BaseKind.pubArchive => 'pub.dev archive',
              _ => '${_short(p.base!)} version commit',
            },
      p.status,
    ]);
  }
  final List<int> widths = List<int>.generate(
    rows.first.length,
    (int c) => rows
        .map((List<String> r) => r[c].length)
        .reduce((int a, int b) => a > b ? a : b),
  );
  final StringBuffer out = StringBuffer();
  for (int r = 0; r < rows.length; r++) {
    out.writeln(
      List<String>.generate(
        rows[r].length,
        (int c) => rows[r][c].padRight(widths[c]),
      ).join('  ').trimRight(),
    );
    if (r == 0) {
      out.writeln(widths.map((int w) => '-' * w).join('  '));
    }
  }
  final List<PackagePlan> flagged = plan.packages
      .where((PackagePlan p) => p.flags.isNotEmpty || p.kindReason != null)
      .toList();
  if (flagged.isNotEmpty) {
    out.writeln();
    for (final PackagePlan p in flagged) {
      for (final String flag in p.flags) {
        out.writeln('${p.package.name}: $flag');
      }
      if (p.kindReason != null) {
        out.writeln(
          '${p.package.name}: ${p.kind!.label}: ${_clip(p.kindReason!)}',
        );
      }
    }
  }
  if (plan.skipped.isNotEmpty) {
    out.writeln();
    for (final Skipped s in plan.skipped) {
      out.writeln('skipped ${s.name} (${s.dir}): ${s.reason}');
    }
  }
  return out.toString();
}

String _clip(String line) =>
    line.length > 100 ? '${line.substring(0, 97)}...' : line;

// ---------------------------------------------------------------------------------------------
// The real git and pub.dev

/// [Git] by running `git` in [root].
class ProcessGit implements Git {
  ProcessGit(this.root);

  final String root;

  Future<ProcessResult> _git(List<String> args) =>
      Process.run('git', args, workingDirectory: root, stdoutEncoding: utf8);

  Future<String> _ok(List<String> args) async {
    final ProcessResult r = await _git(args);
    if (r.exitCode != 0) {
      throw ReleasePlanException('git ${args.join(' ')} failed: ${r.stderr}');
    }
    return r.stdout as String;
  }

  List<String> _lines(String s) => const LineSplitter()
      .convert(s)
      .where((String l) => l.isNotEmpty)
      .toList();

  @override
  Future<List<String>> listFiles(String ref) async =>
      _lines(await _ok(<String>['ls-tree', '-r', '--name-only', ref]));

  @override
  Future<String?> show(String ref, String path) async {
    final ProcessResult r = await _git(<String>['show', '$ref:$path']);
    return r.exitCode == 0 ? r.stdout as String : null;
  }

  @override
  Future<List<int>?> showBytes(String ref, String path) async {
    final ProcessResult r = await Process.run(
      'git',
      <String>['show', '$ref:$path'],
      workingDirectory: root,
      stdoutEncoding: null,
    );
    return r.exitCode == 0 ? r.stdout as List<int> : null;
  }

  @override
  Future<String?> tagCommit(String tag) async {
    final ProcessResult r = await _git(<String>[
      'rev-parse',
      '-q',
      '--verify',
      'refs/tags/$tag^{commit}',
    ]);
    return r.exitCode == 0 ? (r.stdout as String).trim() : null;
  }

  @override
  Future<List<String>> versionLineCommits(String ref, String path) async =>
      _lines(
        await _ok(<String>[
          'log',
          '--format=%H',
          '-G^version:',
          ref,
          '--',
          path,
        ]),
      );

  @override
  Future<List<String>> changedFiles(
    String base,
    String ref,
    List<String> paths,
  ) async => _lines(
    await _ok(<String>['diff', '--name-only', base, ref, '--', ...paths]),
  );
}

/// [PubDev] over HTTPS (`https://pub.dev/api/packages/<name>`).
class HttpPubDev implements PubDev {
  HttpPubDev({this.host = 'https://pub.dev'});

  final String host;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'release_plan (firebase_dart_sdk tool)';

  @override
  Future<String?> latestVersion(String package) async {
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
      final Object? json = jsonDecode(body);
      if (json case {'latest': {'version': final String version}}) {
        return version;
      }
      throw ReleasePlanException('pub.dev gave no latest version for $package');
    } on ReleasePlanException {
      rethrow;
    } on Object catch (e) {
      throw ReleasePlanException('Cannot ask pub.dev about $package: $e');
    }
  }

  void close() => _client.close(force: true);
}

/// [PubArchives] over HTTPS: downloads the archive into a new temporary directory, extracts it with
/// `tar`, reads the files and deletes the directory.
class HttpPubArchives implements PubArchives {
  HttpPubArchives({this.host = 'https://pub.dev'});

  final String host;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'release_plan (firebase_dart_sdk tool)';

  @override
  Future<Map<String, List<int>>?> files(String package, String version) async {
    final Uri uri = Uri.parse('$host/api/archives/$package-$version.tar.gz');
    final Directory temp;
    try {
      temp = await Directory.systemTemp.createTemp('release_plan_archive_');
    } on FileSystemException catch (e) {
      throw ReleasePlanException(
        'Cannot make a temporary folder for $uri: ${e.message} (${e.path})',
      );
    }
    try {
      final File archive = File('${temp.path}/archive.tar.gz');
      try {
        final HttpClientRequest request = await _client.getUrl(uri);
        final HttpClientResponse response = await request.close().timeout(
          const Duration(seconds: 30),
        );
        if (response.statusCode == 404) {
          await response.drain<void>();
          return null;
        }
        if (response.statusCode != 200) {
          await response.drain<void>();
          throw ReleasePlanException(
            'pub.dev answered ${response.statusCode} for $uri',
          );
        }
        await response
            .pipe(archive.openWrite())
            .timeout(const Duration(minutes: 2));
      } on ReleasePlanException {
        rethrow;
      } on Object catch (e) {
        throw ReleasePlanException('Cannot download $uri: $e');
      }
      final Directory out = Directory('${temp.path}/files');
      await out.create();
      final ProcessResult tar = await Process.run('tar', <String>[
        '-xzf',
        archive.path,
        '-C',
        out.path,
      ]);
      if (tar.exitCode != 0) {
        throw ReleasePlanException(
          'tar could not extract $uri: ${(tar.stderr as String).trim()}',
        );
      }
      final Map<String, List<int>> files = <String, List<int>>{};
      await for (final FileSystemEntity e in out.list(
        recursive: true,
        followLinks: false,
      )) {
        if (e is! File) continue;
        final String rel = e.path
            .substring(out.path.length + 1)
            .replaceAll(Platform.pathSeparator, '/');
        files[rel] = await e.readAsBytes();
      }
      return files;
    } on FileSystemException catch (e) {
      throw ReleasePlanException(
        'Cannot read the archive $uri in ${temp.path}: ${e.message} (${e.path})',
      );
    } on ProcessException catch (e) {
      throw ReleasePlanException('Cannot run tar for $uri: ${e.message}');
    } finally {
      try {
        await temp.delete(recursive: true);
      } on Object catch (e) {
        // Never hide the result or the first error; say what is left behind.
        stderr.writeln('release_plan: could not delete ${temp.path}: $e');
      }
    }
  }

  void close() => _client.close(force: true);
}

// ---------------------------------------------------------------------------------------------
// Command line

const String usage = '''
Usage: dart tool/release_plan/bin/release_plan.dart [options]

Lists the published packages, what changed in their published files since their latest version on
pub.dev, and the version their CHANGELOG suggests.

  --ref <ref>          the commit to look at (default HEAD)
  --repo <dir>         the repository (default: the one of the current directory)
  --json               print JSON instead of the table
  --check-tag <tag>    check a <package>-v<version> tag: exit 1 when the version is not the
                       pubspec version at --ref, or when nothing to release changed since the
                       package's latest version on pub.dev
  -h, --help           this text

Exit codes: 0 done (or the tag passed), 1 the tag failed the check, 2 an error.''';

/// Runs the command line with [args]; returns the exit code. [git] and [pubDev] replace the real
/// ones in tests.
Future<int> run(
  List<String> args, {
  Git? git,
  PubDev? pubDev,
  PubArchives? archives,
  StringSink? out,
  StringSink? err,
}) async {
  out ??= stdout;
  err ??= stderr;
  String ref = 'HEAD';
  String? repo;
  String? tag;
  bool json = false;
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
        case '--repo':
          repo = value();
        case '--check-tag':
          tag = value();
        case '--json':
          json = true;
        case '-h' || '--help':
          out.writeln(usage);
          return 0;
        default:
          throw ReleasePlanException('Unknown argument: $a');
      }
    } on ReleasePlanException catch (e) {
      err
        ..writeln(e.message)
        ..writeln(usage);
      return 2;
    }
  }

  HttpPubDev? http;
  HttpPubArchives? httpArchives;
  try {
    if (git == null) {
      final ProcessResult top = await Process.run('git', <String>[
        'rev-parse',
        '--show-toplevel',
      ], workingDirectory: repo);
      if (top.exitCode != 0) {
        throw ReleasePlanException('Not in a git repository: ${top.stderr}');
      }
      git = ProcessGit((top.stdout as String).trim());
    }
    if (pubDev == null) {
      pubDev = http = HttpPubDev();
      archives ??= httpArchives = HttpPubArchives();
    }
    final ReleasePlanner planner = ReleasePlanner(
      git,
      pubDev,
      ref: ref,
      archives: archives,
    );
    if (tag != null) {
      final TagCheck check = await planner.checkTag(tag);
      if (json) {
        out.writeln(
          const JsonEncoder.withIndent('  ').convert(<String, Object?>{
            'tag': tag,
            'ok': check.ok,
            'message': check.message,
            'plan': check.plan?.toJson(),
          }),
        );
      } else {
        (check.ok ? out : err).writeln(
          '${check.ok ? 'OK' : 'FAIL'} $tag: ${check.message}',
        );
      }
      return check.ok ? 0 : 1;
    }
    final Plan plan = await planner.plan();
    out.write(
      json
          ? '${const JsonEncoder.withIndent('  ').convert(plan.toJson())}\n'
          : formatTable(plan),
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
