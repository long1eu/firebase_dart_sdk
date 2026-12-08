// The SQLite cache against the Data Connect emulator (tool/start_data_connect_emulator.sh,
// fixture tool/data_connect_emulator/dataconnect: service `test-service`, connector
// `test-connector`). Without FIREBASE_DATA_CONNECT_EMULATOR_HOST the tests skip with a reason.
@Tags(<String>['emulator'])
library;

import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';
import 'package:test/test.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'test-service',
  connector: 'test-connector',
);

void main() {
  final String? host = Platform
      .environment['FIREBASE_DATA_CONNECT_EMULATOR_HOST']
      ?.trim();
  final String? skip = host == null || host.isEmpty
      ? 'FIREBASE_DATA_CONNECT_EMULATOR_HOST is not set: start the emulator with '
            'tool/start_data_connect_emulator.sh and export the variable it prints.'
      : null;

  late Directory root;
  late String directory;
  late FirebaseApp app;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fdc_sqlite_emulator_');
    directory = '${root.path}/cache';
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'fake-api-key',
        appId: '1:1234567890:web:integration',
        projectId: 'demo-test',
      ),
      name: 'sqlite-cache-${DateTime.now().microsecondsSinceEpoch}',
    );
  });

  tearDown(() async {
    await app.delete();
    root.deleteSync(recursive: true);
  });

  DataConnect open({bool cache = true}) => DataConnect.emulatorFromEnvironment(
    app,
    connector: _connector,
    cache: cache
        ? CacheSettings(
            maxAge: const Duration(hours: 1),
            store: sqliteCacheStore(directory),
          )
        : null,
  )!;

  QueryRef<List<String>, void> names(DataConnect dataConnect) =>
      dataConnect.query<List<String>, void>(
        'ListItems',
        decode: (Map<String, Object?> data) => <String>[
          for (final Object? item in data['items']! as List<Object?>)
            (item! as Map<String, Object?>)['name']! as String,
        ],
      );

  test('a result survives close and a new instance: cacheOnly reads it from '
      'the file, and preferCache asks the server for it', () async {
    final DataConnect first = open();
    final QueryResult<List<String>, void> fetched = await names(
      first,
    ).execute();
    expect(fetched.source, DataSource.server);
    await first.close();
    expect(
      Directory(directory).listSync().map(
        (FileSystemEntity entity) => entity.uri.pathSegments.last,
      ),
      contains(matches(RegExp(r'^fdc-[0-9a-f]{32}-none\.sqlite$'))),
    );

    // A row the cached result cannot have.
    final DataConnect writer = open(cache: false);
    final String name = 'after-close-${DateTime.now().microsecondsSinceEpoch}';
    await writer.executeMutation(
      'CreateItem',
      variables: <String, Object?>{'name': name},
    );
    await writer.close();

    final DataConnect second = open();
    addTearDown(second.close);
    final QueryResult<List<String>, void> cached = await names(
      second,
    ).execute(fetchPolicy: FetchPolicy.cacheOnly);
    expect(cached.source, DataSource.cache);
    expect(cached.data, fetched.data);
    expect(cached.data, isNot(contains(name)));
    expect(
      cached.fetchTime.millisecondsSinceEpoch,
      fetched.fetchTime.millisecondsSinceEpoch,
    );

    // A result of an earlier run is never fresh, whatever maxAge is.
    final QueryResult<List<String>, void> preferred = await names(
      second,
    ).execute();
    expect(preferred.source, DataSource.server);
    expect(preferred.data, contains(name));
    // Fetched by this instance, it is fresh now.
    expect((await names(second).execute()).source, DataSource.cache);
  }, skip: skip);

  test('clearSqliteCache deletes the files; the next instance has nothing '
      'cached', () async {
    final DataConnect first = open();
    await names(first).execute();
    await first.close();
    await clearSqliteCache(directory);
    expect(Directory(directory).listSync(), isEmpty);

    final DataConnect second = open();
    addTearDown(second.close);
    await expectLater(
      names(second).execute(fetchPolicy: FetchPolicy.cacheOnly),
      throwsA(
        isA<DataConnectException>().having(
          (DataConnectException e) => e.errorCode,
          'errorCode',
          DataConnectExceptionCode.cacheMiss,
        ),
      ),
    );
  }, skip: skip);
}
