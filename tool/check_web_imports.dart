// Checks that libraries meant for the web reach neither dart:io nor dart:ffi. Neither dart2js nor dart2wasm
// rejects those imports (the code fails at run time), so a web compile does not catch them.
//
// It follows the import and export directives from each entry library through the package and its
// dependencies (resolved with the .dart_tool/package_config.json of the package, or of the pub workspace it is in,
// so run `dart pub get` first). For
// a conditional import it takes the branch the web uses: the first `if (dart.library.js_interop)`,
// `if (dart.library.html)` or `if (dart.library.js)` branch, else the default URI.
//
// Usage, from the repository root:
//   dart tool/check_web_imports.dart <package dir> [entry library...] [--forbid <prefix>...]
//
// Entry libraries are paths relative to the package directory; the default is lib/<package name>.dart.
// Arguments are read left to right: the first one that is not a flag is the package directory, every
// other one an entry library. `--forbid <prefix>`, repeatable, also forbids every import or export whose
// URI starts with <prefix> (for example `package:grpc/`); such a URI is recorded before it is resolved,
// like a forbidden dart: library, so its chain is printed and it is not followed.
// Exits 1 and prints the chain of imports when a forbidden library is reached, 2 on a usage error.
import 'dart:convert';
import 'dart:io';

const Set<String> _forbidden = <String>{'dart:io', 'dart:ffi'};
const Set<String> _webConditions = <String>{
  'dart.library.js_interop',
  'dart.library.html',
  'dart.library.js',
};

// A directive starts a line or follows a `;` on the same line; its URIs may be raw strings (r'...').
final RegExp _directive = RegExp(
  r'''(?:^|;)[ \t]*(?:import|export)\s+r?(['"])(.+?)\1((?:\s+if\s*\([^)]*\)\s*r?(['"]).+?\4)*)''',
  multiLine: true,
);
final RegExp _branch = RegExp(
  r'''if\s*\(\s*([\w.]+)[^)]*\)\s*r?(['"])(.+?)\2''',
);

/// The URIs that [source] imports or exports when compiled for the web.
List<String> webDirectives(String source) {
  final List<String> uris = <String>[];
  for (final RegExpMatch match in _directive.allMatches(source)) {
    String uri = match.group(2)!;
    for (final RegExpMatch branch in _branch.allMatches(match.group(3) ?? '')) {
      if (_webConditions.contains(branch.group(1))) {
        uri = branch.group(3)!;
        break;
      }
    }
    uris.add(uri);
  }
  return uris;
}

/// Maps the package names of [packageDir] to the directories their `package:` URIs resolve to.
Map<String, Uri> packageRoots(Directory packageDir) {
  final File? config = packageConfigOf(packageDir);
  if (config == null) {
    throw StateError(
      'No .dart_tool/package_config.json in ${packageDir.path} or above: run `dart pub get` in '
      '${packageDir.path} first.',
    );
  }
  final Map<String, Object?> json =
      jsonDecode(config.readAsStringSync()) as Map<String, Object?>;
  final Uri base = config.absolute.uri;
  final Map<String, Uri> roots = <String, Uri>{};
  for (final Object? entry in json['packages']! as List<Object?>) {
    final Map<String, Object?> package = entry! as Map<String, Object?>;
    Uri root = base.resolve(package['rootUri']! as String);
    if (!root.path.endsWith('/')) {
      root = root.replace(path: '${root.path}/');
    }
    final String packageUri = (package['packageUri'] as String?) ?? 'lib/';
    roots[package['name']! as String] = root.resolve(packageUri);
  }
  return roots;
}

/// For each forbidden library reached from [entries], the chain of files that leads to it (empty when the
/// libraries are clean).
///
/// A directive URI that starts with one of [forbiddenPrefixes] is forbidden too; it is recorded as
/// written and not followed.
Map<String, List<String>> forbiddenFrom(
  List<Uri> entries,
  Map<String, Uri> roots, {
  Set<String> forbiddenPrefixes = const <String>{},
}) {
  final Map<Uri, Uri?> parents = <Uri, Uri?>{
    for (final Uri entry in entries) entry: null,
  };
  final List<Uri> pending = List<Uri>.of(entries);
  final Map<String, List<String>> found = <String, List<String>>{};
  while (pending.isNotEmpty) {
    final Uri file = pending.removeLast();
    for (final String uri in webDirectives(
      File.fromUri(file).readAsStringSync(),
    )) {
      final bool forbiddenByPrefix = forbiddenPrefixes.any(uri.startsWith);
      if (forbiddenByPrefix || uri.startsWith('dart:')) {
        final bool forbidden = forbiddenByPrefix || _forbidden.contains(uri);
        if (forbidden && !found.containsKey(uri)) {
          found[uri] = _chain(file, parents)..add(uri);
        }
        continue;
      }
      final Uri? target = _resolve(file, uri, roots);
      if (target != null && !parents.containsKey(target)) {
        parents[target] = file;
        pending.add(target);
      }
    }
  }
  return found;
}

Uri? _resolve(Uri from, String uri, Map<String, Uri> roots) {
  if (!uri.startsWith('package:')) {
    return from.resolve(uri);
  }
  final String path = uri.substring('package:'.length);
  final int slash = path.indexOf('/');
  final Uri? root = roots[path.substring(0, slash)];
  if (root == null) {
    throw StateError(
      '$from imports $uri, which the package config does not know.',
    );
  }
  return root.resolve(path.substring(slash + 1));
}

List<String> _chain(Uri file, Map<Uri, Uri?> parents) {
  final List<String> chain = <String>[];
  for (Uri? at = file; at != null; at = parents[at]) {
    chain.insert(0, at.toFilePath());
  }
  return chain;
}

const String _usage =
    'Usage: dart tool/check_web_imports.dart <package dir> [entry library...] [--forbid <prefix>...]';

/// The arguments of one run: the package directory, the entry paths and the forbidden prefixes.
typedef _Arguments = ({
  String packageDir,
  List<String> entryPaths,
  List<String> prefixes,
});

/// Reads [args] left to right; null on a usage error.
_Arguments? _parse(List<String> args) {
  String? packageDir;
  final List<String> entryPaths = <String>[];
  final List<String> prefixes = <String>[];
  for (int i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--forbid') {
      if (i + 1 >= args.length || args[i + 1].isEmpty) {
        return null;
      }
      prefixes.add(args[++i]);
    } else if (arg.startsWith('-')) {
      return null;
    } else if (packageDir == null) {
      packageDir = arg;
    } else {
      entryPaths.add(arg);
    }
  }
  if (packageDir == null) {
    return null;
  }
  return (packageDir: packageDir, entryPaths: entryPaths, prefixes: prefixes);
}

/// The OK line: unchanged without forbidden prefixes, else every forbidden item named.
String _okLine(List<String> entryPaths, String name, List<String> prefixes) {
  final String entries = entryPaths.join(', ');
  if (prefixes.isEmpty) {
    return 'OK: $entries of $name reach neither dart:io nor dart:ffi on the web.';
  }
  final String items = <String>['dart:io', 'dart:ffi', ...prefixes].join(', ');
  return 'OK: $entries of $name reach none of $items on the web.';
}

void main(List<String> args) {
  final _Arguments? parsed = _parse(args);
  if (parsed == null) {
    stderr.writeln(_usage);
    exit(2);
  }
  final Directory packageDir = Directory(parsed.packageDir).absolute;
  final File pubspec = File('${packageDir.path}/pubspec.yaml');
  if (!pubspec.existsSync()) {
    stderr.writeln('${packageDir.path} has no pubspec.yaml.');
    exit(2);
  }
  final String name = RegExp(
    r'^name:\s*(\S+)',
    multiLine: true,
  ).firstMatch(pubspec.readAsStringSync())!.group(1)!;
  final List<String> entryPaths = parsed.entryPaths.isNotEmpty
      ? parsed.entryPaths
      : <String>['lib/$name.dart'];
  final List<Uri> entries = <Uri>[];
  for (final String path in entryPaths) {
    final File file = File('${packageDir.path}/$path');
    if (!file.existsSync()) {
      stderr.writeln('${file.path} does not exist.');
      exit(2);
    }
    entries.add(file.uri);
  }

  final Map<String, List<String>> found;
  try {
    found = forbiddenFrom(
      entries,
      packageRoots(packageDir),
      forbiddenPrefixes: parsed.prefixes.toSet(),
    );
  } on StateError catch (error) {
    // No package config, or an import of a package it does not know: a usage error.
    stderr.writeln(error.message);
    exit(2);
  }
  if (found.isEmpty) {
    stdout.writeln(_okLine(entryPaths, name, parsed.prefixes));
    return;
  }
  for (final MapEntry<String, List<String>> entry in found.entries) {
    stdout.writeln('${entry.key} is reached on the web through:');
    for (final String step in entry.value) {
      stdout.writeln('  $step');
    }
  }
  exit(1);
}

/// The package config of [packageDir]: its own, or the one at the root of the pub workspace it is
/// in (the closest parent that has one).
File? packageConfigOf(Directory packageDir) {
  Directory dir = packageDir.absolute;
  while (true) {
    final File config = File('${dir.path}/.dart_tool/package_config.json');
    if (config.existsSync()) {
      return config;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      return null;
    }
    dir = parent;
  }
}
