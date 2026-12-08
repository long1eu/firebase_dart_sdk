// The identity rules of the cache over a real `package:grpc` server on the loopback: the server
// answers with the Auth token of each call, so a cached result names the credentials that
// fetched it. The model is test/grpc_there_and_back_test.dart.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:grpc/grpc.dart';
import 'package:test/test.dart';

import '../support/fake_tokens.dart';
import 'support/cache_harness.dart';

/// `ConnectorService` that answers a query with `owner`: the owner of the Auth token of the
/// call, or `nobody`.
final class _OwnerService extends Service {
  _OwnerService() {
    $addMethod(
      ServiceMethod<List<int>, List<int>>(
        'ExecuteQuery',
        (ServiceCall call, Future<List<int>> request) async {
          await request;
          return pb.ExecuteQueryResponse(
            data: await _answer(call),
          ).writeToBuffer();
        },
        false,
        false,
        (List<int> bytes) => bytes,
        (List<int> bytes) => bytes,
      ),
    );
  }

  /// The owner of every call, in order.
  final List<String> owners = <String>[];

  /// When set, a call answers only once it completes.
  Completer<void>? gate;

  @override
  String get $name => 'google.firebase.dataconnect.v1.ConnectorService';

  Future<pb.Struct> _answer(ServiceCall call) async {
    final Map<String, String> metadata =
        call.clientMetadata ?? <String, String>{};
    final String owner = ownerOfToken(metadata['x-firebase-auth-token']);
    owners.add(owner);
    await gate?.future;
    return pb.Struct(
      fields: <MapEntry<String, pb.Value>>[
        MapEntry<String, pb.Value>('owner', pb.Value(stringValue: owner)),
      ],
    );
  }
}

Future<void> _until(bool Function() condition) async {
  while (!condition()) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Server server;
  late _OwnerService service;
  late FirebaseApp app;
  late IdentityAuth auth;
  late DataConnect dc;

  void connect(String? uid) {
    auth = IdentityAuth(uid);
    app = appWith(auth);
    app.appCheckProvider = FakeAppCheckProvider();
    dc = DataConnect.emulator(
      app,
      connector: cacheTestConnector,
      host: '127.0.0.1',
      port: server.port!,
      requestTimeout: const Duration(seconds: 30),
      cache: const CacheSettings(maxAge: Duration(hours: 1)),
      // The clear-text warning of the emulator is not under test.
      logger: (String _) {},
    );
  }

  Future<String?> cachedOwner() async =>
      (await cachedOrNull(dc))?.data['owner'] as String?;

  setUp(() async {
    service = _OwnerService();
    server = Server.create(services: <Service>[service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
  });

  tearDown(() async {
    await dc.close();
    await server.shutdown();
  });

  test('a fresh result is answered from the cache: the server sees one '
      'call for two executes', () async {
    connect('A');
    final QueryResult<Map<String, Object?>, Map<String, Object?>> first =
        await ownerQuery(dc).execute();
    final QueryResult<Map<String, Object?>, Map<String, Object?>> second =
        await ownerQuery(dc).execute();
    expect(first.source, DataSource.server);
    expect(second.source, DataSource.cache);
    expect(second.data, <String, Object?>{'owner': 'A'});
    expect(service.owners, <String>['A']);
  });

  test('what A fetched is not read by B, by nobody, or by A after the '
      'sign-out', () async {
    connect('A');
    await ownerQuery(dc).execute();
    expect(await cachedOwner(), 'A');
    auth.become('B');
    expect(await cachedOwner(), isNull);
    expect((await ownerQuery(dc).execute()).data, <String, Object?>{
      'owner': 'B',
    });
    auth.become(null);
    expect(await cachedOwner(), isNull);
    expect((await ownerQuery(dc).execute()).data, <String, Object?>{
      'owner': 'nobody',
    });
    auth.become('A');
    expect(await cachedOwner(), isNull);
    expect(service.owners, <String>['A', 'B', 'nobody']);
  });

  test('an answer that arrives after its user signed out is returned to the '
      'caller and cached for nobody', () async {
    connect('A');
    service.gate = Completer<void>();
    final Future<QueryResult<Map<String, Object?>, Map<String, Object?>>>
    inFlight = ownerQuery(dc).execute();
    await _until(() => service.owners.length == 1);
    auth.become(null);
    service.gate!.complete();
    service.gate = null;
    expect((await inFlight).data, <String, Object?>{'owner': 'A'});
    expect(await cachedOwner(), isNull);
    auth.become('A');
    expect(await cachedOwner(), isNull);
    auth.become('B');
    expect(await cachedOwner(), isNull);
  });

  test('a switch to another user and back while the call is at the server: '
      'the answer is not cached', () async {
    connect('A');
    service.gate = Completer<void>();
    final Future<QueryResult<Map<String, Object?>, Map<String, Object?>>>
    inFlight = ownerQuery(dc).execute();
    await _until(() => service.owners.length == 1);
    auth
      ..become('B')
      ..become('A');
    service.gate!.complete();
    service.gate = null;
    expect((await inFlight).data, <String, Object?>{'owner': 'A'});
    expect(await cachedOwner(), isNull);
  });

  test('a sign-in and a sign-out inside one token wait of a call made with '
      'nobody: the server gets no Auth token, and nothing of a user is '
      'cached', () async {
    connect(null);
    auth.holding = true;
    final Future<QueryResult<Map<String, Object?>, Map<String, Object?>>>
    result = ownerQuery(dc).execute(fetchPolicy: FetchPolicy.serverOnly);
    await pumpEventQueue();
    expect(auth.waiting, isNotEmpty);
    // A signs in, the provider answers with the token of A, and A signs out again.
    auth
      ..become('A')
      ..release()
      ..become(null);
    expect((await result).data, <String, Object?>{'owner': 'nobody'});
    expect(service.owners, <String>['nobody']);
    final String? cached = await cachedOwner();
    expect(cached, anyOf(isNull, 'nobody'));
  });

  test('a caller without a user that holds a token is not answered with '
      'what a caller without a token cached', () async {
    connect(null);
    await ownerQuery(dc).execute();
    expect(await cachedOwner(), 'nobody');
    // The same provider now gives a token and still no user id.
    final FakeAuthProvider account = FakeAuthProvider('opaque.account.0');
    installAuth(app, account);
    expect(await cachedOwner(), isNull);
    expect(
      (await ownerQuery(dc).execute(fetchPolicy: FetchPolicy.serverOnly)).data,
      <String, Object?>{'owner': 'account'},
    );
    expect(await cachedOwner(), isNull);
    // Back to a provider without a token: the result of nobody is still there, and it is not
    // the account's.
    app.authProvider = IdentityAuth(null);
    expect(await cachedOwner(), 'nobody');
  });
}
