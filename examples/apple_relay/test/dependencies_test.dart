// The relay runs on any https host and needs nothing of Firebase: no Firebase or Google Cloud
// package in its dependency graph, and no import of one. The Firebase function is the separate
// package examples/apple_relay_firebase.

import 'dart:io';

import 'package:test/test.dart';

const Set<String> allowedImports = <String>{
  'apple_relay',
  'crypto',
  'http',
  'shelf',
};

void main() {
  test('the resolved graph has no Firebase or Google Cloud package', () {
    final List<String> names = RegExp(r'^  ([a-z0-9_]+):$', multiLine: true)
        .allMatches(File('pubspec.lock').readAsStringSync())
        .map((Match m) => m[1]!)
        .toList();
    expect(names, contains('shelf'));
    expect(
      names.where(
        (String n) => n.contains('firebase') || n.startsWith('google_cloud'),
      ),
      isEmpty,
    );
  });

  test('lib/ and bin/ import only dart:, shelf, http and crypto', () {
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
  });
}
