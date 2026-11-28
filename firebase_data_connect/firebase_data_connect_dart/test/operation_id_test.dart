// OperationRef.operationId (the operation id of a reference): the operation name, `|`, and the canonical JSON of the
// encoded variables, so equal variables give one id whatever the order their maps were filled in.
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:test/test.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'test-service',
  connector: 'test-connector',
);

int _appCount = 0;

Map<String, Object?> _same(Map<String, Object?> data) => data;

void main() {
  late FirebaseApp app;
  late DataConnect dataConnect;

  setUp(() {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'fake-api-key',
        appId: '1:1234567890:web:operationid',
        projectId: 'demo-test',
      ),
      name: 'operation-id-${_appCount++}',
    );
    dataConnect = DataConnect(app, connector: _connector);
  });

  tearDown(() async {
    await dataConnect.close();
    await app.delete();
  });

  String idOf(String name, Map<String, Object?>? variables) => dataConnect
      .query<Map<String, Object?>, Map<String, Object?>>(
        name,
        decode: _same,
        variables: variables,
      )
      .operationId;

  test('key order gives one operationId', () {
    final Map<String, Object?> forward = <String, Object?>{'a': 1, 'b': 2};
    final Map<String, Object?> backward = <String, Object?>{'b': 2, 'a': 1};
    expect(idOf('List', forward), idOf('List', backward));
    expect(idOf('List', forward), 'List|{"a":1,"b":2}');
  });

  test(
    'nesting keeps one operationId whatever the order of the inner keys',
    () {
      final Map<String, Object?> first = <String, Object?>{
        'b': 1,
        'a': <String, Object?>{
          'y': 2,
          'x': <Object?>[
            <String, Object?>{'d': 1, 'c': 2},
          ],
        },
      };
      final Map<String, Object?> second = <String, Object?>{
        'a': <String, Object?>{
          'x': <Object?>[
            <String, Object?>{'c': 2, 'd': 1},
          ],
          'y': 2,
        },
        'b': 1,
      };
      expect(idOf('Op', first), idOf('Op', second));
      expect(idOf('Op', first), 'Op|{"a":{"x":[{"c":2,"d":1}],"y":2},"b":1}');
    },
  );

  test('the order of a list is part of the id', () {
    expect(
      idOf('Op', <String, Object?>{
        'ids': <Object?>[1, 2],
      }),
      isNot(
        idOf('Op', <String, Object?>{
          'ids': <Object?>[2, 1],
        }),
      ),
    );
  });

  test('no variables give "<name>|null"', () {
    expect(idOf('ListItems', null), 'ListItems|null');
  });

  test('an empty map is not the same as no variables', () {
    expect(idOf('ListItems', <String, Object?>{}), 'ListItems|{}');
    expect(
      idOf('ListItems', <String, Object?>{}),
      isNot(idOf('ListItems', null)),
    );
  });

  test('another operation name is another id for the same variables', () {
    final Map<String, Object?> variables = <String, Object?>{'a': 1};
    expect(idOf('One', variables), isNot(idOf('Two', variables)));
  });

  test('a whole-number double gives the id of the integer', () {
    expect(
      idOf('Op', <String, Object?>{'n': 3.0}),
      idOf('Op', <String, Object?>{'n': 3}),
    );
    expect(idOf('Op', <String, Object?>{'n': 1.5}), 'Op|{"n":1.5}');
  });

  test(
    'the id is that of the encoded variables, not of the variables object',
    () {
      final QueryRef<String, ({int count, String name})> ref = dataConnect
          .query<String, ({int count, String name})>(
            'Typed',
            decode: (Map<String, Object?> data) => '$data',
            variables: (count: 2, name: 'x'),
            encodeVariables: (({int count, String name}) v) =>
                <String, Object?>{'name': v.name, 'count': v.count},
          );
      expect(ref.operationId, 'Typed|{"count":2,"name":"x"}');
    },
  );

  test(
    'a query and a mutation of the same name and variables share the id',
    () {
      final Map<String, Object?> variables = <String, Object?>{'a': 1};
      final MutationRef<Map<String, Object?>, Map<String, Object?>> mutation =
          dataConnect.mutation<Map<String, Object?>, Map<String, Object?>>(
            'Same',
            decode: _same,
            variables: variables,
          );
      expect(mutation.operationId, idOf('Same', variables));
    },
  );

  test('another instance gives the same id for the same operation', () async {
    final DataConnect other = DataConnect(app, connector: _connector);
    addTearDown(other.close);
    final String id = other
        .query<Map<String, Object?>, Map<String, Object?>>(
          'Op',
          decode: _same,
          variables: <String, Object?>{'k': 'v'},
        )
        .operationId;
    expect(id, idOf('Op', <String, Object?>{'k': 'v'}));
  });

  test('variables that break the value rules throw an ArgumentError', () {
    expect(
      () => idOf('Op', <String, Object?>{'n': double.nan}),
      throwsArgumentError,
    );
    expect(
      () => idOf('Op', <String, Object?>{'when': DateTime(2026)}),
      throwsArgumentError,
    );
  });
}
