/// What the cache tests share: a store they can look into, a transport that answers with the
/// identity of each request, and an Auth fake that gives each user a token of its own.
///
/// `package:firebase_data_connect_dart_sqlite` imports this file (and the suites next to it) by
/// relative path and runs the same tests on real SQLite files.
library;

import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/cache/memory_cache_store.dart';
import 'package:firebase_data_connect_dart/src/cache/query_cache.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import '../../support/fake_tokens.dart';
import '../../support/unsigned_jwt.dart';

/// The connector of the cache tests.
const ConnectorConfig cacheTestConnector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'svc',
  connector: 'conn',
);

/// A store whose partitions a test can list.
abstract class StoreHarness {
  /// A store over the data of this harness. Two calls give two views of the same data, as two
  /// runs of a program get of one directory.
  CacheStore store();

  /// The stored texts of every partition that exists (results, then entities), by a name that
  /// ends with `-<partitionNameOf(uid)>`.
  Map<String, List<String>> dump();

  /// Removes what the harness made.
  void dispose();
}

/// The harness of the memory store: one store object, which keeps the data of closed partitions.
final class MemoryHarness implements StoreHarness {
  final MemoryCacheStore _store = MemoryCacheStore();

  @override
  CacheStore store() => _store;

  @override
  Map<String, List<String>> dump() => <String, List<String>>{
    for (final MapEntry<String, List<String>> partition
        in _store.dump().entries)
      // <scope 64 hex>-<user 64 hex or none> to the 32 + 32 of a file name.
      _shortened(partition.key): partition.value,
  };

  static String _shortened(String name) {
    final int dash = name.indexOf('-');
    final String user = name.substring(dash + 1);
    return '${name.substring(0, 32)}-'
        '${user == 'none' ? user : user.substring(0, 32)}';
  }

  @override
  void dispose() {}
}

/// The end of a partition's name: `none`, or the first 32 hexadecimal digits of the SHA-256 of
/// [uid].
String partitionNameOf(String? uid) =>
    uid == null ? 'none' : cacheKeyOf(uid).substring(0, 32);

/// What the harness holds for [uid] (nobody when null): the `owner` of every stored result, or
/// null when the partition does not exist.
List<Object?>? ownersStoredFor(StoreHarness harness, String? uid) {
  List<Object?>? owners;
  final String suffix = '-${partitionNameOf(uid)}';
  harness.dump().forEach((String name, List<String> texts) {
    if (name.endsWith(suffix)) {
      (owners ??= <Object?>[]).addAll(<Object?>[
        for (final String text in texts)
          (jsonDecode(text) as Map<String, Object?>)['owner'],
      ]);
    }
  });
  return owners;
}

/// The token of [uid] in its [version]: a JWT that names the user, or with [opaque] a text that
/// names nobody to the client. The empty text for nobody.
String tokenOf(String? uid, {int version = 0, bool opaque = false}) {
  if (uid == null) {
    return '';
  }
  return opaque
      ? 'opaque.$uid.$version'
      : unsignedJwt(
          sub: uid,
          userId: uid,
          claims: <String, Object?>{'v': version},
        );
}

/// Whose [token] is, as the service of the tests reads it: the user of [tokenOf], or `nobody`.
String ownerOfToken(String? token) {
  if (token == null || token.isEmpty) {
    return 'nobody';
  }
  if (token.startsWith('opaque.')) {
    return token.split('.')[1];
  }
  final String payload = token.split('.')[1];
  final Object? claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(payload))),
  );
  return (claims! as Map<String, Object?>)['user_id']! as String;
}

/// An Auth provider that gives the token of whoever is signed in when it answers, a new one for
/// every forced refresh, and can hold its answers.
final class IdentityAuth extends AuthTokenProvider {
  /// A provider with [uid] signed in.
  IdentityAuth(this.uid, {this.opaque = false});

  /// Whether the tokens name nobody to the client (see [tokenOf]).
  final bool opaque;

  @override
  String? uid;

  /// While true, calls wait in [waiting] until [release].
  bool holding = false;

  /// When set, every call fails with it.
  Object? failure;

  /// The `forceRefresh` of every call, in order.
  final List<bool> calls = <bool>[];

  /// The calls that wait.
  final List<Completer<IdTokenResult>> waiting = <Completer<IdTokenResult>>[];
  final StreamController<AuthTokenChange> _changes =
      StreamController<AuthTokenChange>.broadcast(sync: true);
  int _version = 0;

  /// The token of the user of now.
  String get token => tokenOf(uid, version: _version, opaque: opaque);

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) {
    calls.add(forceRefresh);
    if (forceRefresh) {
      _version++;
    }
    final Object? failure = this.failure;
    if (failure != null) {
      return Future<IdTokenResult>.error(failure);
    }
    if (holding) {
      final Completer<IdTokenResult> completer = Completer<IdTokenResult>();
      waiting.add(completer);
      return completer.future;
    }
    return Future<IdTokenResult>.value(IdTokenResult(token));
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged => _changes.stream;

  /// Answers every waiting call with the token of the user of now, and stops holding.
  void release() {
    holding = false;
    for (final Completer<IdTokenResult> completer in waiting) {
      if (!completer.isCompleted) {
        completer.complete(IdTokenResult(token));
      }
    }
  }

  /// Signs [uid] in (or out, when null) and announces it, or not with [announce] false.
  void become(String? uid, {bool announce = true}) {
    this.uid = uid;
    if (announce) {
      _changes.add(AuthTokenChange(token));
    }
  }

  /// Announces a new token of the same user.
  void refreshToken() {
    _version++;
    _changes.add(AuthTokenChange(token));
  }
}

/// A transport that answers every request with `owner` (whose Auth token it carried, or
/// `nobody`) and `n` (the number of the request).
final class OwnerTransport implements OperationTransport {
  /// The owner of every request, in order.
  final List<String> owners = <String>[];

  /// The numbers of the requests that wait for [release] before they answer.
  final Set<int> hold = <int>{};

  /// The numbers of the requests that are answered `unauthenticated`.
  final Set<int> refuse = <int>{};

  /// The numbers of the requests that are answered with a GraphQL error next to their data.
  final Set<int> graphqlErrors = <int>{};

  /// Called with the number of a request as it is sent, before anything else.
  void Function(int number)? onSend;

  /// Extra fields of every answer.
  Map<String, Object?> extra = const <String, Object?>{};

  final Map<int, Completer<void>> _gates = <int, Completer<void>>{};

  /// How many requests were sent.
  int get count => owners.length;

  /// Lets request [number] answer; does nothing when it does not wait.
  void release(int number) {
    hold.remove(number);
    final Completer<void>? gate = _gates[number];
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
  }

  /// A `transportFactory`.
  OperationTransport create(TransportConfig config) => this;

  @override
  Uri tokenUrl(OperationKind kind) =>
      Uri.parse('https://firebasedataconnect.googleapis.com:443');

  @override
  Future<WireResult> execute(
    OperationKind kind,
    String operationName,
    Map<String, Object?>? variables,
    RequestTokens tokens, {
    required Duration timeout,
  }) async {
    final int number = owners.length;
    // Reserve the number before the hook, which may send nothing itself.
    owners.add('?');
    onSend?.call(number);
    String? authToken;
    tokens
        .takeHeaders(tokenUrl(kind), auth: AuthHeaderStyle.firebaseAuthToken)
        .forEach((String name, String value) {
          if (name.toLowerCase() == 'x-firebase-auth-token') {
            authToken = value;
          }
        });
    final String owner = ownerOfToken(authToken);
    owners[number] = owner;
    if (hold.contains(number)) {
      await (_gates[number] = Completer<void>()).future;
    }
    if (refuse.contains(number)) {
      return const WireFailure(RpcStatus.unauthenticated);
    }
    return WireResponse(
      data: <String, Object?>{'owner': owner, 'n': number, ...extra},
      errors: graphqlErrors.contains(number)
          ? <GraphqlError>[
              GraphqlError(
                message: 'refused',
                path: const <GraphqlPathSegment>[],
                locations: const <SourceLocation>[],
              ),
            ]
          : const <GraphqlError>[],
    );
  }

  @override
  Future<void> close() async {
    // One transport serves the instances of a test one after another: closing lets what waits
    // answer and keeps it usable.
    for (final Completer<void> gate in _gates.values) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }
}

/// An instance on [app] with a cache in [store], over [transport].
DataConnect cachedClient(
  FirebaseApp app,
  OperationTransport transport,
  CacheStore? store, {
  Duration maxAge = const Duration(hours: 1),
  int? maxSizeBytes,
  ConnectorConfig connector = cacheTestConnector,
  String? emulatorHost,
  bool emulatorSecure = false,
  List<String>? logs,
  Duration Function()? elapsed,
  DateTime Function()? now,
  Duration requestTimeout = const Duration(seconds: 60),
}) => DataConnect.test(
  app,
  requestTimeout: requestTimeout,
  connector: connector,
  emulatorHost: emulatorHost,
  emulatorSecure: emulatorSecure,
  cache: CacheSettings(
    maxAge: maxAge,
    maxSizeBytes: maxSizeBytes,
    store: store,
  ),
  logger: logs == null ? (String _) {} : logs.add,
  elapsed: elapsed,
  now: now,
  transportFactory: (TransportConfig _) => transport,
);

/// The query the cache tests run on [dc], optionally with [variables].
QueryRef<Map<String, Object?>, Map<String, Object?>> ownerQuery(
  DataConnect dc, {
  String name = 'Owner',
  Map<String, Object?>? variables,
}) => dc.query<Map<String, Object?>, Map<String, Object?>>(
  name,
  decode: (Map<String, Object?> data) => data,
  variables: variables,
);

/// The cached result of [ownerQuery] for the caller of now, or null for `cache-miss`.
Future<QueryResult<Map<String, Object?>, Map<String, Object?>>?> cachedOrNull(
  DataConnect dc, {
  String name = 'Owner',
  Map<String, Object?>? variables,
}) async {
  try {
    return await ownerQuery(
      dc,
      name: name,
      variables: variables,
    ).execute(fetchPolicy: FetchPolicy.cacheOnly);
  } on DataConnectException catch (error) {
    if (error.errorCode == DataConnectExceptionCode.cacheMiss) {
      return null;
    }
    rethrow;
  }
}

/// Lets everything that is ready run: microtasks and zero timers, a few rounds.
Future<void> settle() async {
  for (int i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Matches a [DataConnectException] with [code].
Matcher throwsDataConnect(DataConnectExceptionCode code) => throwsA(
  isA<DataConnectException>().having(
    (DataConnectException e) => e.errorCode,
    'errorCode',
    code,
  ),
);

/// A new app with [auth] as its Auth provider, when given.
FirebaseApp appWith(AuthTokenProvider? auth) {
  final FirebaseApp app = newTestApp();
  if (auth != null) {
    app.authProvider = auth;
  }
  return app;
}
