// GENERATED from the README files by test/readme_snippets_test.dart. Do not edit: change the
// README and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import, unnecessary_import
// ignore_for_file: unused_element

import 'dart:async';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/flutterfire.dart' as compat;

late FirebaseApp app;
late DataConnect dataConnect;

class Item {
  const Item({required this.id, required this.name});

  factory Item.fromJson(Map<String, Object?> json) =>
      Item(id: json['id']! as String, name: json['name']! as String);

  final String id;
  final String name;
}

class CreateItemVariables {
  const CreateItemVariables({required this.name});

  final String name;
}

// README.md#use/1
Future<void> dataConnectReadme_use_1() async {
  Future<void> readAndWrite() async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'AIzaSyDummyDummyDummyDummyDummyDummyDum', // placeholder: use your own key
        appId: '1:123456789012:web:0123456789abcdef',
        projectId: 'my-project',
      ),
    );
    final DataConnect dataConnect = DataConnect(
      app,
      connector: const ConnectorConfig(
        location: 'us-central1',
        serviceId: 'my-service',
        connector: 'my-connector',
      ),
    );

    final QueryRef<List<String>, void> listItems = dataConnect.query<List<String>, void>(
      'ListItems',
      decode: (Map<String, Object?> data) => <String>[
        for (final Object? item in data['items']! as List<Object?>)
          (item! as Map<String, Object?>)['name']! as String,
      ],
    );
    final QueryResult<List<String>, void> result = await listItems.execute();
    print(result.data);

    await dataConnect.executeMutation('CreateItem', variables: <String, Object?>{'name': 'first'});
    await dataConnect.close();
  }
}

// README.md#errors/1
Future<void> dataConnectReadme_errors_1() async {
  Future<void> handleErrors(DataConnect dataConnect) async {
    try {
      await dataConnect.executeQuery('ListItems');
    } on DataConnectOperationException<Object?> catch (e) {
      print('partial result: ${e.rawData}, first error: ${e.errors.first.message}');
    } on DataConnectException catch (e) {
      switch (e.errorCode) {
        case DataConnectExceptionCode.unauthenticated:
          print('sign in first');
        default:
          print('${e.code}: ${e.message}');
      }
    }
  }
}

// README.md#the-cache/1
Future<void> dataConnectReadme_the_cache_1() async {
  final DataConnect cached = DataConnect(
    app,
    connector: const ConnectorConfig(
      location: 'us-central1',
      serviceId: 'my-service',
      connector: 'my-connector',
    ),
    cache: const CacheSettings(maxAge: Duration(minutes: 5)),
  );
  final QueryRef<Map<String, Object?>, void> movies = cached.query<Map<String, Object?>, void>(
    'ListMovies',
    decode: (Map<String, Object?> data) => data,
  );
  // The default policy, preferCache: the cache when this instance fetched the result less than
  // five minutes ago, else the server.
  final QueryResult<Map<String, Object?>, void> result = await movies.execute();
  print(result.source); // DataSource.server or DataSource.cache
  // Never the server: a result of any age, or the error code cacheMiss.
  await movies.execute(fetchPolicy: FetchPolicy.cacheOnly);
  // Always the server.
  await movies.execute(fetchPolicy: FetchPolicy.serverOnly);
}

// README.md#the-emulator/1
Future<void> dataConnectReadme_the_emulator_1() async {
  const ConnectorConfig connector = ConnectorConfig(
    location: 'us-central1',
    serviceId: 'test-service',
    connector: 'test-connector',
  );

  DataConnect emulatorClient(FirebaseApp app) =>
      DataConnect.emulatorFromEnvironment(app, connector: connector) ??
      DataConnect.emulator(app, connector: connector, port: 9399);
}

// README.md#generated-code/1
Future<void> dataConnectReadme_generated_code_1() async {
  Future<void> useGeneratedCode() async {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'AIzaSyDummyDummyDummyDummyDummyDummyDum', // placeholder: use your own key
        appId: '1:123456789012:web:0123456789abcdef',
        projectId: 'my-project',
      ),
    );
    final compat.FirebaseDataConnect dataConnect = compat.FirebaseDataConnect.instanceFor(
      connectorConfig: compat.ConnectorConfig('us-central1', 'my-connector', 'my-service'),
    );
    dataConnect.useDataConnectEmulator('127.0.0.1', 9399);
  }
}

// ../../docs/guides/data_connect.md#set-up/1
Future<void> dataConnectGuide_set_up_1() async {
  DataConnect createClient() {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'AIzaSyDummyDummyDummyDummyDummyDummyDum', // placeholder: use your own key
        appId: '1:123456789012:web:0123456789abcdef',
        projectId: 'my-project',
      ),
    );
    return DataConnect(
      app,
      connector: const ConnectorConfig(
        location: 'us-central1',
        serviceId: 'my-service',
        connector: 'my-connector',
      ),
    );
  }
}

// ../../docs/guides/data_connect.md#run-a-query-or-a-mutation/1
Future<void> dataConnectGuide_run_a_query_or_a_mutation_1() async {
  Future<void> untyped(FirebaseApp app) async {
    final DataConnect dataConnect = DataConnect(
      app,
      connector: const ConnectorConfig(
        location: 'us-central1',
        serviceId: 'my-service',
        connector: 'my-connector',
      ),
    );
    try {
      final Map<String, Object?> created = await dataConnect.executeMutation(
        'CreateItem',
        variables: <String, Object?>{'name': 'first'},
      );
      print(created); // {item_insert: {id: ...}}
      final Map<String, Object?> data = await dataConnect.executeQuery('ListItems');
      print(data['items']);
    } finally {
      await dataConnect.close();
    }
  }
}

// ../../docs/guides/data_connect.md#typed-references/1
Future<void> dataConnectGuide_typed_references_1() async {
  Future<void> typed(DataConnect dataConnect) async {
    final QueryRef<List<Item>, void> listItems = dataConnect.query<List<Item>, void>(
      'ListItems',
      decode: (Map<String, Object?> data) => <Item>[
        for (final Object? row in data['items']! as List<Object?>)
          Item.fromJson(row! as Map<String, Object?>),
      ],
    );
    final QueryResult<List<Item>, void> result = await listItems.execute();
    print('${result.data.length} items, fetched ${result.fetchTime}');

    final MutationRef<String, CreateItemVariables> createItem =
        dataConnect.mutation<String, CreateItemVariables>(
          'CreateItem',
          variables: const CreateItemVariables(name: 'second'),
          encodeVariables: (CreateItemVariables variables) => <String, Object?>{'name': variables.name},
          decode: (Map<String, Object?> data) =>
              (data['item_insert']! as Map<String, Object?>)['id']! as String,
        );
    final MutationResult<String, CreateItemVariables> created = await createItem.execute();
    print('created ${created.data}');
  }
}

// ../../docs/guides/data_connect.md#the-cache/1
Future<void> dataConnectGuide_the_cache_1() async {
  final DataConnect cached = DataConnect(
    app,
    connector: const ConnectorConfig(
      location: 'us-central1',
      serviceId: 'my-service',
      connector: 'my-connector',
    ),
    cache: const CacheSettings(maxAge: Duration(minutes: 5)),
  );
  final QueryRef<Map<String, Object?>, void> movies = cached.query<Map<String, Object?>, void>(
    'ListMovies',
    decode: (Map<String, Object?> data) => data,
  );

  // preferCache (the default): the cache when this instance fetched the result in the last five
  // minutes, else the server.
  final QueryResult<Map<String, Object?>, void> first = await movies.execute();
  final QueryResult<Map<String, Object?>, void> second = await movies.execute();
  print('${first.source} then ${second.source}'); // DataSource.server then DataSource.cache

  // serverOnly: always the server; the result is stored.
  await movies.execute(fetchPolicy: FetchPolicy.serverOnly);

  // cacheOnly: never the server. A result of any age, or the error code cacheMiss.
  try {
    final QueryResult<Map<String, Object?>, void> offline = await movies.execute(
      fetchPolicy: FetchPolicy.cacheOnly,
    );
    print('fetched ${offline.fetchTime}');
  } on DataConnectException catch (e) {
    if (e.errorCode != DataConnectExceptionCode.cacheMiss) {
      rethrow;
    }
  }
}

// ../../docs/guides/data_connect.md#errors/1
Future<void> dataConnectGuide_errors_1() async {
  Future<void> readErrors(DataConnect dataConnect) async {
    try {
      await dataConnect.executeMutation('DeleteItem', variables: <String, Object?>{'id': 'not-a-uuid'});
    } on DataConnectOperationException<Object?> catch (e) {
      for (final GraphqlError error in e.errors) {
        print('${error.path.join('.')}: ${error.message} (${error.errorCode.code})');
      }
      print('the server also returned: ${e.rawData}');
    } on DataConnectException catch (e) {
      print('${e.code}: ${e.message} ${e.serverMessage ?? ''}');
    }
  }
}

// ../../docs/guides/data_connect.md#the-emulator-and-tests/1
Future<void> dataConnectGuide_the_emulator_and_tests_1() async {
  const ConnectorConfig connector = ConnectorConfig(
    location: 'us-central1',
    serviceId: 'test-service',
    connector: 'test-connector',
  );

  DataConnect testClient(FirebaseApp app) =>
      DataConnect.emulatorFromEnvironment(app, connector: connector) ??
      DataConnect.emulator(app, connector: connector, port: 9499);
}

// ../../docs/guides/data_connect.md#generated-code/1
Future<void> dataConnectGuide_generated_code_1() async {
  Future<void> generatedSetup() async {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'AIzaSyDummyDummyDummyDummyDummyDummyDum', // placeholder: use your own key
        appId: '1:123456789012:web:0123456789abcdef',
        projectId: 'demo-test',
      ),
    );
    final compat.FirebaseDataConnect dataConnect = compat.FirebaseDataConnect.instanceFor(
      connectorConfig: compat.ConnectorConfig('us-central1', 'test-connector', 'test-service'),
    );
    dataConnect.useDataConnectEmulator('127.0.0.1', 9499);
  }
}
