/// The rules that keep the cached results of one user from another, as one suite for every
/// store: the memory store here, real SQLite files in
/// `package:firebase_data_connect_dart_sqlite`.
///
/// The service of these tests answers every request with the owner of the Auth token it got, so
/// a result names the credentials it was fetched with.
library;

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/cache/query_cache.dart';
import 'package:test/test.dart';

import 'support/cache_harness.dart';

/// Runs the suite on the stores of [newHarness], named [storeName] in the test names.
void isolationSuite(String storeName, StoreHarness Function() newHarness) {
  group('user isolation on $storeName:', () {
    late StoreHarness harness;
    late OwnerTransport transport;
    final List<DataConnect> clients = <DataConnect>[];

    DataConnect client(
      FirebaseApp app, {
      Duration maxAge = const Duration(hours: 1),
      List<String>? logs,
      ConnectorConfig connector = cacheTestConnector,
      String? emulatorHost,
      bool emulatorSecure = false,
      CacheStore? store,
    }) {
      final DataConnect dc = cachedClient(
        app,
        transport,
        store ?? harness.store(),
        maxAge: maxAge,
        logs: logs,
        connector: connector,
        emulatorHost: emulatorHost,
        emulatorSecure: emulatorSecure,
      );
      clients.add(dc);
      return dc;
    }

    Future<Object?> fetch(DataConnect dc) async => (await ownerQuery(
      dc,
    ).execute(fetchPolicy: FetchPolicy.serverOnly)).data['owner'];

    Future<Object?> cachedOwner(DataConnect dc) async =>
        (await cachedOrNull(dc))?.data['owner'];

    setUp(() {
      harness = newHarness();
      transport = OwnerTransport();
    });

    tearDown(() async {
      for (final DataConnect dc in clients) {
        await dc.close();
      }
      clients.clear();
      harness.dispose();
    });

    test('a result is read back by its user', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      expect(await fetch(dc), 'A');
      final QueryResult<Map<String, Object?>, Map<String, Object?>> cached =
          (await cachedOrNull(dc))!;
      expect(cached.data['owner'], 'A');
      expect(cached.source, DataSource.cache);
      expect(transport.count, 1);
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      expect(ownersStoredFor(harness, null), isNull);
    });

    test('the entry of A is a miss for B and for nobody (I1)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      await fetch(dc);
      auth.become('B');
      expect(await cachedOwner(dc), isNull);
      auth.become(null);
      expect(await cachedOwner(dc), isNull);
      auth.become('A');
      expect(
        await cachedOwner(dc),
        isNull,
        reason: 'the results of A were deleted when A left',
      );
    });

    test('a sign-out deletes the partition of the user when it is announced, '
        'before any query (I3)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      await fetch(dc);
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      auth.become(null);
      expect(ownersStoredFor(harness, 'A'), isNull);
      expect(dc.isClosed, isFalse);
    });

    test('a switch to another user deletes the partition of the first '
        '(I3)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      await fetch(dc);
      auth.become('B');
      expect(ownersStoredFor(harness, 'A'), isNull);
      expect(await fetch(dc), 'B');
      expect(ownersStoredFor(harness, 'B'), <Object?>['B']);
      expect(ownersStoredFor(harness, 'A'), isNull);
    });

    test('a change of user that is not announced is noticed by the next '
        'cache read (I1, I2)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      await fetch(dc);
      auth.become('B', announce: false);
      expect(await cachedOwner(dc), isNull);
      expect(ownersStoredFor(harness, 'A'), isNull);
    });

    test('a start with nobody signed in keeps the file of A, and A reads it '
        'after the sign-in; it is not fresh (I4, I7)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      final DataConnect first = client(app);
      await fetch(first);
      await first.close();
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);

      // The next run: Auth has not restored its user yet.
      auth.become(null, announce: false);
      final DataConnect second = client(app);
      expect(await fetch(second), 'nobody');
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      expect(await cachedOwner(second), 'nobody');

      auth.become('A');
      expect(await cachedOwner(second), 'A');
      // A result of an earlier run answers cacheOnly, never preferCache.
      final int sent = transport.count;
      final QueryResult<Map<String, Object?>, Map<String, Object?>> result =
          await ownerQuery(second).execute();
      expect(result.source, DataSource.server);
      expect(transport.count, sent + 1);
      // What nobody fetched stays for callers without a token.
      expect(ownersStoredFor(harness, null), <Object?>['nobody']);
    });

    test('the sign-in of B deletes the file A left while no instance ran '
        '(I4)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      final DataConnect first = client(app);
      await fetch(first);
      await first.close();
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);

      auth.become('B', announce: false);
      final DataConnect second = client(app);
      expect(await cachedOwner(second), isNull);
      expect(ownersStoredFor(harness, 'A'), isNull);
    });

    test('a sign-out deletes the file of a user whose partition this run '
        'never opened: a query ran before the user was restored (I3)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      final DataConnect first = client(app);
      await fetch(first);
      await first.close();

      // The next run: a query before Auth restored its user, then the user, then the sign-out.
      auth.become(null, announce: false);
      final DataConnect second = client(app);
      expect(await fetch(second), 'nobody');
      auth.become('A');
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      auth.become(null);
      expect(ownersStoredFor(harness, 'A'), isNull);
      // What nobody fetched stays, and is still read.
      expect(ownersStoredFor(harness, null), <Object?>['nobody']);
      expect(await cachedOwner(second), 'nobody');
    });

    test('a sign-out deletes the file of a user whose run made only '
        'mutations (I3)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      final DataConnect first = client(app);
      await fetch(first);
      await first.close();

      final DataConnect second = client(app);
      await second.executeMutation('Change');
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      auth.become(null);
      expect(ownersStoredFor(harness, 'A'), isNull);
    });

    test('a switch to another user deletes the file of the first also when '
        'this run never opened it (I3)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      final DataConnect first = client(app);
      await fetch(first);
      await first.close();

      final DataConnect second = client(app);
      await second.executeMutation('Change');
      auth.become('B');
      expect(ownersStoredFor(harness, 'A'), isNull);
    });

    test('a sign-out after the cache was switched off still deletes the file '
        'of the user (I3)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final _FailingStore store = _FailingStore(harness.store());
      final DataConnect dc = client(appWith(auth), store: store);
      await fetch(dc);
      store.failing = true;
      for (int i = 0; i < QueryCache.maxFailures; i++) {
        expect(await cachedOwner(dc), isNull);
      }
      store.failing = false;
      expect(await cachedOwner(dc), isNull, reason: 'the cache is off');
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      auth.become(null);
      expect(ownersStoredFor(harness, 'A'), isNull);
    });

    test('a replaced provider deletes the file of the user watched before, '
        'also when this run never opened it (I3)', () async {
      final FirebaseApp app = appWith(IdentityAuth('A'));
      final DataConnect first = client(app);
      await fetch(first);
      await first.close();

      final DataConnect second = client(app);
      await second.executeMutation('Change');
      app.authProvider = IdentityAuth('A');
      expect(await cachedOwner(second), isNull);
    });

    test('a response in flight across a change of user is returned and stored '
        'for neither (I5)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      transport.hold.add(0);
      final Future<Object?> inFlight = fetch(dc);
      await settle();
      auth.become('B');
      transport.release(0);
      expect(await inFlight, 'A', reason: 'the caller made it as A');
      expect(ownersStoredFor(harness, 'A'), isNull);
      expect(ownersStoredFor(harness, 'B') ?? <Object?>[], isEmpty);
      expect(await cachedOwner(dc), isNull);
    });

    test('a response in flight across a change that is not announced is '
        'stored for neither (I5)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      transport.hold.add(0);
      final Future<Object?> inFlight = fetch(dc);
      await settle();
      auth.become('B', announce: false);
      transport.release(0);
      expect(await inFlight, 'A');
      expect(ownersStoredFor(harness, 'A'), isNull);
      expect(ownersStoredFor(harness, 'B') ?? <Object?>[], isEmpty);
    });

    test('a replaced provider with the same user id gets nothing of the '
        'first (I3)', () async {
      final FirebaseApp app = appWith(IdentityAuth('A'));
      final DataConnect dc = client(app);
      await fetch(dc);
      app.authProvider = IdentityAuth('A');
      expect(await cachedOwner(dc), isNull);
      expect(await fetch(dc), 'A');
      expect(await cachedOwner(dc), 'A');
    });

    test('a provider installed after the instance was made: its user gets '
        'nothing of what nobody fetched, and that stays (I2, I7)', () async {
      final FirebaseApp app = appWith(null);
      final DataConnect dc = client(app);
      expect(await fetch(dc), 'nobody');
      expect(await cachedOwner(dc), 'nobody');
      app.authProvider = IdentityAuth('A');
      expect(await cachedOwner(dc), isNull);
      expect(ownersStoredFor(harness, null), <Object?>['nobody']);
      expect(await fetch(dc), 'A');
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      expect(ownersStoredFor(harness, null), <Object?>['nobody']);
    });

    test('a provider that cannot be listened to: the instance has no cache '
        '(I2)', () async {
      final List<String> logs = <String>[];
      final FirebaseApp app = appWith(_UnlistenableAuth('A'));
      final DataConnect dc = client(app, logs: logs);
      expect(await cachedOwner(dc), isNull);
      expect(await cachedOwner(dc), isNull);
      expect(harness.dump().values.expand((List<String> texts) => texts), [
        // Nothing.
      ]);
      expect(
        logs.where((String line) => line.contains('cache')),
        hasLength(1),
        reason: '$logs',
      );
    });

    test('a caller without a user id that holds a token writes nothing and '
        'reads nothing; a caller without a token reads what nobody fetched '
        '(I6)', () async {
      final FirebaseApp app = appWith(null);
      final DataConnect dc = client(app);
      expect(await fetch(dc), 'nobody');
      expect(ownersStoredFor(harness, null), <Object?>['nobody']);

      // A service account: a token, and no user id.
      final IdentityAuth account = IdentityAuth(null, opaque: true);
      app.authProvider = _TokenWithoutUser('account-token');
      expect(await cachedOwner(dc), isNull);
      final Object? fetched = await fetch(dc);
      expect(fetched, isNot('nobody'), reason: 'the request carried the token');
      expect(
        ownersStoredFor(harness, null),
        <Object?>['nobody'],
        reason: 'the answer to the token was not stored',
      );
      expect(await cachedOwner(dc), isNull);

      // A provider without a user and without a token.
      app.authProvider = account;
      expect(await cachedOwner(dc), 'nobody');
    });

    test('a caller without a user whose provider fails gets no cache; "no '
        'signed-in user" counts as no token (I6)', () async {
      final IdentityAuth auth = IdentityAuth(null);
      final FirebaseApp app = appWith(auth);
      final DataConnect dc = client(app);
      expect(await fetch(dc), 'nobody');
      expect(await cachedOwner(dc), 'nobody');
      auth.failure = StateError('broken');
      expect(await cachedOwner(dc), isNull);
      auth.failure = const FirebaseNoSignedInUserException();
      expect(await cachedOwner(dc), 'nobody');
      auth.failure = const FirebaseApiNotAvailableException();
      expect(await cachedOwner(dc), 'nobody');
    });

    test('a user who signs in while a caller without a user waits for the '
        'token answer gets a miss (I6)', () async {
      final IdentityAuth auth = IdentityAuth(null);
      final DataConnect dc = client(appWith(auth));
      expect(await fetch(dc), 'nobody');
      auth.holding = true;
      final Future<Object?> read = cachedOwner(dc);
      await settle();
      expect(auth.waiting, hasLength(1));
      auth.become('A');
      // The provider answers as it did when nobody was signed in.
      auth.waiting.single.complete(IdTokenResult(''));
      auth.holding = false;
      expect(await read, isNull);
      expect(ownersStoredFor(harness, null), <Object?>['nobody']);
    });

    test('a token event of the same user keeps the partition; preferCache asks '
        'the server, cacheOnly still answers (I8)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      await fetch(dc);
      expect((await ownerQuery(dc).execute()).source, DataSource.cache);
      auth.refreshToken();
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      expect(await cachedOwner(dc), 'A');
      final QueryResult<Map<String, Object?>, Map<String, Object?>> next =
          await ownerQuery(dc).execute();
      expect(next.source, DataSource.server);
      expect((await ownerQuery(dc).execute()).source, DataSource.cache);
    });

    test('the response of a request that the Auth retry sent again is stored '
        'and is not fresh', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      // The provider announces the token its forced refresh brings, as Auth does.
      transport
        ..refuse.add(0)
        ..onSend = (int number) {
          if (number == 1) {
            auth.refreshToken();
          }
        };
      expect(await fetch(dc), 'A');
      expect(transport.count, 2);
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      expect(await cachedOwner(dc), 'A');
      expect((await ownerQuery(dc).execute()).source, DataSource.server);
    });

    test('clearCache deletes every partition of the scope, and a response in '
        'flight is not stored after it', () async {
      final IdentityAuth auth = IdentityAuth(null);
      final FirebaseApp app = appWith(auth);
      final DataConnect dc = client(app);
      await fetch(dc);
      auth.become('A');
      await fetch(dc);
      expect(ownersStoredFor(harness, null), <Object?>['nobody']);
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);

      transport.hold.add(transport.count);
      final Future<Object?> inFlight = fetch(dc);
      await settle();
      await dc.clearCache();
      expect(harness.dump(), isEmpty);
      transport.release(transport.count - 1);
      expect(await inFlight, 'A');
      expect(await cachedOwner(dc), isNull);
      expect(
        harness.dump().values.expand((List<String> texts) => texts),
        isEmpty,
      );
    });

    test('close keeps the results; the next instance reads them with '
        'cacheOnly only', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      final DataConnect first = client(app);
      await fetch(first);
      await first.close();
      expect(ownersStoredFor(harness, 'A'), <Object?>['A']);
      final DataConnect second = client(app);
      expect(await cachedOwner(second), 'A');
      expect((await ownerQuery(second).execute()).source, DataSource.server);
      expect((await ownerQuery(second).execute()).source, DataSource.cache);
    });

    test('another connector, another server address and another app are '
        'other scopes', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      await fetch(client(app));
      expect(
        await cachedOwner(
          client(
            app,
            connector: const ConnectorConfig(
              location: 'us-central1',
              serviceId: 'svc',
              connector: 'other',
            ),
          ),
        ),
        isNull,
      );
      expect(
        await cachedOwner(client(app, emulatorHost: '127.0.0.1:9399')),
        isNull,
      );
      expect(await cachedOwner(client(appWith(IdentityAuth('A')))), isNull);
      expect(await cachedOwner(client(app)), 'A');
    });

    test('each server address is a scope: another port, another host, and '
        'the same address with and without TLS', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final FirebaseApp app = appWith(auth);
      await fetch(client(app, emulatorHost: '127.0.0.1:9399'));
      expect(
        await cachedOwner(client(app, emulatorHost: '127.0.0.1:9400')),
        isNull,
        reason: 'another port',
      );
      expect(
        await cachedOwner(client(app, emulatorHost: 'localhost:9399')),
        isNull,
        reason: 'another host',
      );
      expect(
        await cachedOwner(
          client(app, emulatorHost: '127.0.0.1:9399', emulatorSecure: true),
        ),
        isNull,
        reason: 'the same address over TLS',
      );
      expect(await cachedOwner(client(app)), isNull, reason: 'production');
      expect(
        await cachedOwner(client(app, emulatorHost: '127.0.0.1:9399')),
        'A',
      );
    });

    test('errors, results with GraphQL errors and mutations are not stored '
        '(I9)', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      transport
        ..refuse.add(0)
        ..graphqlErrors.add(2);
      // Refused twice: the retry brings a new token, and is refused by number.
      transport.refuse.add(1);
      await expectLater(
        fetch(dc),
        throwsDataConnect(DataConnectExceptionCode.unauthenticated),
      );
      await expectLater(
        fetch(dc),
        throwsDataConnect(DataConnectExceptionCode.partialError),
      );
      await dc.executeMutation('Change');
      expect(ownersStoredFor(harness, 'A') ?? <Object?>[], isEmpty);
      expect(await cachedOwner(dc), isNull);
    });

    test('the subscribe() stream of B gets nothing A cached, and its first '
        'event is its own cached result', () async {
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = client(appWith(auth));
      await fetch(dc);
      auth.become('B');
      final List<(Object?, DataSource)> events = <(Object?, DataSource)>[];
      transport.hold.add(transport.count);
      final StreamSubscription<
        QueryResult<Map<String, Object?>, Map<String, Object?>>
      >
      subscription = ownerQuery(dc).subscribe().listen(
        (QueryResult<Map<String, Object?>, Map<String, Object?>> result) =>
            events.add((result.data['owner'], result.source)),
      );
      await settle();
      expect(events, isEmpty, reason: 'B has no cached result');
      transport.release(transport.count - 1);
      await settle();
      expect(events, <(Object?, DataSource)>[('B', DataSource.server)]);
      await subscription.cancel();

      // The next first listener gets what B cached, then the server's.
      events.clear();
      transport.hold.add(transport.count);
      final StreamSubscription<
        QueryResult<Map<String, Object?>, Map<String, Object?>>
      >
      again = ownerQuery(dc).subscribe().listen(
        (QueryResult<Map<String, Object?>, Map<String, Object?>> result) =>
            events.add((result.data['owner'], result.source)),
      );
      await settle();
      expect(events, <(Object?, DataSource)>[('B', DataSource.cache)]);
      transport.release(transport.count - 1);
      await settle();
      expect(events, <(Object?, DataSource)>[
        ('B', DataSource.cache),
        ('B', DataSource.server),
      ]);
      await again.cancel();
    });
  });
}

/// A provider with a user whose `onTokenChanged` cannot be listened to.
final class _UnlistenableAuth extends AuthTokenProvider {
  _UnlistenableAuth(this.uid);

  @override
  final String? uid;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult(tokenOf(uid));

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      throw StateError('Stream has already been listened to.');
}

/// A store over [_inner] whose partitions fail every read and write while [failing].
final class _FailingStore implements CacheStore {
  _FailingStore(this._inner);

  final CacheStore _inner;
  bool failing = false;

  @override
  int get defaultMaxSizeBytes => _inner.defaultMaxSizeBytes;

  @override
  CachePartition open({
    required String scopeKey,
    required String? userKey,
    required int maxSizeBytes,
  }) => _FailingPartition(
    this,
    _inner.open(
      scopeKey: scopeKey,
      userKey: userKey,
      maxSizeBytes: maxSizeBytes,
    ),
  );

  @override
  void deleteOthers({required String scopeKey, required String? keepUserKey}) =>
      _inner.deleteOthers(scopeKey: scopeKey, keepUserKey: keepUserKey);

  @override
  void deleteAll(String scopeKey) => _inner.deleteAll(scopeKey);
}

final class _FailingPartition implements CachePartition {
  _FailingPartition(this._store, this._inner);

  final _FailingStore _store;
  final CachePartition _inner;

  void _check() {
    if (_store.failing) {
      throw const CacheStoreException('the disk is full');
    }
  }

  @override
  CacheEntry? read(String key) {
    _check();
    return _inner.read(key);
  }

  @override
  Map<String, StoredEntity> readEntities(List<String> keys) {
    _check();
    return _inner.readEntities(keys);
  }

  @override
  CacheWriteResult write(
    String key,
    CacheEntry entry, {
    Map<String, Map<String, Object?>> entities =
        const <String, Map<String, Object?>>{},
    Map<String, String> ownWriteIds = const <String, String>{},
  }) {
    _check();
    return _inner.write(
      key,
      entry,
      entities: entities,
      ownWriteIds: ownWriteIds,
    );
  }

  @override
  List<String> delete(String key) {
    _check();
    return _inner.delete(key);
  }

  @override
  void clear() => _inner.clear();

  @override
  void close() => _inner.close();

  @override
  void destroy() => _inner.destroy();
}

/// A provider with a token and no user id: a service account.
final class _TokenWithoutUser extends AuthTokenProvider {
  _TokenWithoutUser(this._token);

  final String _token;

  @override
  String? get uid => null;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult('opaque.$_token.0');

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}
