// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:io';
import 'dart:math';

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// The emulator `host:port`; the tests refuse to run without it.
String get emulatorHost {
  final host = Platform.environment['FIREBASE_DATABASE_EMULATOR_HOST'];
  if (host == null || host.isEmpty) {
    fail(
      'FIREBASE_DATABASE_EMULATOR_HOST is not set; these tests only run '
      'against the Realtime Database emulator.',
    );
  }
  return host;
}

final _random = Random();

/// A database on a fresh emulator namespace (open rules, no data), so tests
/// share nothing.
///
/// The production client is a stub that fails every request: emulator tests
/// must never send real credentials anywhere.
Database createDatabaseForTest({
  Object? authOverride = const _Absent(),
  String? namespace,
}) {
  final ns = namespace ?? 'proto-${_random.nextInt(1 << 32).toRadixString(16)}';
  final url = 'https://$ns.firebaseio.com';
  final noProduction = MockClient(
    (_) => throw StateError('production client used in an emulator test'),
  );
  final service = authOverride is _Absent
      ? DatabaseService(
          client: noProduction,
          databaseURL: url,
          emulatorHost: emulatorHost,
        )
      : DatabaseService(
          client: noProduction,
          databaseURL: url,
          emulatorHost: emulatorHost,
          databaseAuthVariableOverride: authOverride,
        );
  addTearDown(service.delete);
  return service.database();
}

/// An admin database on [namespace], to set up data and rules for a
/// database with an auth override.
Database adminDatabase(String namespace) {
  final service = DatabaseService(
    client: MockClient((_) => throw StateError('production client used')),
    databaseURL: 'https://$namespace.firebaseio.com',
    emulatorHost: emulatorHost,
  );
  addTearDown(service.delete);
  return service.database();
}

class _Absent {
  const _Absent();
}
