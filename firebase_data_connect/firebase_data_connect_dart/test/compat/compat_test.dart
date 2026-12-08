// The compat library `package:firebase_data_connect_dart/flutterfire.dart`.
//
// The groups "Optional", "Timestamp" and "AnyValue" are ported from FlutterFire
// firebase_data_connect 0.4.2 (commit 6a80b1b), test/src/optional_test.dart, timestamp_test.dart
// and any_test.dart. Copyright 2024 Google LLC, Apache License 2.0; see NOTICE. Changed: package
// imports, explicit types, and the Timestamp departure 13 of docs/data_connect_decisions.md (left-padded fractions,
// floored seconds before the epoch), pinned in its own group.
library;

import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show RpcStatus;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/flutterfire.dart';
import 'package:firebase_data_connect_dart/src/compat/errors.dart'
    show compatErrorOf;
import 'package:firebase_data_connect_dart/src/errors.dart' as core;
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/version.dart';
import 'package:test/test.dart';

import '../support/fake_tokens.dart';
import '../support/fake_transport.dart';

const String _subscribeWarning =
    'server push is not supported in $packageVersion; this stream shows results this app fetches';
const String _cacheWarning =
    'CacheStorage.persistent needs FirebaseDataConnect.persistentCacheStore; '
    'the cache is in memory';

/// True when compiled to JavaScript.
const bool _onWeb = bool.fromEnvironment('dart.library.js_interop');
const bool _bigIntDiffers = identical(0, 0.0);

class _MyObject {
  String myStr = '1';
  int myInt = 1;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'myStr': myStr,
    'myInt': myInt,
  };
}

ConnectorConfig _config() => ConnectorConfig('us-central1', 'conn', 'svc');

Map<String, Object?> _decodeMap(String json) =>
    jsonDecode(json) as Map<String, Object?>;

String _encodeMap(Map<String, Object?> vars) => jsonEncode(vars);

Matcher _compatError(DataConnectErrorCode kind, {String? causeCode}) =>
    isA<DataConnectError>()
        .having(
          (DataConnectError e) => e.dataConnectErrorCode,
          'dataConnectErrorCode',
          kind,
        )
        .having((DataConnectError e) => e.code, 'code', kind.toString())
        .having((DataConnectError e) => e.plugin, 'plugin', 'Data Connect')
        .having(
          (DataConnectError e) => e.cause,
          'cause',
          causeCode == null
              ? isA<core.DataConnectException>()
              : isA<core.DataConnectException>().having(
                  (core.DataConnectException c) => c.code,
                  'code',
                  causeCode,
                ),
        );

/// A [DataConnectError] of kind `other` made from an error of type [T] (not a core exception).
TypeMatcher<DataConnectError> _otherFrom<T>() => isA<DataConnectError>()
    .having(
      (DataConnectError e) => e.dataConnectErrorCode,
      'dataConnectErrorCode',
      DataConnectErrorCode.other,
    )
    .having((DataConnectError e) => e.cause, 'cause', isA<T>());

class _ThrowingToJson {
  Object? toJson() => throw StateError('no JSON for this one');
}

void main() {
  tearDown(FirebaseDataConnect.resetInstancesForTesting);

  _optionalGroup();
  _timestampGroup();
  _anyValueGroup();

  test('nativeToJson<DateTime> against chosen dates', () {
    // The text package:intl's DateFormat('yyyy-MM-dd') gives for each date.
    final Map<DateTime, String> dates = <DateTime, String>{
      DateTime(2024, 1, 5): '2024-01-05',
      DateTime(2024, 12, 31, 23, 59, 59): '2024-12-31',
      DateTime.utc(1970): '1970-01-01',
      DateTime(1, 2, 3): '0001-02-03',
      DateTime(999, 10, 9): '0999-10-09',
      DateTime(9999, 12, 31): '9999-12-31',
      DateTime.utc(2000, 2, 29): '2000-02-29',
    };
    dates.forEach((DateTime date, String text) {
      expect(nativeToJson<DateTime>(date), text, reason: '$date');
    });
  });

  group('error mapping table', () {
    // Every code of the core enum has a row: a new code must be placed on purpose.
    const Map<core.DataConnectExceptionCode, DataConnectErrorCode>
    table = <core.DataConnectExceptionCode, DataConnectErrorCode>{
      core.DataConnectExceptionCode.unauthenticated:
          DataConnectErrorCode.unauthorized,
      core.DataConnectExceptionCode.unavailable:
          DataConnectErrorCode.unavailable,
      core.DataConnectExceptionCode.deadlineExceeded:
          DataConnectErrorCode.unavailable,
      core.DataConnectExceptionCode.codecFailed:
          DataConnectErrorCode.codecFailed,
      core.DataConnectExceptionCode.invalidResponse:
          DataConnectErrorCode.codecFailed,
      core.DataConnectExceptionCode.notFound: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.permissionDenied:
          DataConnectErrorCode.other,
      core.DataConnectExceptionCode.internal: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.cancelled: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.clientClosed: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.failedPrecondition:
          DataConnectErrorCode.other,
      core.DataConnectExceptionCode.unknown: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.invalidArgument: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.alreadyExists: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.resourceExhausted:
          DataConnectErrorCode.other,
      core.DataConnectExceptionCode.aborted: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.outOfRange: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.unimplemented: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.dataLoss: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.partialError: DataConnectErrorCode.other,
      core.DataConnectExceptionCode.cacheMiss: DataConnectErrorCode.cacheMiss,
    };

    test('has a row for every core code', () {
      expect(table.keys.toSet(), core.DataConnectExceptionCode.values.toSet());
    });

    for (final MapEntry<core.DataConnectExceptionCode, DataConnectErrorCode> row
        in table.entries) {
      test('${row.key.code} → ${row.value.name}', () {
        final core.DataConnectException source = core.DataConnectException(
          row.key,
          message: 'm',
        );
        final DataConnectError error = compatErrorOf<Object?>(source);
        expect(error, _compatError(row.value, causeCode: row.key.code));
        expect(error, isNot(isA<DataConnectOperationError<Object?>>()));
        expect(error.cause, same(source));
        expect(error.message, 'm');
      });
    }

    test(
      'partial-error → DataConnectOperationError(other) with errors, raw and decoded data',
      () {
        final core.DataConnectOperationException<String> source =
            core.DataConnectOperationException<String>(
              errors: <core.GraphqlError>[
                core.GraphqlError(
                  message: 'bad item',
                  path: const <core.GraphqlPathSegment>[
                    core.GraphqlFieldSegment('items'),
                    core.GraphqlIndexSegment(2),
                    core.GraphqlFieldSegment('name'),
                  ],
                ),
              ],
              rawData: const <String, Object?>{'items': <Object?>[]},
              data: 'decoded',
            );
        final DataConnectError error = compatErrorOf<String>(source);
        expect(error, isA<DataConnectOperationError<String>>());
        expect(
          error,
          _compatError(DataConnectErrorCode.other, causeCode: 'partial-error'),
        );
        final DataConnectOperationFailureResponse<String> response =
            (error as DataConnectOperationError<String>).response;
        expect(response.data, 'decoded');
        expect(response.rawData, <String, Object?>{'items': <Object?>[]});
        expect(response.errors.single.message, 'bad item');
        expect(response.errors.single.path, <DataConnectPathSegment>[
          DataConnectFieldPathSegment('items'),
          DataConnectListIndexPathSegment(2),
          DataConnectFieldPathSegment('name'),
        ]);
      },
    );

    test('through a ref: unauthenticated is unauthorized', () async {
      final FakeTransport transport = FakeTransport()
        ..fail(RpcStatus.unauthenticated);
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: transport.create,
        logger: (_) {},
      );
      await expectLater(
        dc.query('Op', _decodeMap, emptySerializer, null).execute(),
        throwsA(
          _compatError(
            DataConnectErrorCode.unauthorized,
            causeCode: 'unauthenticated',
          ),
        ),
      );
    });

    test(
      'through a ref: GraphQL errors are a DataConnectOperationError',
      () async {
        final FakeTransport transport = FakeTransport()
          ..respond(
            <String, Object?>{'n': 1},
            errors: <core.GraphqlError>[
              core.GraphqlError(
                message: 'e',
                path: const <core.GraphqlPathSegment>[
                  core.GraphqlFieldSegment('n'),
                ],
              ),
            ],
          );
        final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
          app: newTestApp(),
          connectorConfig: _config(),
          transportFactory: transport.create,
          logger: (_) {},
        );
        final MutationRef<Map<String, Object?>, void> ref = dc
            .mutation<Map<String, Object?>, void>(
              'Op',
              _decodeMap,
              emptySerializer,
              null,
            );
        await expectLater(
          ref.execute(),
          throwsA(
            isA<DataConnectOperationError<Map<String, Object?>>>().having(
              (DataConnectOperationError<Map<String, Object?>> e) =>
                  e.response.data,
              'response.data',
              <String, Object?>{'n': 1},
            ),
          ),
        );
      },
    );

    test('through a ref: cacheOnly is cacheMiss with no call', () async {
      final FakeTransport transport = FakeTransport();
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: transport.create,
        logger: (_) {},
      );
      await expectLater(
        dc
            .query('Op', _decodeMap, emptySerializer, null)
            .execute(fetchPolicy: QueryFetchPolicy.cacheOnly),
        throwsA(
          isA<DataConnectError>()
              .having(
                (DataConnectError e) => e.dataConnectErrorCode,
                'dataConnectErrorCode',
                DataConnectErrorCode.cacheMiss,
              )
              .having(
                (DataConnectError e) => e.cause,
                'cause',
                isA<core.DataConnectException>().having(
                  (core.DataConnectException e) => e.code,
                  'code',
                  'cache-miss',
                ),
              ),
        ),
      );
      expect(transport.calls, isEmpty);
    });

    test('preferCache and serverOnly reach the server', () async {
      final FakeTransport transport = FakeTransport();
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: transport.create,
        logger: (_) {},
      );
      final QueryRef<Map<String, Object?>, void> ref = dc
          .query<Map<String, Object?>, void>(
            'Op',
            _decodeMap,
            emptySerializer,
            null,
          );
      final QueryResult<Map<String, Object?>, void> first = await ref.execute();
      final QueryResult<Map<String, Object?>, void> second = await ref.execute(
        fetchPolicy: QueryFetchPolicy.serverOnly,
      );
      expect(transport.calls, hasLength(2));
      expect(first.source, DataSource.server);
      expect(second.source, DataSource.server);
      expect(first.ref, same(ref));
      expect(first.dataConnect, same(dc));
    });
  });

  group('instanceFor', () {
    test('caches by app identity and connector config', () {
      final FirebaseApp app = newTestApp();
      final FirebaseDataConnect first = FirebaseDataConnect.instanceFor(
        app: app,
        connectorConfig: _config(),
      );
      expect(
        FirebaseDataConnect.instanceFor(app: app, connectorConfig: _config()),
        same(first),
      );
      expect(
        FirebaseDataConnect.instanceFor(
          app: app,
          connectorConfig: ConnectorConfig('us-central1', 'other', 'svc'),
        ),
        isNot(same(first)),
      );
      expect(
        FirebaseDataConnect.instanceFor(
          app: newTestApp(),
          connectorConfig: _config(),
        ),
        isNot(same(first)),
      );
      expect(first.app, same(app));
      expect(first.connectorConfig.toJson(), _config().toJson());
    });

    test(
      'app deletion drops the instance; a new app of the same name gets a new one',
      () async {
        const String name = 'dc-compat-reused-name';
        final FirebaseOptions options = FirebaseOptions(
          apiKey: fakeApiKey,
          appId: fakeAppId,
          projectId: fakeProjectId,
        );
        final FirebaseApp app = FirebaseApp.withOptions(options, name: name);
        final FakeTransport transport = FakeTransport();
        final FirebaseDataConnect first = FirebaseDataConnect.instanceFor(
          app: app,
          connectorConfig: _config(),
          transportFactory: transport.create,
          logger: (_) {},
        );
        await first.query('Op', _decodeMap, emptySerializer, null).execute();
        await app.delete();
        await pumpEventQueue();
        expect(
          transport.isClosed,
          isTrue,
          reason: 'the core client was closed',
        );
        await expectLater(
          first.query('Op', _decodeMap, emptySerializer, null).execute(),
          throwsA(
            _compatError(
              DataConnectErrorCode.other,
              causeCode: 'client-closed',
            ),
          ),
        );

        final FirebaseApp again = FirebaseApp.withOptions(options, name: name);
        addTearDown(again.delete);
        final FirebaseDataConnect second = FirebaseDataConnect.instanceFor(
          app: again,
          connectorConfig: _config(),
        );
        expect(second, isNot(same(first)));
        expect(second.app, same(again));
      },
    );

    test('refuses a bad ConnectorConfig before any operation', () {
      final FakeTransport transport = FakeTransport();
      for (final (String part, ConnectorConfig config)
          in <(String, ConnectorConfig)>[
            ('location', ConnectorConfig('US-Central1', 'conn', 'svc')),
            ('connector', ConnectorConfig('us-central1', '-conn', 'svc')),
            ('serviceId', ConnectorConfig('us-central1', 'conn', 'svc-')),
            ('serviceId', ConnectorConfig('us-central1', 'conn', '')),
            ('connector', ConnectorConfig('us-central1', 'c' * 64, 'svc')),
          ]) {
        expect(
          () => FirebaseDataConnect.instanceFor(
            app: newTestApp(),
            connectorConfig: config,
            transportFactory: transport.create,
          ),
          throwsA(
            isA<ArgumentError>()
                .having(
                  (ArgumentError e) => e.name,
                  'name',
                  'ConnectorConfig.$part',
                )
                .having(
                  (ArgumentError e) => e.toString(),
                  'toString()',
                  isNot(contains('US-Central1')),
                ),
          ),
        );
      }
      expect(transport.configs, isEmpty);
    });

    test('a refused config is not cached', () {
      final FirebaseApp app = newTestApp();
      final ConnectorConfig bad = ConnectorConfig('US', 'conn', 'svc');
      expect(
        () => FirebaseDataConnect.instanceFor(app: app, connectorConfig: bad),
        throwsArgumentError,
      );
      expect(
        () => FirebaseDataConnect.instanceFor(app: app, connectorConfig: bad),
        throwsArgumentError,
      );
    });
  });

  group('query()', () {
    test('the same QueryRef for an equal id while it has listeners', () async {
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: FakeTransport().create,
        logger: (_) {},
      );
      final QueryRef<Map<String, Object?>, Map<String, Object?>> ref = dc.query(
        'ListItems',
        _decodeMap,
        _encodeMap,
        <String, Object?>{'a': 1, 'b': 2},
      );
      expect(
        dc.query('ListItems', _decodeMap, _encodeMap, <String, Object?>{
          'a': 1,
          'b': 2,
        }),
        isNot(same(ref)),
        reason: 'no listeners yet',
      );
      final StreamSubscription<
        QueryResult<Map<String, Object?>, Map<String, Object?>>
      >
      subscription = ref.subscribe().listen((_) {}, onError: (Object _) {});
      await pumpEventQueue();
      expect(
        dc.query('ListItems', _decodeMap, _encodeMap, <String, Object?>{
          'b': 2,
          'a': 1,
        }),
        same(ref),
      );
      expect(
        dc.query('ListItems', _decodeMap, _encodeMap, <String, Object?>{
          'a': 2,
          'b': 2,
        }),
        isNot(same(ref)),
      );
      expect(
        dc.query<Map<String, Object?>, Map<String, Object?>>(
          'Other',
          _decodeMap,
          _encodeMap,
          <String, Object?>{'a': 1, 'b': 2},
        ),
        isNot(same(ref)),
      );
      await subscription.cancel();
      expect(
        dc.query('ListItems', _decodeMap, _encodeMap, <String, Object?>{
          'a': 1,
          'b': 2,
        }),
        isNot(same(ref)),
        reason: 'no listeners any more',
      );
    });

    test('computes the operation id without building the core client', () async {
      // The core client refuses this project id when it is built; query() and operationId do not
      // build it, only an operation does.
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(projectId: 'bad/project'),
        connectorConfig: _config(),
        transportFactory: FakeTransport().create,
        logger: (_) {},
      );
      final QueryRef<Map<String, Object?>, Map<String, Object?>> ref = dc.query(
        'ListItems',
        _decodeMap,
        _encodeMap,
        <String, Object?>{'b': 2.0, 'a': 1},
      );
      expect(ref.operationId, 'ListItems|{"a":1,"b":2}');
      await expectLater(ref.execute(), throwsA(_otherFrom<ArgumentError>()));
    });

    test(
      'variables the value rules refuse fail the operation, not query()',
      () async {
        final FakeTransport transport = FakeTransport();
        final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
          app: newTestApp(),
          connectorConfig: _config(),
          transportFactory: transport.create,
          logger: (_) {},
        );
        final QueryRef<Map<String, Object?>, String> ref = dc.query(
          'Op',
          _decodeMap,
          (String vars) => vars,
          '[1, 2]',
        );
        await expectLater(ref.execute(), throwsA(_otherFrom<ArgumentError>()));
        expect(transport.calls, isEmpty);
      },
    );

    test('a varsSerializer that throws anything leaves query() returning a '
        'reference while a query is tracked (NEW-7)', () async {
      final FakeTransport transport = FakeTransport();
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: transport.create,
        logger: (_) {},
      );
      final StreamSubscription<QueryResult<Map<String, Object?>, void>>
      subscription = dc
          .query('Tracked', _decodeMap, emptySerializer, null)
          .subscribe()
          .listen((_) {}, onError: (Object _) {});
      await pumpEventQueue();
      addTearDown(subscription.cancel);

      for (final Error thrown in <Error>[
        StateError('serializer state'),
        TypeError(),
        UnsupportedError('serializer'),
      ]) {
        final QueryRef<Map<String, Object?>, String> ref = dc.query(
          'Op',
          _decodeMap,
          (String _) => throw thrown,
          'vars',
        );
        expect(ref.operationName, 'Op', reason: '${thrown.runtimeType}');
      }
    });
  });

  group('execute() reports every failure as a DataConnectError (C6)', () {
    FirebaseDataConnect connectWith(FakeTransport transport) =>
        FirebaseDataConnect.instanceFor(
          app: newTestApp(),
          connectorConfig: _config(),
          transportFactory: transport.create,
          logger: (_) {},
        );

    test(
      'a StateError from a query is other, with the error as cause',
      () async {
        final FakeTransport transport = FakeTransport()
          ..throwError(StateError('FirebaseOptions.appId is empty'));
        final QueryRef<Map<String, Object?>, void> ref = connectWith(
          transport,
        ).query('Op', _decodeMap, emptySerializer, null);

        await expectLater(
          ref.execute(),
          throwsA(
            _otherFrom<StateError>().having(
              (DataConnectError e) => e.message,
              'message',
              'FirebaseOptions.appId is empty',
            ),
          ),
        );
      },
    );

    test('an ArgumentError from a mutation is other, named but without the '
        'value', () async {
      final FakeTransport transport = FakeTransport()
        ..throwError(
          ArgumentError.value('SECRET-VALUE', 'projectId', 'is not valid'),
        );
      final MutationRef<Map<String, Object?>, void> ref = connectWith(
        transport,
      ).mutation('Op', _decodeMap, emptySerializer, null);

      Object? error;
      try {
        await ref.execute();
      } on Object catch (e) {
        error = e;
      }

      expect(error, _otherFrom<ArgumentError>());
      expect((error! as DataConnectError).message, 'projectId: is not valid');
      expect(error.toString(), isNot(contains('SECRET-VALUE')));
    });

    test('a StateError on subscribe reaches the listener as other', () async {
      final FakeTransport transport = FakeTransport()
        ..throwError(StateError('FirebaseOptions.appId is empty'));
      final QueryRef<Map<String, Object?>, void> ref = connectWith(
        transport,
      ).query('Op', _decodeMap, emptySerializer, null);
      final Completer<Object> failure = Completer<Object>();
      final StreamSubscription<QueryResult<Map<String, Object?>, void>>
      subscription = ref.subscribe().listen(
        (_) {},
        onError: (Object e) {
          if (!failure.isCompleted) {
            failure.complete(e);
          }
        },
      );
      addTearDown(subscription.cancel);

      expect(await failure.future, _otherFrom<StateError>());
    });

    test('another error type passes through unchanged', () async {
      final FakeTransport transport = FakeTransport()
        ..throwError(UnsupportedError('a defect'));
      final QueryRef<Map<String, Object?>, void> ref = connectWith(
        transport,
      ).query('Op', _decodeMap, emptySerializer, null);

      await expectLater(ref.execute(), throwsUnsupportedError);
    });
  });

  group('useDataConnectEmulator: Android host mapping', () {
    Future<TransportConfig> targetAfter(
      String host, {
      required bool isAndroid,
      bool automaticHostMapping = true,
    }) async {
      final FakeTransport transport = FakeTransport();
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: transport.create,
        logger: (_) {},
        isAndroid: isAndroid,
      );
      dc.useDataConnectEmulator(
        host,
        9399,
        automaticHostMapping: automaticHostMapping,
      );
      await dc.query('Op', _decodeMap, emptySerializer, null).execute();
      return transport.configs.single;
    }

    test('on Android, localhost and 127.0.0.1 become 10.0.2.2', () async {
      for (final String host in <String>['localhost', '127.0.0.1']) {
        final TransportConfig config = await targetAfter(isAndroid: true, host);
        expect(config.host, '10.0.2.2', reason: host);
        expect(config.port, 9399);
        expect(config.secure, isFalse);
      }
    });

    test('on Android, another host is kept', () async {
      expect(
        (await targetAfter(isAndroid: true, '192.168.1.20')).host,
        '192.168.1.20',
      );
    });

    test(
      'on Android without automaticHostMapping, localhost is kept',
      () async {
        expect(
          (await targetAfter(
            isAndroid: true,
            'localhost',
            automaticHostMapping: false,
          )).host,
          'localhost',
        );
      },
    );

    test('elsewhere, localhost and 127.0.0.1 are kept', () async {
      expect(
        (await targetAfter(isAndroid: false, 'localhost')).host,
        'localhost',
      );
      expect(
        (await targetAfter(isAndroid: false, '127.0.0.1')).host,
        '127.0.0.1',
      );
    });

    test('a bad port is an ArgumentError', () {
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        logger: (_) {},
        isAndroid: false,
      );
      expect(
        () => dc.useDataConnectEmulator('localhost', 0),
        throwsArgumentError,
      );
      expect(
        () => dc.useDataConnectEmulator('localhost', 65536),
        throwsArgumentError,
      );
    });
  });

  group('warnings', () {
    test(
      'persistent storage without a store caches in memory, with one warning',
      () async {
        final List<String> logs = <String>[];
        final FirebaseApp app = newTestApp();
        final FakeTransport transport = FakeTransport()
          ..respond(<String, Object?>{'n': 1});
        final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
          app: app,
          connectorConfig: _config(),
          cacheSettings: CacheSettings(
            storage: CacheStorage.persistent,
            maxAge: const Duration(minutes: 5),
          ),
          transportFactory: transport.create,
          logger: logs.add,
        );
        expect(logs, <String>[_cacheWarning]);
        expect(
          FirebaseDataConnect.instanceFor(
            app: app,
            connectorConfig: _config(),
            cacheSettings: CacheSettings(),
          ),
          same(dc),
        );
        final QueryRef<Map<String, Object?>, void> ref = dc.query(
          'Op',
          _decodeMap,
          emptySerializer,
          null,
        );
        final QueryResult<Map<String, Object?>, void> first = await ref
            .execute();
        expect(first.source, DataSource.server);
        // The second answer is the cache's: no request.
        final QueryResult<Map<String, Object?>, void> second = await ref
            .execute();
        expect(second.source, DataSource.cache);
        expect(second.data, <String, Object?>{'n': 1});
        expect(transport.calls, hasLength(1));
        expect(logs, <String>[_cacheWarning]);
      },
    );

    test('memory storage warns nothing', () {
      final List<String> logs = <String>[];
      FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        cacheSettings: CacheSettings(storage: CacheStorage.memory),
        logger: logs.add,
      );
      expect(logs, isEmpty);
    });

    test('a negative maxAge is an ArgumentError', () {
      expect(
        () => FirebaseDataConnect.instanceFor(
          app: newTestApp(),
          connectorConfig: _config(),
          cacheSettings: CacheSettings(maxAge: const Duration(seconds: -1)),
        ),
        throwsArgumentError,
      );
    });

    test('the three policies are the core client\'s', () async {
      final FakeTransport transport = FakeTransport()
        ..respond(<String, Object?>{'n': 1})
        ..respond(<String, Object?>{'n': 2});
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        cacheSettings: CacheSettings(
          storage: CacheStorage.memory,
          maxAge: const Duration(minutes: 5),
        ),
        transportFactory: transport.create,
        logger: (_) {},
      );
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'Op',
        _decodeMap,
        emptySerializer,
        null,
      );
      await expectLater(
        ref.execute(fetchPolicy: QueryFetchPolicy.cacheOnly),
        throwsA(_compatError(DataConnectErrorCode.cacheMiss)),
      );
      expect((await ref.execute()).source, DataSource.server);
      final QueryResult<Map<String, Object?>, void> cached = await ref.execute(
        fetchPolicy: QueryFetchPolicy.cacheOnly,
      );
      expect(cached.source, DataSource.cache);
      expect(cached.data, <String, Object?>{'n': 1});
      final QueryResult<Map<String, Object?>, void> server = await ref.execute(
        fetchPolicy: QueryFetchPolicy.serverOnly,
      );
      expect(server.source, DataSource.server);
      expect(server.data, <String, Object?>{'n': 2});
      expect(transport.calls, hasLength(2));
    });

    test('no cacheSettings, no warning', () {
      final List<String> logs = <String>[];
      FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        logger: logs.add,
      );
      expect(logs, isEmpty);
    });

    test('CacheSettings defaults', () {
      final CacheSettings settings = CacheSettings();
      expect(settings.maxAge, Duration.zero);
      expect(
        settings.storage,
        _onWeb ? CacheStorage.memory : CacheStorage.persistent,
      );
      expect(
        CacheSettings(storage: CacheStorage.memory).storage,
        CacheStorage.memory,
      );
    });

    test('subscribe() warns once', () async {
      final List<String> logs = <String>[];
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: FakeTransport().create,
        logger: logs.add,
      );
      final QueryRef<Map<String, Object?>, void> first = dc.query(
        'A',
        _decodeMap,
        emptySerializer,
        null,
      );
      final QueryRef<Map<String, Object?>, void> second = dc.query(
        'B',
        _decodeMap,
        emptySerializer,
        null,
      );
      final Stream<QueryResult<Map<String, Object?>, void>> unlistened = first
          .subscribe();
      expect(unlistened, isNotNull);
      expect(logs, isEmpty, reason: 'logged on listen');
      final List<StreamSubscription<QueryResult<Map<String, Object?>, void>>>
      subscriptions =
          <StreamSubscription<QueryResult<Map<String, Object?>, void>>>[
            first.subscribe().listen((_) {}, onError: (Object _) {}),
            first.subscribe().listen((_) {}, onError: (Object _) {}),
            second.subscribe().listen((_) {}, onError: (Object _) {}),
          ];
      await pumpEventQueue();
      expect(logs, <String>[_subscribeWarning]);
      for (final StreamSubscription<QueryResult<Map<String, Object?>, void>> s
          in subscriptions) {
        await s.cancel();
      }
      final StreamSubscription<QueryResult<Map<String, Object?>, void>> again =
          dc
              .query('A', _decodeMap, emptySerializer, null)
              .subscribe()
              .listen((_) {}, onError: (Object _) {});
      await pumpEventQueue();
      await again.cancel();
      expect(logs, <String>[_subscribeWarning]);
    });

    test('subscribe() is a broadcast stream, as FlutterFire\'s (C4)', () async {
      final FakeTransport transport = FakeTransport()
        ..respond(<String, Object?>{'n': 1})
        ..respond(<String, Object?>{'n': 1});
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: transport.create,
        logger: (_) {},
      );
      final Stream<QueryResult<Map<String, Object?>, void>> stream = dc
          .query('A', _decodeMap, emptySerializer, null)
          .subscribe();

      expect(stream.isBroadcast, isTrue);
      final List<Object?> first = <Object?>[];
      final List<Object?> second = <Object?>[];
      final StreamSubscription<QueryResult<Map<String, Object?>, void>> a =
          stream.listen((QueryResult<Map<String, Object?>, void> r) {
            first.add(r.data);
          }, onError: first.add);
      final StreamSubscription<QueryResult<Map<String, Object?>, void>> b =
          stream.listen((QueryResult<Map<String, Object?>, void> r) {
            second.add(r.data);
          }, onError: second.add);
      await pumpEventQueue();
      await a.cancel();
      await b.cancel();

      expect(first, isNotEmpty, reason: 'a second listen does not throw');
      expect(second, isNotEmpty);
    });

    test('subscribe() results arrive as compat results', () async {
      final FakeTransport transport = FakeTransport()
        ..respond(<String, Object?>{'n': 1})
        ..respond(<String, Object?>{'n': 2});
      final FirebaseDataConnect dc = FirebaseDataConnect.instanceFor(
        app: newTestApp(),
        connectorConfig: _config(),
        transportFactory: transport.create,
        logger: (_) {},
      );
      final QueryRef<Map<String, Object?>, void> ref = dc.query(
        'A',
        _decodeMap,
        emptySerializer,
        null,
      );
      final List<Object?> events = <Object?>[];
      final StreamSubscription<QueryResult<Map<String, Object?>, void>>
      subscription = ref.subscribe().listen(
        (QueryResult<Map<String, Object?>, void> r) => events.add(r.data),
        onError: events.add,
      );
      await pumpEventQueue();
      await ref.execute();
      await pumpEventQueue();
      await subscription.cancel();
      expect(events, <Object?>[
        <String, Object?>{'n': 1},
        <String, Object?>{'n': 2},
      ]);
    });
  });
}

void _optionalGroup() {
  group('Optional', () {
    late DynamicDeserializer<String> stringDeserializer;
    late DynamicSerializer<String> stringSerializer;

    setUp(() {
      stringDeserializer = (dynamic json) => json as String;
      stringSerializer = (dynamic value) => value;
    });

    test('constructor initializes with deserializer', () {
      final Optional<String> optional = Optional<String>(
        stringDeserializer,
        stringSerializer,
      );
      expect(optional.deserializer, equals(stringDeserializer));
      expect(optional.state, equals(OptionalState.unset));
      expect(optional.value, isNull);
    });

    test('constructor initializes with deserializer and serializer', () {
      final Optional<String> optional = Optional<String>.optional(
        stringDeserializer,
        stringSerializer,
      );
      expect(optional.deserializer, equals(stringDeserializer));
      expect(optional.serializer, equals(stringSerializer));
    });

    test('value setter updates value and sets state', () {
      final Optional<String> optional = Optional<String>(
        stringDeserializer,
        stringSerializer,
      )..value = 'Test';
      expect(optional.value, equals('Test'));
      expect(optional.state, equals(OptionalState.set));
    });

    test('fromJson correctly deserializes and sets value', () {
      final Optional<String> optional = Optional<String>(
        stringDeserializer,
        stringSerializer,
      )..fromJson('Test');
      expect(optional.value, equals('Test'));
      expect(optional.state, equals(OptionalState.set));
    });

    test('toJson correctly serializes the value', () {
      final Optional<String> optional = Optional<String>.optional(
        stringDeserializer,
        stringSerializer,
      )..value = 'Test';
      expect(optional.toJson(), equals('Test'));
    });

    test('toJson returns empty string when value is null', () {
      // FlutterFire's name; a value set to null gives null.
      final Optional<String> optional = Optional<String>.optional(
        stringDeserializer,
        stringSerializer,
      )..value = null;
      expect(optional.toJson(), equals(null));
    });

    test('toJson of an unset optional is the empty string', () {
      expect(
        Optional<String>(stringDeserializer, stringSerializer).toJson(),
        '',
      );
    });

    test('nativeToJson correctly serializes primitive types', () {
      expect(nativeToJson(42), equals(42));
      expect(nativeToJson(true), equals(true));
      expect(nativeToJson('Test'), equals('Test'));
    });

    test('nativeFromJson correctly deserializes primitive types', () {
      expect(nativeFromJson<String>('42'), equals('42'));
      expect(nativeFromJson<int>(42), equals(42));
      expect(nativeFromJson<bool>(true), equals(true));
      expect(nativeFromJson<String>('Test'), equals('Test'));
      expect(nativeFromJson<int>('42000000000000'), equals(42000000000000));
    });

    test(
      'nativeFromJson throws UnsupportedError for bigint’s too big for int',
      () {
        expect(
          () => nativeFromJson<int>('42000000000000000000'),
          throwsA(
            isA<UnsupportedError>().having(
              (UnsupportedError e) => e.toString(),
              'toString()',
              isNot(contains('42000000000000000000')),
            ),
          ),
          reason: 'the value came from the server and stays out of the message',
        );
      },
      skip: _bigIntDiffers ? 'BigInt.isValidInt differs in JavaScript' : null,
    );

    test('nativeToJson correctly serializes null primitive types', () {
      final Optional<dynamic> intValue = Optional<dynamic>(
        nativeFromJson,
        nativeToJson,
      )..value = null;
      expect(intValue.toJson(), equals(null));
      final Optional<dynamic> floatValue = Optional<dynamic>(
        nativeFromJson,
        nativeToJson,
      )..value = null;
      expect(floatValue.toJson(), equals(null));
    });

    // Since protobuf doesn't distinguish between int and double, we need to do the parsing
    // ourselves.
    test(
      'nativeFromJson correctly matches int to int and double to double',
      () {
        const double expectedDouble = 42;
        const int expectedInt = 42;
        expect(nativeFromJson<double>(42), equals(expectedDouble));
        expect(nativeFromJson<int>(expectedDouble), equals(expectedInt));
      },
    );

    test('nativeFromJson correctly deserializes DateTime strings', () {
      expect(
        nativeFromJson<DateTime>('2024-01-01'),
        equals(DateTime.parse('2024-01-01')),
      );
    });

    test('nativeToJson throws UnimplementedError for unsupported types', () {
      expect(() => nativeToJson(Object()), throwsUnimplementedError);
    });

    test('nativeFromJson throws UnimplementedError for unsupported types', () {
      expect(() => nativeFromJson<Object>('abc'), throwsUnimplementedError);
    });
  });
}

void _timestampGroup() {
  group('Timestamp', () {
    test('constructor initializes with correct nanoseconds and seconds', () {
      final Timestamp timestamp = Timestamp(500, 864000);
      expect(timestamp.nanoseconds, 500);
      expect(timestamp.seconds, 864000);
    });

    test('fromJson throws exception for invalid date format', () {
      expect(() => Timestamp.fromJson('invalid-date'), throwsException);
    });

    test(
      'fromJson correctly parses date with nanoseconds and UTC (Z) format',
      () {
        final Timestamp timestamp = Timestamp.fromJson(
          '1970-01-11T00:00:00.123456789Z',
        );
        expect(timestamp.seconds, 864000);
        expect(timestamp.nanoseconds, 123456789);
      },
    );

    test('fromJson correctly parses date without nanoseconds', () {
      final Timestamp timestamp = Timestamp.fromJson('1970-01-11T00:00:00Z');
      expect(timestamp.seconds, 864000);
      expect(timestamp.nanoseconds, 0);
    });

    test('fromJson correctly handles timezones with positive offset', () {
      final Timestamp timestamp = Timestamp.fromJson(
        '1970-01-11T00:00:00+02:00',
      );
      expect(timestamp.seconds, 864000 - (2 * 3600));
    });

    test('fromJson correctly handles timezones with negative offset', () {
      final Timestamp timestamp = Timestamp.fromJson(
        '1970-01-11T00:00:00-05:00',
      );
      expect(timestamp.seconds, 864000 + (5 * 3600));
    });

    test('toJson correctly serializes to ISO8601 string with nanoseconds', () {
      expect(
        Timestamp(123456789, 864000).toJson(),
        '1970-01-11T00:00:00.123456789Z',
      );
    });

    test(
      'toJson correctly serializes to ISO8601 string without nanoseconds',
      () {
        expect(Timestamp(0, 864000).toJson(), '1970-01-11T00:00:00.000Z');
      },
    );

    test('toDateTime correctly converts to DateTime object', () {
      expect(Timestamp(0, 864000).toDateTime(), DateTime.utc(1970, 1, 11));
    });
  });

  group('Timestamp departure from FlutterFire (lead ruling 2)', () {
    test('toJson pads the fraction on the left: 12 ms is .012', () {
      expect(
        Timestamp(12000000, 864000).toJson(),
        '1970-01-11T00:00:00.012000000Z',
      );
      expect(Timestamp(5, 864000).toJson(), '1970-01-11T00:00:00.000000005Z');
    });

    test('12 ms survives fromJson and toJson', () {
      final Timestamp timestamp = Timestamp.fromJson(
        '2024-03-04T05:06:07.012Z',
      );
      expect(timestamp.nanoseconds, 12000000);
      expect(timestamp.toJson(), '2024-03-04T05:06:07.012000000Z');
      expect(timestamp.toDateTime(), DateTime.utc(2024, 3, 4, 5, 6, 7, 12));
    });

    test('fromJson floors the seconds of a time before the epoch', () {
      final Timestamp half = Timestamp.fromJson('1969-12-31T23:59:59.500Z');
      expect(half.seconds, -1);
      expect(half.nanoseconds, 500000000);
      expect(half.toJson(), '1969-12-31T23:59:59.500000000Z');

      final Timestamp oneDigit = Timestamp.fromJson('1969-12-31T23:59:59.5Z');
      expect(oneDigit.seconds, -1);
      expect(oneDigit.nanoseconds, 500000000);
      expect(oneDigit.toJson(), '1969-12-31T23:59:59.500000000Z');

      final Timestamp whole = Timestamp.fromJson('1969-12-31T23:59:59Z');
      expect(whole.seconds, -1);
      expect(whole.nanoseconds, 0);

      final Timestamp earlier = Timestamp.fromJson('1969-12-31T23:59:58.001Z');
      expect(earlier.seconds, -2);
      expect(earlier.nanoseconds, 1000000);
      expect(earlier.toJson(), '1969-12-31T23:59:58.001000000Z');
    });

    test('a negative time survives toJson and fromJson', () {
      final Timestamp original = Timestamp(250000000, -86401);
      final Timestamp back = Timestamp.fromJson(original.toJson());
      expect(back.seconds, -86401);
      expect(back.nanoseconds, 250000000);
    });
  });
}

void _anyValueGroup() {
  group('AnyValue', () {
    test('constructor initializes number type', () {
      expect(AnyValue(1).value, equals(1));
    });

    test('constructor initializes string type', () {
      expect(AnyValue('abc').value, equals('abc'));
    });

    test('constructor serializes string type', () {
      expect(AnyValue('abc').toJson(), equals('abc'));
    });

    test('constructor serializes number type', () {
      expect(AnyValue(1).toJson(), equals(1));
      expect(AnyValue.fromJson(1).value, equals(1));
    });

    test('constructor serializes custom object type', () {
      expect(AnyValue(_MyObject()).toJson(), equals(_MyObject().toJson()));
    });

    // Not ported: FlutterFire catches every error of `toJson()` (C10).
    test('an object whose toJson throws is used as it is', () {
      final _ThrowingToJson value = _ThrowingToJson();
      expect(AnyValue(value).toJson(), same(value));
    });

    test('constructor serializes custom map type', () {
      final Map<String, dynamic> map = <String, dynamic>{'a': 1, 'b': 2.0};
      expect(AnyValue(map).toJson(), equals(map));
    });

    test('constructor serializes List of map', () {
      final List<Map<String, dynamic>> listOfMap = <Map<String, dynamic>>[
        <String, dynamic>{'a': 1, 'b': 2.0},
        <String, dynamic>{'c': 3, 'd': 4.0},
        <String, dynamic>{'e': 5, 'f': null},
      ];
      expect(AnyValue(listOfMap).toJson(), equals(listOfMap));
    });

    test('constructor serializes List of primitive type', () {
      final List<List<Object?>> cases = <List<Object?>>[
        <Object?>[1, 2, 3, 4, 5],
        <Object?>[1.0, 2.0, 3.0, 4.0, 5.0],
        <Object?>['a', 'b', 'c', 'd', 'e'],
        <Object?>[true, false, true, false],
        <Object?>[1, 2.0, null, 4],
      ];
      for (final List<Object?> list in cases) {
        expect(AnyValue(list).toJson(), equals(list));
      }
    });
  });
}
