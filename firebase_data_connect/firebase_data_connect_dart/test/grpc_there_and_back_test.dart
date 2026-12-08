// The rule of test/there_and_back_test.dart over a real `package:grpc` server: what the server
// receives in the metadata of the call, and what the streams get of its answer.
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

import 'support/fake_tokens.dart';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'items',
  connector: 'default',
);

/// `ConnectorService` that records the token metadata of every call and answers
/// `{"owner": <the Auth token it got, or "nobody">}`, at once or when the test lets it.
final class _RecordingService extends Service {
  _RecordingService() {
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
    $addMethod(
      ServiceMethod<List<int>, List<int>>(
        'ExecuteMutation',
        (ServiceCall call, Future<List<int>> request) async {
          await request;
          return pb.ExecuteMutationResponse(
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

  /// The `x-firebase-auth-token` of every call, null when absent, in order.
  final List<String?> authTokens = <String?>[];

  /// The `x-firebase-appcheck` of every call, null when absent, in order.
  final List<String?> appCheckTokens = <String?>[];

  /// When set, a call answers only once it completes.
  Completer<void>? gate;

  @override
  String get $name => 'google.firebase.dataconnect.v1.ConnectorService';

  Future<pb.Struct> _answer(ServiceCall call) async {
    final Map<String, String> metadata =
        call.clientMetadata ?? <String, String>{};
    final String? authToken = metadata['x-firebase-auth-token'];
    authTokens.add(authToken);
    appCheckTokens.add(metadata['x-firebase-appcheck']);
    await gate?.future;
    return pb.Struct(
      fields: <MapEntry<String, pb.Value>>[
        MapEntry<String, pb.Value>(
          'owner',
          pb.Value(stringValue: authToken ?? 'nobody'),
        ),
      ],
    );
  }
}

/// Waits until [condition] holds; the test's own timeout ends a wait that never does.
Future<void> _until(bool Function() condition) async {
  while (!condition()) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Server server;
  late _RecordingService service;
  late FirebaseApp app;
  late FakeAuthProvider auth;
  late FakeAppCheckProvider appCheck;
  late DataConnect dc;

  /// A fresh app whose Auth provider gives [token] for the user [uid], and an instance on the
  /// server.
  void connect(String token, String? uid) {
    app = newTestApp();
    auth = FakeAuthProvider(token, uid);
    installAuth(app, auth);
    appCheck = FakeAppCheckProvider();
    app.appCheckProvider = appCheck;
    dc = DataConnect.emulator(
      app,
      connector: _connector,
      host: '127.0.0.1',
      port: server.port!,
      requestTimeout: const Duration(seconds: 30),
      // The clear-text warning of the emulator is not under test.
      logger: (String _) {},
    );
  }

  setUp(() async {
    service = _RecordingService();
    server = Server.create(services: <Service>[service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
  });

  tearDown(() async {
    await dc.close();
    await server.shutdown();
  });

  test('a sign-in and a sign-out inside one token wait: the server gets no '
      'Auth token, and the streams get nothing of the answer', () async {
    connect('', null);
    auth.holdCalls();
    appCheck.holdCalls();
    final QueryRef<Map<String, Object?>, void> ref = dc
        .query<Map<String, Object?>, void>(
          'ListItems',
          decode: (Map<String, Object?> data) => data,
        );
    final List<Object?> events = <Object?>[];
    final StreamSubscription<Object?> subscription = ref.subscribe().listen(
      (QueryResult<Map<String, Object?>, void> result) =>
          events.add(result.data),
      onError: events.add,
    );
    addTearDown(subscription.cancel);
    final Future<QueryResult<Map<String, Object?>, void>> result = ref
        .execute();
    await pumpEventQueue();
    expect(auth.waiting, hasLength(1));

    // user-a signs in and the provider answers with user-a's token; user-a signs out again
    // before App Check answers.
    auth.changeUser('user-a', 'token-a');
    auth.waiting.single.complete(IdTokenResult('token-a'));
    await pumpEventQueue();
    auth.changeUser(null, '');
    appCheck.waiting.single.complete(
      const AppCheckTokenResult(fakeAppCheckToken),
    );

    expect((await result).data, <String, Object?>{'owner': 'nobody'});
    expect(service.authTokens, <String?>[null]);
    expect(service.appCheckTokens, <String?>[fakeAppCheckToken]);
    await pumpEventQueue();
    expect(events, isEmpty);
  });

  test('a switch to another user and back inside one token wait: the server '
      'gets the token of the caller only', () async {
    connect('token-a', 'user-a');
    auth.holdCalls();
    appCheck.holdCalls();
    final Future<Map<String, Object?>> result = dc.executeMutation(
      'UpdateProfile',
    );
    await pumpEventQueue();
    expect(auth.waiting, hasLength(1));

    auth.changeUser('user-b', 'token-b');
    auth.waiting.single.complete(IdTokenResult('token-b'));
    await pumpEventQueue();
    auth
      ..changeUser('user-a', 'token-a')
      ..giveToken('token-a');
    appCheck
      ..giveToken(fakeAppCheckToken)
      ..waiting.single.complete(const AppCheckTokenResult(fakeAppCheckToken));

    expect(await result, <String, Object?>{'owner': 'token-a'});
    expect(service.authTokens, <String?>['token-a']);
  });

  test('a switch to another user and back while the call is at the server: '
      'its answer reaches the caller, not the streams', () async {
    connect('token-a', 'user-a');
    service.gate = Completer<void>();
    final QueryRef<Map<String, Object?>, void> ref = dc
        .query<Map<String, Object?>, void>(
          'ListItems',
          decode: (Map<String, Object?> data) => data,
        );
    final List<Object?> events = <Object?>[];
    final StreamSubscription<Object?> subscription = ref.subscribe().listen(
      (QueryResult<Map<String, Object?>, void> result) =>
          events.add(result.data),
      onError: events.add,
    );
    addTearDown(subscription.cancel);
    final Future<QueryResult<Map<String, Object?>, void>> result = ref
        .execute();
    await _until(() => service.authTokens.isNotEmpty);

    auth
      ..changeUser('user-b', 'token-b')
      ..changeUser('user-a', 'token-a');
    service.gate!.complete();

    expect((await result).data, <String, Object?>{'owner': 'token-a'});
    expect(service.authTokens, <String?>['token-a']);
    await pumpEventQueue();
    expect(events, isEmpty);
  });
}
