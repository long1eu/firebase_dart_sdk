// The relay runs on any https host and needs nothing of Firebase: no Firebase or Google Cloud
// package in its dependency graph, and no import of one. The Firebase function is the separate
// package examples/apple_relay_firebase.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const Set<String> allowedImports = <String>{
  'apple_relay',
  'crypto',
  'http',
  'secure_flow',
  'shelf',
};

void main() {
  test('the resolved graph has no Firebase or Google Cloud package', () {
    final List<String> names = resolvedGraph();
    expect(names, contains('shelf'));
    expect(
      names.where(
        (String n) => n.contains('firebase') || n.startsWith('google_cloud'),
      ),
      isEmpty,
    );
  });

  test(
    'lib/ and bin/ import only dart:, shelf, http, crypto and secure_flow',
    () {
      for (final String dir in <String>['lib', 'bin']) {
        for (final FileSystemEntity file in Directory(
          dir,
        ).listSync(recursive: true)) {
          if (file is! File || !file.path.endsWith('.dart')) {
            continue;
          }
          for (final Match m in RegExp(
            r'''^\s*(?:import|export)\s+['"]package:([a-z0-9_]+)/''',
            multiLine: true,
          ).allMatches(file.readAsStringSync())) {
            expect(allowedImports, contains(m[1]), reason: file.path);
          }
        }
      }
    },
  );
}

/// The packages in the dependency graph of this package, dev dependencies included, from
/// `dart pub deps --json`. Not from pubspec.lock: in a pub workspace that lock is shared and lists
/// the packages of every member.
List<String> resolvedGraph() {
  final ProcessResult result = Process.runSync(
    Platform.resolvedExecutable,
    <String>['pub', 'deps', '--json'],
  );
  expect(result.exitCode, 0, reason: '${result.stderr}');
  final Map<String, Object?> deps =
      jsonDecode(result.stdout as String) as Map<String, Object?>;
  final Map<String, List<String>> edges = <String, List<String>>{
    for (final Object? package in deps['packages']! as List<Object?>)
      (package! as Map<String, Object?>)['name']! as String: <String>[
        for (final Object? name
            in (package as Map<String, Object?>)['dependencies']!
                as List<Object?>)
          name! as String,
      ],
  };
  final String self = RegExp(
    r'^name:\s*(\S+)',
    multiLine: true,
  ).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1)!;
  final Set<String> seen = <String>{self};
  final List<String> queue = <String>[self];
  while (queue.isNotEmpty) {
    for (final String next in edges[queue.removeLast()] ?? const <String>[]) {
      if (seen.add(next)) {
        queue.add(next);
      }
    }
  }
  return (seen..remove(self)).toList();
}
