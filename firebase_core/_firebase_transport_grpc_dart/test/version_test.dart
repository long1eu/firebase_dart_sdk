@TestOn('vm')
library;

import 'dart:io';

import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:test/test.dart';

void main() {
  test('grpcVersion equals the grpc version in pubspec.lock', () {
    final String lock = File('pubspec.lock').readAsStringSync();
    final RegExpMatch? match = RegExp(
      r'^  grpc:\n(?:    .*\n)*?    version: "([^"]+)"',
      multiLine: true,
    ).firstMatch(lock);
    expect(match, isNotNull, reason: 'pubspec.lock has no grpc entry');
    expect(grpcVersion, match!.group(1));
  });
}
