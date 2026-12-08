// Generated Data Connect code, as the generator wrote it, compiled and run against this package.
//
// The three samples are the fixtures of firebase_data_connect_dart (see its fixtures/README.md),
// imported from where they are, byte for byte: `plain` and `cache` (firebase-tools 15.18.0, with
// and without `clientCache`) and `ffgen` (FlutterFire's own example at 6a80b1b). Their
// `package:firebase_data_connect/firebase_data_connect.dart` is this package, and
// `package:flutter/foundation.dart` is Flutter's: this file does not compile when the generated
// code needs a name or a signature this package lacks.
//
// Then the generated connector runs: `instance` maps the FlutterFire default app to a
// `firebase_app_dart` app, and a query and a mutation go over gRPC to a fake Data Connect service
// on 127.0.0.1 (`useDataConnectEmulator`), with the tokens of the providers that
// `FirebaseDataConnectDart.use` configured.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_data_connect/firebase_data_connect.dart';
import 'package:firebase_data_connect/firebase_data_connect_dart_setup.dart';
// The request and response messages of the fake service.
// ignore: implementation_imports
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
// ignore: implementation_imports
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';

import '../../firebase_data_connect_dart/fixtures/generated/cache/probe_connector.dart'
    as cache;
import '../../firebase_data_connect_dart/fixtures/generated/ffgen/movies.dart'
    as ffgen;
import '../../firebase_data_connect_dart/fixtures/generated/plain/probe_connector.dart'
    as plain;

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'fake-dc-override-key',
  appId: '1:1234567890:web:dcoverride',
  messagingSenderId: '1234567890',
  projectId: 'demo-dc-override',
);

/// Not real tokens.
const String _authToken = 'FAKE-OVERRIDE-AUTH-TOKEN';
const String _appCheckToken = 'FAKE-OVERRIDE-APPCHECK-TOKEN';

void main() {
  late Server server;
  late _ConnectorService service;
  final List<FirebaseApp> tokenApps = <FirebaseApp>[];
  final List<FirebaseApp> appCheckApps = <FirebaseApp>[];

  setUpAll(() async {
    FirebaseDataConnectDart.use(
      useDartCore: true,
      tokenProviderFor: (FirebaseApp app) {
        tokenApps.add(app);
        return _FakeAuth();
      },
      appCheckProviderFor: (FirebaseApp app) {
        appCheckApps.add(app);
        return _FakeAppCheck();
      },
    );
    await Firebase.initializeApp(options: _options);
    service = _ConnectorService();
    server = Server.create(services: <Service>[service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    plain.ProbeConnectorConnector.instance.dataConnect.useDataConnectEmulator(
      '127.0.0.1',
      server.port!,
    );
  });

  tearDownAll(() async {
    await server.shutdown();
  });

  test(
    'the generated connector gets this package\'s FirebaseDataConnect on the mapped app',
    () {
      final FirebaseDataConnect dataConnect =
          plain.ProbeConnectorConnector.instance.dataConnect;
      expect(dataConnect.app, isA<dart_app.FirebaseApp>());
      expect(dataConnect.app.name, defaultFirebaseAppName);
      expect(dataConnect.app.options.projectId, 'demo-dc-override');
      expect(dataConnect.app.options.appId, _options.appId);
      expect(
        dataConnect.connectorConfig.toJson(),
        plain.ProbeConnectorConnector.connectorConfig.toJson(),
      );
      // FlutterFire caches per app and connector: every `instance` is the same client, also that of
      // the code generated with clientCache (whose cache settings are then ignored).
      expect(
        plain.ProbeConnectorConnector.instance.dataConnect,
        same(dataConnect),
      );
      expect(
        cache.ProbeConnectorConnector.instance.dataConnect,
        same(dataConnect),
      );
      // The providers were asked once, with the FlutterFire app.
      expect(tokenApps, <FirebaseApp>[Firebase.app()]);
      expect(appCheckApps, <FirebaseApp>[Firebase.app()]);
    },
  );

  test('another connector is another client on the same app', () {
    final FirebaseDataConnect movies =
        ffgen.MoviesConnector.instance.dataConnect;
    final FirebaseDataConnect probe =
        plain.ProbeConnectorConnector.instance.dataConnect;
    expect(movies, isNot(same(probe)));
    expect(movies.app, same(probe.app));
    expect(tokenApps, hasLength(1));
  });

  test('a generated query runs over gRPC with the mapped tokens', () async {
    final QueryResult<plain.ListOwnersData, void> result = await plain
        .ProbeConnectorConnector
        .instance
        .listOwners()
        .execute();
    expect(result.data.owners.single.id, 'owner-1');
    expect(result.data.owners.single.name, 'Ann');
    final _Call call = service.calls.last;
    expect(call.method, 'ExecuteQuery');
    expect(call.operationName, 'ListOwners');
    expect(
      call.connector,
      'projects/demo-dc-override/locations/us-central1/services/probe-service/'
      'connectors/probe-connector',
    );
    expect(call.metadata['x-firebase-auth-token'], _authToken);
    expect(call.metadata['x-firebase-appcheck'], _appCheckToken);
    expect(call.metadata['x-firebase-gmpid'], _options.appId);
  });

  test(
    'a generated mutation runs and its variables reach the service',
    () async {
      final OperationResult<plain.CreateOwnerData, plain.CreateOwnerVariables>
      result = await plain.ProbeConnectorConnector.instance
          .createOwner(name: 'Bea')
          .execute();
      expect(result.data.owner_insert.id, 'owner-2');
      final _Call call = service.calls.last;
      expect(call.method, 'ExecuteMutation');
      expect(call.operationName, 'CreateOwner');
      expect(call.variables, <String, Object?>{'name': 'Bea'});
    },
  );

  test(
    'the code generated with clientCache runs with a fetch policy',
    () async {
      final QueryResult<cache.ListOwnersData, void> result = await cache
          .ProbeConnectorConnector
          .instance
          .listOwners()
          .execute(fetchPolicy: QueryFetchPolicy.serverOnly);
      expect(result.data.owners.single.name, 'Ann');
      expect(result.source, DataSource.server);
    },
  );

  test('a GraphQL error is FlutterFire\'s DataConnectOperationError', () async {
    service.failNext = true;
    await expectLater(
      plain.ProbeConnectorConnector.instance.listOwners().execute(),
      throwsA(isA<DataConnectOperationError<plain.ListOwnersData>>()),
    );
  });
}

/// One call the fake service got.
final class _Call {
  _Call(
    this.method,
    this.connector,
    this.operationName,
    this.variables,
    this.metadata,
  );

  final String method;
  final String connector;
  final String operationName;
  final Map<String, Object?> variables;
  final Map<String, String> metadata;
}

/// `google.firebase.dataconnect.v1.ConnectorService`: `ListOwners` answers one owner,
/// `CreateOwner` the id `owner-2`; after [failNext], the next call answers a GraphQL error and no
/// data.
final class _ConnectorService extends Service {
  _ConnectorService() {
    $addMethod(
      ServiceMethod<pb.ExecuteQueryRequest, pb.ExecuteQueryResponse>(
        'ExecuteQuery',
        (ServiceCall call, Future<pb.ExecuteQueryRequest> request) async {
          final pb.ExecuteQueryRequest r = await request;
          _record(call, 'ExecuteQuery', r.name, r.operationName, r.variables);
          if (_takeFailure()) {
            return pb.ExecuteQueryResponse(errors: <pb.GraphqlError>[_error]);
          }
          return pb.ExecuteQueryResponse(
            data: _struct(<String, Object?>{
              'owners': <Object?>[
                <String, Object?>{
                  'id': 'owner-1',
                  'name': 'Ann',
                  'everythings_on_owner': <Object?>[],
                },
              ],
            }),
          );
        },
        false,
        false,
        pb.ExecuteQueryRequest.fromBuffer,
        (pb.ExecuteQueryResponse response) => response.writeToBuffer(),
      ),
    );
    $addMethod(
      ServiceMethod<pb.ExecuteMutationRequest, pb.ExecuteMutationResponse>(
        'ExecuteMutation',
        (ServiceCall call, Future<pb.ExecuteMutationRequest> request) async {
          final pb.ExecuteMutationRequest r = await request;
          _record(
            call,
            'ExecuteMutation',
            r.name,
            r.operationName,
            r.variables,
          );
          return pb.ExecuteMutationResponse(
            data: _struct(<String, Object?>{
              'owner_insert': <String, Object?>{'id': 'owner-2'},
            }),
          );
        },
        false,
        false,
        pb.ExecuteMutationRequest.fromBuffer,
        (pb.ExecuteMutationResponse response) => response.writeToBuffer(),
      ),
    );
  }

  @override
  String get $name => 'google.firebase.dataconnect.v1.ConnectorService';

  final List<_Call> calls = <_Call>[];

  bool failNext = false;

  static final pb.GraphqlError _error = pb.GraphqlError(
    message: 'no owners for you',
  );

  bool _takeFailure() {
    final bool fail = failNext;
    failNext = false;
    return fail;
  }

  void _record(
    ServiceCall call,
    String method,
    String connector,
    String operationName,
    pb.Struct variables,
  ) {
    calls.add(
      _Call(
        method,
        connector,
        operationName,
        _plain(pb.Value(structValue: variables)) as Map<String, Object?>,
        Map<String, String>.of(call.clientMetadata ?? <String, String>{}),
      ),
    );
  }
}

pb.Struct _struct(Map<String, Object?> map) => pb.Struct(
  fields: <MapEntry<String, pb.Value>>[
    for (final MapEntry<String, Object?> entry in map.entries)
      MapEntry<String, pb.Value>(entry.key, _value(entry.value)),
  ],
);

pb.Value _value(Object? value) => switch (value) {
  null => pb.Value(nullValue: pb.NullValue.NULL_VALUE),
  final bool b => pb.Value(boolValue: b),
  final num n => pb.Value(numberValue: n.toDouble()),
  final String s => pb.Value(stringValue: s),
  final List<Object?> l => pb.Value(
    listValue: pb.ListValue(
      values: <pb.Value>[for (final Object? e in l) _value(e)],
    ),
  ),
  final Map<String, Object?> m => pb.Value(structValue: _struct(m)),
  _ => throw ArgumentError.value(value),
};

Object? _plain(pb.Value value) {
  if (value.hasStructValue()) {
    return <String, Object?>{
      for (final MapEntry<String, pb.Value> entry
          in value.structValue.fields.entries)
        entry.key: _plain(entry.value),
    };
  }
  if (value.hasListValue()) {
    return <Object?>[
      for (final pb.Value e in value.listValue.values) _plain(e),
    ];
  }
  if (value.hasStringValue()) {
    return value.stringValue;
  }
  if (value.hasNumberValue()) {
    return value.numberValue;
  }
  if (value.hasBoolValue()) {
    return value.boolValue;
  }
  return null;
}

final class _FakeAuth extends dart_app.AuthTokenProvider {
  @override
  Future<dart_app.IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.IdTokenResult(_authToken);

  @override
  String? get uid => 'user-1';

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

final class _FakeAppCheck extends dart_app.AppCheckTokenProvider {
  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => const dart_app.AppCheckTokenResult(_appCheckToken);

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}
