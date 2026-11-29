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
// allow-list to the current findings. A stale allow-list line (the finding is gone) is reported but
// does not fail; remove it with `--update`. Exits 1 on a new finding, 2 on a usage error.
import 'dart:io';

import 'package:check_public_api/scan.dart';
import 'package:path/path.dart' as p;

/// The Dart packages (relative to the repository root) whose API is, or will be, published. Flutter
/// packages are not scanned: `dart pub get` cannot resolve them.
const List<String> defaultPackages = <String>[
  'secure_flow/secure_flow',
  'firebase_core/firebase_app_dart',
  'firebase_core/_firebase_transport_dart',
  'firebase_core/_firebase_transport_grpc_dart',
  'firebase_auth/firebase_auth_providers_dart',
  'firebase_auth/firebase_auth_secure_storage_dart',
  'cloud_firestore/cloud_firestore_dart',
  'cloud_firestore/cloud_firestore_dart_sqlite',
  'firebase_admin/firebase_admin_dart',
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
    if (pubGet &&
        !File(p.join(dir, '.dart_tool', 'package_config.json')).existsSync()) {
      final ProcessResult r = await Process.run('dart', <String>[
        'pub',
        'get',
        '--no-example',
      ], workingDirectory: dir);
      if (r.exitCode != 0) {
        stderr.writeln('$pkg: dart pub get failed, skipped\n${r.stderr}');
        continue;
      }
    }
    found.addAll(await scanPackage(dir, pkg));
    scanned.add(pkg);
  }
  stdout.writeln('Scanned ${scanned.length} packages: ${scanned.join(', ')}');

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
    stdout.writeln(
      '${stale.length} allow-list lines no longer match (remove with --update):',
    );
    for (final String l in stale) {
      stdout.writeln('  $l');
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
    exit(1);
  }
  stdout.writeln('OK: ${current.length} recorded finding(s), no new ones.');
}

const String _header = '''
# Findings of tool/public_api/bin/check_public_api.dart that exist today: package|declaration|rule.
# CI fails on a finding that is not listed. Do not add lines to hide a new one: fix it. Remove a
# line when its finding is fixed. Regenerate with `dart tool/public_api/bin/check_public_api.dart --update`.
''';

Iterable<String> _readAllowlist(File f) => f
    .readAsLinesSync()
    .map((String l) => l.trim())
    .where((String l) => l.isNotEmpty && !l.startsWith('#'));
