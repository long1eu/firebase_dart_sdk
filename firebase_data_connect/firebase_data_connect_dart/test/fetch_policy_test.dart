// Fetch policies without a cache (departure 4 of docs/data_connect_decisions.md).
library;

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:test/test.dart';

import 'support/fake_tokens.dart';
import 'support/fake_transport.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

Map<String, Object?> _sameMap(Map<String, Object?> data) => data;

void main() {
  late FakeTransport transport;
  late DataConnect dataConnect;
  late QueryRef<Map<String, Object?>, Map<String, Object?>> ref;

  setUp(() {
    transport = FakeTransport();
    dataConnect = DataConnect(
      newTestApp(),
      connector: _connector,
      transportFactory: transport.create,
    );
    ref = dataConnect.query<Map<String, Object?>, Map<String, Object?>>(
      'ListItems',
      decode: _sameMap,
      variables: <String, Object?>{'limit': 3},
    );
  });

  tearDown(() => dataConnect.close());

  test(
    'preferCache reaches the transport and returns DataSource.server',
    () async {
      transport.respond(<String, Object?>{'items': <Object?>[]});
      final QueryResult<Map<String, Object?>, Map<String, Object?>> result =
          await ref.execute(fetchPolicy: QueryFetchPolicy.preferCache);
      expect(transport.calls, hasLength(1));
      expect(transport.calls.single.operationName, 'ListItems');
      expect(transport.calls.single.variables, <String, Object?>{'limit': 3});
      expect(result.source, DataSource.server);
      expect(result.data, <String, Object?>{'items': <Object?>[]});
      expect(result.ref, same(ref));
    },
  );

  test('preferCache is the default', () async {
    final QueryResult<Map<String, Object?>, Map<String, Object?>> result =
        await ref.execute();
    expect(transport.calls, hasLength(1));
    expect(result.source, DataSource.server);
  });

  test('preferCache asks the server again: no result is kept', () async {
    transport
      ..respond(<String, Object?>{'n': 1})
      ..respond(<String, Object?>{'n': 2});
    await ref.execute();
    final QueryResult<Map<String, Object?>, Map<String, Object?>> second =
        await ref.execute(fetchPolicy: QueryFetchPolicy.preferCache);
    expect(transport.calls, hasLength(2));
    expect(second.data, <String, Object?>{'n': 2});
    expect(second.source, DataSource.server);
  });

  test(
    'serverOnly reaches the transport and returns DataSource.server',
    () async {
      transport.respond(<String, Object?>{'n': 1});
      final QueryResult<Map<String, Object?>, Map<String, Object?>> result =
          await ref.execute(fetchPolicy: QueryFetchPolicy.serverOnly);
      expect(transport.calls, hasLength(1));
      expect(result.source, DataSource.server);
      expect(result.data, <String, Object?>{'n': 1});
    },
  );

  test('cacheOnly throws cache-miss with no call', () async {
    await expectLater(
      ref.execute(fetchPolicy: QueryFetchPolicy.cacheOnly),
      throwsA(
        isA<DataConnectException>()
            .having((DataConnectException e) => e.code, 'code', 'cache-miss')
            .having((DataConnectException e) => e.cause, 'cause', isNull),
      ),
    );
    expect(transport.calls, isEmpty);
    expect(transport.configs, isEmpty, reason: 'no transport was even created');
  });

  test('cacheOnly throws cache-miss after a server result too', () async {
    await ref.execute(fetchPolicy: QueryFetchPolicy.serverOnly);
    await expectLater(
      ref.execute(fetchPolicy: QueryFetchPolicy.cacheOnly),
      throwsA(
        isA<DataConnectException>().having(
          (DataConnectException e) => e.code,
          'code',
          'cache-miss',
        ),
      ),
    );
    expect(transport.calls, hasLength(1));
  });

  test('cacheOnly does not reach the subscribers', () async {
    transport.respond(<String, Object?>{'n': 1});
    final List<Object?> events = <Object?>[];
    final subscription = ref.subscribe().listen(
      (QueryResult<Map<String, Object?>, Map<String, Object?>> r) =>
          events.add(r.data),
      onError: events.add,
    );
    await pumpEventQueue();
    await expectLater(
      ref.execute(fetchPolicy: QueryFetchPolicy.cacheOnly),
      throwsA(isA<DataConnectException>()),
    );
    await pumpEventQueue();
    await subscription.cancel();
    expect(events, <Object?>[
      <String, Object?>{'n': 1},
    ]);
    expect(transport.calls, hasLength(1));
  });
}
