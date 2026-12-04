// The part of pub's version constraints that this repository's pubspecs use: `any`, `^x.y.z`, an
// exact `x.y.z`, and ranges such as `'>=0.2.0 <0.4.0'`. release_plan runs with plain `dart`, without
// `pub get` (publish.yml), so it cannot depend on package:pub_semver; this follows pub_semver's rules
// for those forms.

/// A semantic version: `major.minor.patch`, an optional `-pre.release` and an optional `+build`.
class Version implements Comparable<Version> {
  Version(this.major, this.minor, this.patch, [this.pre = '', this.build = '']);

  /// Parses [text], or throws a [FormatException].
  factory Version.parse(String text) {
    final RegExpMatch? m = RegExp(
      r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?$',
    ).firstMatch(text.trim());
    if (m == null) throw FormatException('Not a version', text);
    return Version(
      int.parse(m.group(1)!),
      int.parse(m.group(2)!),
      int.parse(m.group(3)!),
      m.group(4) ?? '',
      m.group(5) ?? '',
    );
  }

  /// [text] as a version, or null.
  static Version? tryParse(String text) {
    try {
      return Version.parse(text);
    } on FormatException {
      return null;
    }
  }

  final int major;
  final int minor;
  final int patch;
  final String pre;
  final String build;

  bool get isPreRelease => pre.isNotEmpty;

  /// The first version that a `^` constraint on this version leaves out: the next major from 1.0
  /// on, the next minor before it, the next patch before 0.1.
  Version get nextBreaking => major > 0
      ? Version(major + 1, 0, 0)
      : minor > 0
      ? Version(0, minor + 1, 0)
      : Version(0, 0, patch + 1);

  bool _sameRelease(Version o) =>
      major == o.major && minor == o.minor && patch == o.patch;

  @override
  int compareTo(Version o) {
    if (major != o.major) return major.compareTo(o.major);
    if (minor != o.minor) return minor.compareTo(o.minor);
    if (patch != o.patch) return patch.compareTo(o.patch);
    // A pre-release comes before its release.
    if (pre.isEmpty != o.pre.isEmpty) return pre.isEmpty ? 1 : -1;
    final int byPre = _compareIdentifiers(pre, o.pre);
    if (byPre != 0) return byPre;
    // pub orders builds too (a build comes after the plain version).
    if (build.isEmpty != o.build.isEmpty) return build.isEmpty ? -1 : 1;
    return _compareIdentifiers(build, o.build);
  }

  static int _compareIdentifiers(String a, String b) {
    if (a == b) return 0;
    final List<String> x = a.split('.');
    final List<String> y = b.split('.');
    for (int i = 0; i < x.length && i < y.length; i++) {
      final int? nx = int.tryParse(x[i]);
      final int? ny = int.tryParse(y[i]);
      final int c = nx != null && ny != null
          ? nx.compareTo(ny)
          : nx != null
          ? -1
          : ny != null
          ? 1
          : x[i].compareTo(y[i]);
      if (c != 0) return c;
    }
    return x.length.compareTo(y.length);
  }

  bool operator <(Version o) => compareTo(o) < 0;
  bool operator >(Version o) => compareTo(o) > 0;

  @override
  bool operator ==(Object other) => other is Version && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, pre, build);

  @override
  String toString() =>
      '$major.$minor.$patch${pre.isEmpty ? '' : '-$pre'}${build.isEmpty ? '' : '+$build'}';
}

/// How the constraint was written, so that a rewrite keeps the form.
enum ConstraintForm { any, caret, exact, range }

/// A version constraint of a pubspec dependency.
class VersionConstraint {
  VersionConstraint._(
    this.form,
    this.min,
    this.max, {
    this.includeMin = true,
    this.includeMax = false,
  });

  /// Parses `any`, `^x.y.z`, `x.y.z`, and ranges of `>=`, `>`, `<=` and `<` bounds separated by
  /// spaces, with or without the YAML quotes. Throws a [FormatException] for anything else.
  factory VersionConstraint.parse(String text) {
    String t = text.trim();
    if (t.length >= 2 &&
        (t.startsWith("'") && t.endsWith("'") ||
            t.startsWith('"') && t.endsWith('"'))) {
      t = t.substring(1, t.length - 1).trim();
    }
    if (t == 'any') return VersionConstraint._(ConstraintForm.any, null, null);
    if (t.startsWith('^')) {
      final Version v = Version.parse(t.substring(1));
      return VersionConstraint._(ConstraintForm.caret, v, v.nextBreaking);
    }
    final Version? exact = Version.tryParse(t);
    if (exact != null) {
      return VersionConstraint._(
        ConstraintForm.exact,
        exact,
        exact,
        includeMax: true,
      );
    }
    Version? min;
    Version? max;
    bool includeMin = true;
    bool includeMax = false;
    final RegExp bound = RegExp(r'^(>=|<=|>|<)\s*(\S+)');
    String rest = t;
    if (rest.isEmpty) throw FormatException('Not a version constraint', text);
    while (rest.isNotEmpty) {
      final RegExpMatch? m = bound.firstMatch(rest);
      if (m == null) throw FormatException('Not a version constraint', text);
      final Version v = Version.parse(m.group(2)!);
      switch (m.group(1)) {
        case '>=':
          min = v;
          includeMin = true;
        case '>':
          min = v;
          includeMin = false;
        case '<=':
          max = v;
          includeMax = true;
        case '<':
          max = v;
          includeMax = false;
      }
      rest = rest.substring(m.end).trimLeft();
    }
    return VersionConstraint._(
      ConstraintForm.range,
      min,
      max,
      includeMin: includeMin,
      includeMax: includeMax,
    );
  }

  /// [text] as a constraint, or null when it is not one of the forms [parse] reads.
  static VersionConstraint? tryParse(String text) {
    try {
      return VersionConstraint.parse(text);
    } on FormatException {
      return null;
    }
  }

  final ConstraintForm form;
  final Version? min;
  final Version? max;
  final bool includeMin;
  final bool includeMax;

  /// Whether [v] satisfies the constraint. As in pub_semver, an exclusive upper bound that is not a
  /// pre-release also leaves out the pre-releases of that version (`<2.0.0` and `^1.0.0` leave out
  /// `2.0.0-dev.1`), unless the bound has build metadata (`<2.0.0+1`) or the lower bound is a
  /// pre-release of that same version (`>=2.0.0-dev.1 <2.0.0`).
  bool allows(Version v) {
    if (form == ConstraintForm.any) return true;
    if (min != null) {
      final int c = v.compareTo(min!);
      if (c < 0 || c == 0 && !includeMin) return false;
    }
    if (max != null) {
      final int c = v.compareTo(max!);
      if (c > 0 || c == 0 && !includeMax) return false;
      if (!includeMax &&
          !max!.isPreRelease &&
          max!.build.isEmpty &&
          !(min != null && min!.isPreRelease && min!._sameRelease(max!)) &&
          v.isPreRelease &&
          v._sameRelease(max!)) {
        return false;
      }
    }
    return true;
  }

  /// Whether any of [versions] (strings; ones that do not parse are ignored) satisfies it.
  bool allowsAny(Iterable<String> versions) => versions.any((String s) {
    final Version? v = Version.tryParse(s);
    return v != null && allows(v);
  });

  /// The constraint of the same form whose lower bound is [v]: `^v` for a caret, `v` for an exact
  /// version, and for a range `'>=v <max>'`, where the upper bound is the old one or `v`'s next
  /// breaking version, whichever is higher.
  String raisedTo(Version v) {
    switch (form) {
      case ConstraintForm.any:
        return 'any';
      case ConstraintForm.caret:
        return '^$v';
      case ConstraintForm.exact:
        return '$v';
      case ConstraintForm.range:
        final Version breaking = v.nextBreaking;
        final Version upper = max == null || max! < breaking ? breaking : max!;
        final String op = max != null && upper == max && includeMax
            ? '<='
            : '<';
        return "'>=$v $op$upper'";
    }
  }
}
