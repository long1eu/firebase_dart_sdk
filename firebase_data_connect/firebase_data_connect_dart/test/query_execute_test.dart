// `QueryRef.execute` without a cache: every call asks the server, and the core library offers no
// cache vocabulary (departure 4 of docs/data_connect_decisions.md; the FlutterFire library of
// `flutterfire.dart` keeps `QueryFetchPolicy` and `DataSource` for parity, see compat_test.dart).
library;

import 'dart:io';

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
    dataConnect = DataConnect.test(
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

  test('execute reaches the transport', () async {
    transport.respond(<String, Object?>{'items': <Object?>[]});
    final QueryResult<Map<String, Object?>, Map<String, Object?>> result =
        await ref.execute();
    expect(transport.calls, hasLength(1));
    expect(transport.calls.single.operationName, 'ListItems');
    expect(transport.calls.single.variables, <String, Object?>{'limit': 3});
    expect(result.data, <String, Object?>{'items': <Object?>[]});
    expect(result.ref, same(ref));
  });

  test('execute asks the server again: no result is kept', () async {
    transport
      ..respond(<String, Object?>{'n': 1})
      ..respond(<String, Object?>{'n': 2});
    final QueryResult<Map<String, Object?>, Map<String, Object?>> first =
        await ref.execute();
    final QueryResult<Map<String, Object?>, Map<String, Object?>> second =
        await ref.execute();
    expect(transport.calls, hasLength(2));
    expect(first.data, <String, Object?>{'n': 1});
    expect(second.data, <String, Object?>{'n': 2});
  });

  test(
    'the core library exports its own cache vocabulary, not FlutterFire\'s',
    () {
      final String barrel = File(
        'lib/firebase_data_connect_dart.dart',
      ).readAsStringSync();
      for (final String name in <String>['QueryFetchPolicy', 'CacheStorage']) {
        expect(barrel, isNot(contains(name)), reason: name);
      }
      for (final String name in <String>[
        'FetchPolicy',
        'DataSource',
        'CacheSettings',
        'CacheStore',
      ]) {
        expect(barrel, contains(name), reason: name);
      }
    },
    testOn: 'vm',
  ); // Reads a source file.
}
