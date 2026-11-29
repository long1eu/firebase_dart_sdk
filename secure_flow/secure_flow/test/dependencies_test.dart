// secure_flow needs nothing of Firebase: no dependency at all, no Firebase package anywhere in its
// dependency graph, and no import of another package in lib/.

@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('pubspec.yaml has no dependencies (dev dependencies only)', () {
    final String pubspec = File('pubspec.yaml').readAsStringSync();
    expect(
      RegExp(r'^dependencies:', multiLine: true).hasMatch(pubspec),
      isFalse,
    );
  });

  test('the resolved graph has no Firebase or Google Cloud package', () {
    final List<String> names = RegExp(r'^  ([a-z0-9_]+):$', multiLine: true)
        .allMatches(File('pubspec.lock').readAsStringSync())
        .map((Match m) => m[1]!)
        .toList();
    expect(names, isNotEmpty);
    expect(
      names.where(
        (String n) => n.contains('firebase') || n.startsWith('google_cloud'),
      ),
      isEmpty,
    );
  });

  test('lib/ imports only dart: libraries and secure_flow itself', () {
    for (final FileSystemEntity file in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) {
        continue;
      }
      for (final Match m in RegExp(
        r'''^\s*(?:import|export)\s+['"]package:([a-z0-9_]+)/''',
        multiLine: true,
      ).allMatches(file.readAsStringSync())) {
        expect(m[1], 'secure_flow', reason: file.path);
      }
    }
  });
}
