// Fails when the exported API of an SDK package exposes internals: a type whose name contains
// `Internal` in a public signature, an `.internal` constructor, or a member annotated @internal or
// @visibleForTesting (the `.test`/`.forTesting` constructor is the sanctioned seam). The findings that
// exist today are recorded in tool/public_api_allowlist.txt, so a new one fails and an old one passes.
//
// Usage, from anywhere:
//   dart tool/public_api/bin/check_public_api.dart [--update] [--allowlist <file>] [--no-pub-get]
//       [<package dir>...]
//
// Without package directories it scans every package of [defaultPackages]. `--update` rewrites the
// allow-list to the current findings. The scan fails closed: a package whose `dart pub get` fails, a
// library that does not resolve, or an analyzer error under `lib/` fails the run (and `--update` then
// writes nothing). Exits 1 on a new finding or a stale allow-list line (the finding is gone, or the
// declaration was removed or renamed: rerun with `--update`), 2 on a usage error, 3 when a package
// cannot be scanned.
import 'dart:io';

import 'package:check_public_api/scan.dart';
import 'package:path/path.dart' as p;

/// The Dart packages (relative to the repository root) whose API is, or will be, published. Flutter
/// packages are not scanned: `dart pub get` cannot resolve them.
const List<String> defaultPackages = <String>[
  'secure_flow/secure_flow',
  'secure_flow/secure_flow_store',
  'firebase_core/firebase_app_dart',
  'firebase_core/_firebase_transport_dart',
  'firebase_core/_firebase_transport_grpc_dart',
  'firebase_auth/firebase_auth_providers_dart',
  'firebase_auth/firebase_auth_secure_storage_dart',
  'cloud_firestore/cloud_firestore_dart',
  'cloud_firestore/cloud_firestore_dart_sqlite',
  'firebase_storage/firebase_storage_dart',
  'firebase_database/firebase_database_dart',
  'firebase_database/firebase_database_dart_sqlite',
  'firebase_installations/firebase_installations_dart',
  'firebase_remote_config/firebase_remote_config_dart',
  'firebase_error_reporting/firebase_error_reporting_dart',
  'firebase_analytics/firebase_analytics_dart',
  'cloud_functions/cloud_functions_dart',
  'firebase_app_check/firebase_app_check_dart',
  'firebase_ai/firebase_ai_dart',
  'firebase_data_connect/firebase_data_connect_dart',
  'firebase_data_connect/firebase_data_connect_dart_sqlite',
];

Future<void> main(List<String> args) async {
  // tool/public_api/bin/check_public_api.dart -> the repository root.
  final String root = p.dirname(
    p.dirname(p.dirname(p.dirname(Platform.script.toFilePath()))),
  );
  String allowlist = p.join(root, 'tool', 'public_api_allowlist.txt');
  bool update = false;
  bool pubGet = true;
  final List<String> dirs = <String>[];
  for (int i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--update':
        update = true;
      case '--no-pub-get':
        pubGet = false;
      case '--allowlist':
        if (++i >= args.length) {
          stderr.writeln('--allowlist needs a file');
          exit(2);
        }
        allowlist = args[i];
      default:
        if (args[i].startsWith('--')) {
          stderr.writeln('unknown option ${args[i]}');
          exit(2);
        }
        dirs.add(args[i]);
    }
  }
  final bool all = dirs.isEmpty;
  if (all) {
    dirs.addAll(defaultPackages.map((String d) => p.join(root, d)));
  }

  final List<Violation> found = <Violation>[];
  final List<String> scanned = <String>[];
  final List<String> failed = <String>[];
  for (final String dir in dirs) {
    final File pubspec = File(p.join(dir, 'pubspec.yaml'));
    if (!pubspec.existsSync()) {
      stderr.writeln('$dir: no pubspec.yaml');
      exit(2);
    }
    final RegExpMatch? name = RegExp(
      r'^name:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync());
    final String pkg = name!.group(1)!;
    if (pubGet && !_hasPackageConfig(dir)) {
      final ProcessResult r = await Process.run('dart', <String>[
        'pub',
        'get',
        '--no-example',
      ], workingDirectory: dir);
      if (r.exitCode != 0) {
        stderr.writeln('$pkg: dart pub get failed\n${r.stderr}');
        failed.add(pkg);
        continue;
      }
    }
    try {
      found.addAll(await scanPackage(dir, pkg));
      scanned.add(pkg);
    } on ScanException catch (e) {
      stderr.writeln(e);
      failed.add(pkg);
    }
  }
  stdout.writeln('Scanned ${scanned.length} packages: ${scanned.join(', ')}');
  if (failed.isNotEmpty) {
    stderr.writeln(
      'Could not scan ${failed.length} package(s): ${failed.join(', ')}. The check fails closed; '
      'fix the package (or its `dart pub get`) and run again.',
    );
    exit(3);
  }

  final File file = File(allowlist);
  if (update) {
    // A partial run keeps the lines of the packages it did not scan.
    final Set<String> lines = <String>{
      if (!all && file.existsSync())
        for (final String l in _readAllowlist(file))
          if (!scanned.contains(l.split('|').first)) l,
      ...found.map((Violation v) => v.key),
    };
    file.writeAsStringSync(
      _header +
          (lines.toList()..sort()).join('\n') +
          (lines.isEmpty ? '' : '\n'),
    );
    stdout.writeln('Wrote ${lines.length} lines to $allowlist');
    return;
  }

  final Set<String> allowed = file.existsSync()
      ? _readAllowlist(file).toSet()
      : <String>{};
  final Set<String> current = found.map((Violation v) => v.key).toSet();
  final List<String> fresh = (current.difference(allowed).toList())..sort();
  final List<String> stale = <String>[
    for (final String l in allowed)
      if (scanned.contains(l.split('|').first) && !current.contains(l)) l,
  ]..sort();
  if (stale.isNotEmpty) {
    stderr.writeln(
      '${stale.length} allow-list line(s) no longer match anything: the finding was fixed, or the '
      'declaration was removed or renamed (a removal from the public API is breaking; make sure it is '
      'meant). Run `dart tool/public_api/bin/check_public_api.dart --update` and commit the allow-list:',
    );
    for (final String l in stale) {
      stderr.writeln('  $l');
    }
  }
  if (fresh.isNotEmpty) {
    stderr.writeln('${fresh.length} public API finding(s) not in $allowlist:');
    for (final String l in fresh) {
      stderr.writeln('  $l');
    }
    stderr.writeln(
      'A public signature must not expose an Internal-named type, an .internal constructor, or '
      'a member annotated @internal or @visibleForTesting. Fix it (hide it from the exports, or '
      'move the seam to a `.test` constructor), or record it with --update if it is deliberate.',
    );
  }
  if (fresh.isNotEmpty || stale.isNotEmpty) {
    exit(1);
  }
  stdout.writeln('OK: ${current.length} recorded finding(s), no new ones.');
}

const String _header = '''
# Findings of tool/public_api/bin/check_public_api.dart that exist today: package|declaration|rule.
# CI fails on a finding that is not listed, and on a line that no longer matches. Do not add lines
# to hide a new one: fix it. Remove a line when its finding is fixed. Regenerate with `dart tool/public_api/bin/check_public_api.dart --update`.
''';

Iterable<String> _readAllowlist(File f) => f
    .readAsLinesSync()
    .map((String l) => l.trim())
    .where((String l) => l.isNotEmpty && !l.startsWith('#'));

/// Whether [dir] has a package config: its own, or the one at the root of the
/// pub workspace it is in (the closest parent that has one).
bool _hasPackageConfig(String dir) {
  String current = p.absolute(dir);
  while (true) {
    if (File(
      p.join(current, '.dart_tool', 'package_config.json'),
    ).existsSync()) {
      return true;
    }
    final String parent = p.dirname(current);
    if (parent == current) {
      return false;
    }
    current = parent;
  }
}
