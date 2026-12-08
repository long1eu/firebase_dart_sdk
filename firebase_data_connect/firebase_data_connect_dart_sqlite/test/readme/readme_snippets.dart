// GENERATED from the README files by test/readme_snippets_test.dart. Do not edit: change the
// README and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';

late FirebaseApp app;

// README.md#use/1
Future<void> sqliteReadme_use_1() async {
  final DataConnect dataConnect = DataConnect(
    app,
    connector: const ConnectorConfig(
      location: 'us-central1',
      serviceId: 'my-service',
      connector: 'my-connector',
    ),
    cache: CacheSettings(
      maxAge: const Duration(minutes: 5),
      store: sqliteCacheStore('/path/of/my/app/cache/data_connect'),
    ),
  );

  // At the start of the app, without the network: what the last run fetched.
  final QueryRef<Map<String, Object?>, void> movies = dataConnect
      .query<Map<String, Object?>, void>(
        'ListMovies',
        decode: (Map<String, Object?> data) => data,
      );
  try {
    final QueryResult<Map<String, Object?>, void> cached = await movies.execute(
      fetchPolicy: FetchPolicy.cacheOnly,
    );
    print('${cached.data} from ${cached.fetchTime}');
  } on DataConnectException catch (e) {
    if (e.errorCode != DataConnectExceptionCode.cacheMiss) {
      rethrow;
    }
  }
}

// README.md#use/2
Future<void> sqliteReadme_use_2() async {
  await clearSqliteCache('/path/of/my/app/cache/data_connect');
}
