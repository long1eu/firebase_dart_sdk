// The SQLite cache: a query result fetched in one session is read from disk in the next, without
// a request.
//
// Shows: sqliteCacheStore, FetchPolicy.cacheOnly, QueryResult.source, clearSqliteCache.
// Platform: Dart VM (also Flutter on Android, iOS, macOS, Linux and Windows).
// Run: FIREBASE_DATA_CONNECT_EMULATOR_HOST=127.0.0.1:9399 dart run example/main.dart
// Backend: the Data Connect emulator with the test connector of this repository
// (tool/start_data_connect_emulator.sh), project demo-test. The cache is a temporary
// directory, removed at the end.

import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';

Future<void> main() async {
  final String? host = Platform
      .environment['FIREBASE_DATA_CONNECT_EMULATOR_HOST']
      ?.trim();
  if (host == null || host.isEmpty) {
    stderr.writeln(
      'Set FIREBASE_DATA_CONNECT_EMULATOR_HOST=host:port (the local emulator).',
    );
    exit(64);
  }
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'demo-key',
      appId: '1:1234567890:dart:example',
      projectId: 'demo-test',
    ),
  );
  // Where the cache files live. In an app, use a directory under its cache directory.
  final Directory root = Directory.systemTemp.createTempSync(
    'fdc_sqlite_example',
  );
  final String directory = '${root.path}/data_connect';

  // The emulator address comes from the environment (checked above).
  DataConnect open() => DataConnect.emulatorFromEnvironment(
    app,
    connector: const ConnectorConfig(
      location: 'us-central1',
      serviceId: 'test-service',
      connector: 'test-connector',
    ),
    cache: CacheSettings(
      maxAge: const Duration(minutes: 5),
      store: sqliteCacheStore(directory),
    ),
  )!;

  try {
    // First session: the result comes from the server and is written to the file.
    final DataConnect first = open();
    final QueryResult<Map<String, Object?>, void> fetched = await first
        .query<Map<String, Object?>, void>(
          'ListItems',
          decode: (Map<String, Object?> data) => data,
        )
        .execute();
    stdout.writeln('first session: ${fetched.source.name}');
    await first.close();

    // Second session: the same query, answered from the file without a request.
    final DataConnect second = open();
    final QueryResult<Map<String, Object?>, void> cached = await second
        .query<Map<String, Object?>, void>(
          'ListItems',
          decode: (Map<String, Object?> data) => data,
        )
        .execute(fetchPolicy: FetchPolicy.cacheOnly);
    stdout.writeln(
      'second session: ${cached.source.name}, fetched ${cached.fetchTime}',
    );
    await second.close();

    await clearSqliteCache(directory);
  } finally {
    root.deleteSync(recursive: true);
  }
}
