// The fetch policies, freshness, mutations and store failures of the query cache, on the memory
// store and on scripted stores, with injected clocks.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/cache/memory_cache_store.dart';
import 'package:firebase_data_connect_dart/src/cache/query_cache.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import '../support/fake_tokens.dart';
import 'support/cache_harness.dart';

typedef _Result = QueryResult<Map<String, Object?>, Map<String, Object?>>;

void main() {
  late OwnerTransport transport;
  late Duration clock;
  late DateTime wall;
  final List<DataConnect> clients = <DataConnect>[];

  DataConnect client({
    FirebaseApp? app,
    CacheStore? store,
    Duration maxAge = const Duration(minutes: 5),
    int? maxSizeBytes,
    List<String>? logs,
    bool cache = true,
  }) {
    final DataConnect dc = cache
        ? cachedClient(
            app ?? appWith(IdentityAuth('A')),
            transport,
            store,
            maxAge: maxAge,
            maxSizeBytes: maxSizeBytes,
            logs: logs,
            elapsed: () => clock,
            now: () => wall,
          )
        : DataConnect.test(
            app ?? appWith(IdentityAuth('A')),
            connector: cacheTestConnector,
            logger: (String _) {},
            transportFactory: (TransportConfig _) => transport,
          );
    clients.add(dc);
    return dc;
  }

  Future<_Result> run(DataConnect dc, FetchPolicy policy, {String? name}) =>
      ownerQuery(dc, name: name ?? 'Owner').execute(fetchPolicy: policy);

  setUp(() {
    transport = OwnerTransport();
    clock = const Duration(hours: 3);
    wall = DateTime.utc(2026, 12, 8, 10);
  });

  tearDown(() async {
    for (final DataConnect dc in clients) {
      await dc.close();
    }
    clients.clear();
  });

  group('settings', () {
    test('a negative maxAge and a size outside 1 MiB to 1 GiB are '
        'ArgumentErrors of the constructor', () {
      DataConnect make(CacheSettings settings) => DataConnect.test(
        newTestApp(),
        connector: cacheTestConnector,
        cache: settings,
      );
      expect(
        () => make(const CacheSettings(maxAge: Duration(microseconds: -1))),
        throwsArgumentError,
      );
      expect(
        () => make(const CacheSettings(maxSizeBytes: 1024 * 1024 - 1)),
        throwsArgumentError,
      );
      expect(
        () => make(const CacheSettings(maxSizeBytes: 1024 * 1024 * 1024 + 1)),
        throwsArgumentError,
      );
      clients
        ..add(make(const CacheSettings(maxSizeBytes: 1024 * 1024)))
        ..add(make(const CacheSettings(maxSizeBytes: 1024 * 1024 * 1024)))
        ..add(make(const CacheSettings()));
    });

    test('the default maxAge is zero and the memory store bounds a partition '
        'at 16 MiB', () {
      expect(const CacheSettings().maxAge, Duration.zero);
      expect(MemoryCacheStore().defaultMaxSizeBytes, 16 * 1024 * 1024);
    });
  });

  group('without a cache', () {
    test('preferCache and serverOnly ask the server', () async {
      final DataConnect dc = client(cache: false);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
      expect((await run(dc, FetchPolicy.serverOnly)).source, DataSource.server);
      expect((await ownerQuery(dc).execute()).source, DataSource.server);
      expect(transport.count, 3);
    });

    test('cacheOnly is cache-miss, without a request', () async {
      final DataConnect dc = client(cache: false);
      await run(dc, FetchPolicy.serverOnly);
      await expectLater(
        run(dc, FetchPolicy.cacheOnly),
        throwsDataConnect(DataConnectExceptionCode.cacheMiss),
      );
      expect(transport.count, 1);
      expect(DataConnectExceptionCode.cacheMiss.code, 'cache-miss');
    });

    test('clearCache does nothing', () async {
      await client(cache: false).clearCache();
    });
  });

  group('with a cache', () {
    test('nothing cached: preferCache and serverOnly ask the server, cacheOnly '
        'is cache-miss without a request', () async {
      final DataConnect dc = client();
      await expectLater(
        run(dc, FetchPolicy.cacheOnly),
        throwsDataConnect(DataConnectExceptionCode.cacheMiss),
      );
      expect(transport.count, 0);
      expect(
        (await run(dc, FetchPolicy.preferCache, name: 'One')).source,
        DataSource.server,
      );
      expect(
        (await run(dc, FetchPolicy.serverOnly, name: 'Two')).source,
        DataSource.server,
      );
      expect(transport.count, 2);
    });

    test('a fresh result: preferCache and cacheOnly answer from the cache '
        'without a request, serverOnly asks the server and stores', () async {
      final DataConnect dc = client();
      final _Result first = await run(dc, FetchPolicy.preferCache);
      expect(first.source, DataSource.server);
      clock += const Duration(minutes: 1);

      final _Result preferred = await run(dc, FetchPolicy.preferCache);
      expect(preferred.source, DataSource.cache);
      expect(preferred.data, first.data);
      final _Result only = await run(dc, FetchPolicy.cacheOnly);
      expect(only.source, DataSource.cache);
      expect(transport.count, 1);

      final _Result server = await run(dc, FetchPolicy.serverOnly);
      expect(server.source, DataSource.server);
      expect(server.data['n'], 1);
      expect(transport.count, 2);
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 1);
    });

    test('a result that is no longer fresh: preferCache asks the server, '
        'cacheOnly returns it', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      clock += const Duration(minutes: 5, microseconds: 1);
      final _Result stale = await run(dc, FetchPolicy.cacheOnly);
      expect(stale.source, DataSource.cache);
      expect(stale.data['n'], 0);
      expect(transport.count, 1);
      final _Result preferred = await run(dc, FetchPolicy.preferCache);
      expect(preferred.source, DataSource.server);
      expect(preferred.data['n'], 1);
    });

    test('preferCache does not fall back to a result that is no longer fresh '
        'when the server fails', () async {
      final DataConnect dc = client(app: appWith(null));
      await run(dc, FetchPolicy.serverOnly);
      clock += const Duration(minutes: 6);
      transport.refuse.add(1);
      await expectLater(
        run(dc, FetchPolicy.preferCache),
        throwsDataConnect(DataConnectExceptionCode.unauthenticated),
      );
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 0);
    });

    test('at exactly maxAge a result is fresh', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      clock += const Duration(minutes: 5);
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
      clock += const Duration(microseconds: 1);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });

    test('maxAge zero: preferCache always asks the server, cacheOnly '
        'answers', () async {
      final DataConnect dc = client(maxAge: Duration.zero);
      await run(dc, FetchPolicy.preferCache);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
      expect(transport.count, 2);
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 1);
    });

    test('a wall clock set back does not make a result fresh', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      wall = wall.subtract(const Duration(days: 3));
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
      // Old on the monotonic clock, and three days in the future by the wall clock.
      clock += const Duration(minutes: 6);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });

    test('time the monotonic clock did not count (the device slept) makes a '
        'result old: the wall clock counts too', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      wall = wall.add(const Duration(hours: 8));
      final _Result afterSleep = await run(dc, FetchPolicy.preferCache);
      expect(afterSleep.source, DataSource.server);
      expect(transport.count, 2);
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
    });

    test('at exactly maxAge on the wall clock a result is fresh', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      wall = wall.add(const Duration(minutes: 5));
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
      wall = wall.add(const Duration(milliseconds: 1));
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });

    test('a result of an earlier instance is not fresh, though the clocks say '
        'it is young', () async {
      final MemoryCacheStore store = MemoryCacheStore();
      final FirebaseApp app = appWith(IdentityAuth('A'));
      final DataConnect first = client(app: app, store: store);
      await run(first, FetchPolicy.serverOnly);
      await first.close();
      final DataConnect second = client(app: app, store: store);
      expect((await run(second, FetchPolicy.cacheOnly)).data['n'], 0);
      expect(
        (await run(second, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });

    test('an entry another writer stored under the same key is not taken for '
        'a fresh one', () async {
      final MemoryCacheStore store = MemoryCacheStore();
      final FirebaseApp app = appWith(IdentityAuth('A'));
      final DataConnect dc = client(app: app, store: store);
      final DataConnect other = client(app: app, store: store);
      await run(dc, FetchPolicy.serverOnly);
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
      // The second instance replaces the row; the first knows a write of its own only.
      await run(other, FetchPolicy.serverOnly);
      final _Result result = await run(dc, FetchPolicy.preferCache);
      expect(result.source, DataSource.server);
      expect(transport.count, 3);
    });

    test('fetchTime of a cache hit is the time its data arrived', () async {
      final DataConnect dc = client();
      final _Result first = await run(dc, FetchPolicy.serverOnly);
      expect(first.fetchTime, DateTime.utc(2026, 12, 8, 10));
      wall = wall.add(const Duration(minutes: 2));
      clock += const Duration(minutes: 1);
      final _Result cached = await run(dc, FetchPolicy.preferCache);
      expect(cached.source, DataSource.cache);
      expect(cached.fetchTime, DateTime.utc(2026, 12, 8, 10));
      expect(cached.fetchTime.isUtc, isTrue);
    });

    test('executeQuery takes the policy', () async {
      final DataConnect dc = client();
      await expectLater(
        dc.executeQuery('Owner', fetchPolicy: FetchPolicy.cacheOnly),
        throwsDataConnect(DataConnectExceptionCode.cacheMiss),
      );
      expect((await dc.executeQuery('Owner'))['n'], 0);
      expect((await dc.executeQuery('Owner'))['n'], 0);
      expect(
        (await dc.executeQuery(
          'Owner',
          fetchPolicy: FetchPolicy.serverOnly,
        ))['n'],
        1,
      );
    });

    test('variables make entries of their own', () async {
      final DataConnect dc = client();
      await ownerQuery(dc, variables: <String, Object?>{'id': 1}).execute();
      await ownerQuery(dc, variables: <String, Object?>{'id': 2}).execute();
      expect(
        (await cachedOrNull(
          dc,
          variables: <String, Object?>{'id': 1},
        ))!.data['n'],
        0,
      );
      expect(
        (await cachedOrNull(
          dc,
          variables: <String, Object?>{'id': 2},
        ))!.data['n'],
        1,
      );
      expect(
        await cachedOrNull(dc, variables: <String, Object?>{'id': 3}),
        isNull,
      );
    });

    test('a decode that throws on cached data is codec-failed, and the entry '
        'stays', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      final QueryRef<int, Map<String, Object?>> broken = dc
          .query<int, Map<String, Object?>>(
            'Owner',
            decode: (Map<String, Object?> data) =>
                throw const FormatException(),
          );
      await expectLater(
        broken.execute(fetchPolicy: FetchPolicy.cacheOnly),
        throwsDataConnect(DataConnectExceptionCode.codecFailed),
      );
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 0);
      expect(transport.count, 1);
    });

    test('after close a query is a StateError and so is clearCache', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      await dc.close();
      expect(() => run(dc, FetchPolicy.cacheOnly), throwsStateError);
      expect(dc.clearCache, throwsStateError);
    });
  });

  group('subscribe()', () {
    Future<List<(Object?, DataSource)>> eventsOf(
      DataConnect dc, {
      required Future<void> Function() during,
    }) async {
      final List<(Object?, DataSource)> events = <(Object?, DataSource)>[];
      final StreamSubscription<_Result> subscription = ownerQuery(dc)
          .subscribe()
          .listen(
            (_Result result) => events.add((result.data['n'], result.source)),
          );
      await during();
      await subscription.cancel();
      return events;
    }

    test('the first listener gets the cached result, however old, then the '
        "server's; the hub's own fetch always asks the server", () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      clock += const Duration(hours: 1);
      expect(await eventsOf(dc, during: settle), <(Object?, DataSource)>[
        (0, DataSource.cache),
        (1, DataSource.server),
      ]);
      // Fresh now, and still a request.
      expect(await eventsOf(dc, during: settle), <(Object?, DataSource)>[
        (1, DataSource.cache),
        (2, DataSource.server),
      ]);
      expect(transport.count, 3);
    });

    test('a cache hit of execute reaches no stream and joins no '
        'request', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      transport.hold.add(1);
      final List<(Object?, DataSource)> events = await eventsOf(
        dc,
        during: () async {
          await settle();
          // The hub's request is in flight: the hit does not wait for it.
          final _Result hit = await run(dc, FetchPolicy.preferCache);
          expect(hit.source, DataSource.cache);
          expect(hit.data['n'], 0);
          await settle();
        },
      );
      expect(events, <(Object?, DataSource)>[(0, DataSource.cache)]);
      transport.release(1);
    });

    test('the cached result is not shown after the server answered: a caller '
        'without a user waits for its provider, the fetch does not', () async {
      final IdentityAuth auth = IdentityAuth(null);
      final DataConnect dc = client(app: appWith(auth));
      await run(dc, FetchPolicy.serverOnly);
      // Only the cache asks the provider without a refresh while it holds.
      final _HoldCacheChecks provider = _HoldCacheChecks();
      final DataConnect held = client(app: appWith(provider));
      await run(held, FetchPolicy.serverOnly);
      provider.hold = true;
      final List<(Object?, DataSource)> events = await eventsOf(
        held,
        during: () async {
          await settle();
          provider.release();
          await settle();
        },
      );
      expect(events, hasLength(1));
      expect(events.single.$2, DataSource.server);
      expect(dc.isClosed, isFalse);
    });
  });

  group('order', () {
    test('a response that started before the one stored is not stored over '
        'it', () async {
      final DataConnect dc = client();
      transport.hold.add(0);
      final Future<_Result> slow = run(dc, FetchPolicy.serverOnly);
      await settle();
      // A mutation ends the share, so the next query is a request of its own.
      await dc.executeMutation('Change');
      final _Result fast = await run(dc, FetchPolicy.serverOnly);
      expect(fast.data['n'], 2);
      transport.release(0);
      expect((await slow).data['n'], 0);
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 2);
    });
  });

  group('mutations', () {
    test('a mutation ends the freshness of what was fetched before '
        'it', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
      await dc.executeMutation('Change');
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
    });

    test('a result fetched before a mutation is not fresh while the mutation '
        'is in flight', () async {
      final DataConnect dc = client();
      await run(dc, FetchPolicy.serverOnly);
      transport.hold.add(1);
      final Future<Map<String, Object?>> mutation = dc.executeMutation(
        'Change',
      );
      await settle();
      // The service may have applied the mutation already.
      final _Result during = await run(dc, FetchPolicy.preferCache);
      expect(during.source, DataSource.server);
      expect(during.data['n'], 2);
      transport.release(1);
      await mutation;
    });

    test('a mutation that fails ends it too', () async {
      final DataConnect dc = client(app: appWith(null));
      await run(dc, FetchPolicy.serverOnly);
      transport.refuse.add(1);
      await expectLater(
        dc.executeMutation('Change'),
        throwsDataConnect(DataConnectExceptionCode.unauthenticated),
      );
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });

    test('a query that started before a mutation and arrived after it is '
        'stored and never fresh', () async {
      final DataConnect dc = client();
      transport.hold.add(0);
      final Future<_Result> query = run(dc, FetchPolicy.serverOnly);
      await settle();
      await dc.executeMutation('Change');
      transport.release(0);
      await query;
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 0);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });

    test('a query that started and arrived while a mutation was in flight is '
        'not fresh once the mutation ended', () async {
      final DataConnect dc = client();
      transport.hold.add(0);
      final Future<Map<String, Object?>> mutation = dc.executeMutation(
        'Change',
      );
      await settle();
      await run(dc, FetchPolicy.serverOnly);
      // The mutation may have been applied before or after the query ran.
      transport.release(0);
      await mutation;
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 1);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });
  });

  group('token events', () {
    test('an event with a placeholder token for the same user ends the '
        'freshness and keeps the entry', () async {
      final FakeAuthProvider auth = FakeAuthProvider(tokenOf('A'), 'A');
      final FirebaseApp app = newTestApp();
      installAuth(app, auth);
      final DataConnect dc = client(app: app);
      await run(dc, FetchPolicy.serverOnly);
      expect((await run(dc, FetchPolicy.preferCache)).source, DataSource.cache);
      auth.changeUser('A', 'placeholder');
      expect((await run(dc, FetchPolicy.cacheOnly)).data['n'], 0);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
    });

    test('a provider that does not answer keeps a caller without a user from '
        'the cache after two seconds', () {
      fakeAsync((FakeAsync async) {
        final _HoldCacheChecks provider = _HoldCacheChecks();
        final DataConnect dc = cachedClient(appWith(provider), transport, null);
        Object? owner;
        unawaited(
          ownerQuery(dc)
              .execute(fetchPolicy: FetchPolicy.serverOnly)
              .then<void>((_Result result) => owner = result.data['owner']),
        );
        async.flushMicrotasks();
        expect(owner, 'nobody');
        provider.hold = true;
        Object? outcome;
        unawaited(
          cachedOrNull(dc).then<void>(
            (_Result? result) => outcome = result ?? 'miss',
            onError: (Object error) => outcome = error,
          ),
        );
        async.elapse(QueryCache.tokenCheckTimeout - const Duration(seconds: 1));
        expect(outcome, isNull);
        async.elapse(const Duration(seconds: 1));
        expect(outcome, 'miss');
        provider.release();
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });
  });

  group('the store', () {
    test('receives only hashes: no scope, user, operation or variable in '
        'clear text', () async {
      final _RecordingStore store = _RecordingStore();
      final DataConnect dc = client(store: store);
      await ownerQuery(
        dc,
        name: 'SecretOperation',
        variables: <String, Object?>{'secret': 'SECRET-VARIABLE'},
      ).execute();
      final RegExp digest = RegExp(r'^[0-9a-f]{64}$');
      expect(store.names, isNotEmpty);
      for (final String name in store.names) {
        expect(name, matches(digest));
      }
      expect(store.texts.single, isNot(contains('SECRET')));
      expect(
        store.names,
        contains(cacheKeyOf('A')),
        reason: 'the user key is the SHA-256 of the user id',
      );
    });

    test('two lists of scope values that join to the same text have different '
        'keys', () {
      String key(String appName, String projectId) => cacheScopeKey(
        appName: appName,
        projectId: projectId,
        location: 'l',
        serviceId: 's',
        connector: 'c',
        hostAndPort: 'h:1',
        secure: true,
      );
      expect(key('a', 'bc'), isNot(key('ab', 'c')));
      expect(key('a","b', 'c'), isNot(key('a', 'b","c')));
      expect(key('a', 'b'), key('a', 'b'));
    });

    test('the server address and TLS are part of the scope key', () {
      String key(String hostAndPort, {required bool secure}) => cacheScopeKey(
        appName: 'a',
        projectId: 'p',
        location: 'l',
        serviceId: 's',
        connector: 'c',
        hostAndPort: hostAndPort,
        secure: secure,
      );
      final String base = key('127.0.0.1:9399', secure: false);
      expect(key('127.0.0.1:9400', secure: false), isNot(base));
      expect(key('localhost:9399', secure: false), isNot(base));
      expect(key('127.0.0.1:9399', secure: true), isNot(base));
      expect(key('127.0.0.1:9399', secure: false), base);
    });

    test('the results fetched longest ago are removed first when the bound is '
        'passed', () async {
      final MemoryCacheStore store = MemoryCacheStore();
      final DataConnect dc = client(store: store, maxSizeBytes: 1024 * 1024);
      transport.extra = <String, Object?>{'pad': 'x' * (200 * 1024)};
      for (int i = 0; i < 5; i++) {
        wall = wall.add(const Duration(seconds: 1));
        await run(dc, FetchPolicy.serverOnly, name: 'Q$i');
      }
      expect(await cachedOrNull(dc, name: 'Q0'), isNotNull);
      wall = wall.add(const Duration(seconds: 1));
      await run(dc, FetchPolicy.serverOnly, name: 'Q5');
      expect(await cachedOrNull(dc, name: 'Q0'), isNull);
      for (int i = 1; i <= 5; i++) {
        expect(await cachedOrNull(dc, name: 'Q$i'), isNotNull, reason: 'Q$i');
      }
      // An evicted entry is not fresh for preferCache either.
      expect(
        (await run(dc, FetchPolicy.preferCache, name: 'Q0')).source,
        DataSource.server,
      );
    });

    test('a result larger than a quarter of the bound is not stored, and the '
        'older result of its query goes', () async {
      final DataConnect dc = client(maxSizeBytes: 1024 * 1024);
      await run(dc, FetchPolicy.serverOnly);
      expect(await cachedOrNull(dc), isNotNull);
      transport.extra = <String, Object?>{'pad': 'x' * (300 * 1024)};
      final _Result large = await run(dc, FetchPolicy.serverOnly);
      expect(large.data['n'], 1);
      expect(await cachedOrNull(dc), isNull);
    });

    test('text in the store that is not a JSON object is deleted and is a '
        'miss', () async {
      final _RecordingStore store = _RecordingStore();
      final DataConnect dc = client(store: store);
      await run(dc, FetchPolicy.serverOnly);
      store.replaceTexts('{"cut');
      expect(await cachedOrNull(dc), isNull);
      expect(store.texts, isEmpty);
      await run(dc, FetchPolicy.serverOnly);
      store.replaceTexts('[1]');
      expect(await cachedOrNull(dc), isNull);
      expect(store.texts, isEmpty);
    });

    test('a store that cannot open: the instance runs without a cache, with '
        'one warning that names the reason and no path', () async {
      final List<String> logs = <String>[];
      final _RecordingStore store = _RecordingStore()
        ..openError = const CacheStoreException('the directory is a link');
      final DataConnect dc = client(store: store, logs: logs);
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
      expect(
        (await run(dc, FetchPolicy.preferCache)).source,
        DataSource.server,
      );
      await expectLater(
        run(dc, FetchPolicy.cacheOnly),
        throwsDataConnect(DataConnectExceptionCode.cacheMiss),
      );
      expect(store.opens, 1, reason: 'not tried again');
      final List<String> warnings = logs
          .where((String line) => line.contains('cache'))
          .toList();
      expect(warnings, hasLength(1));
      expect(warnings.single, contains('the directory is a link'));
    });

    test('an exception of another type is named by its type only', () async {
      final List<String> logs = <String>[];
      final _RecordingStore store = _RecordingStore()
        ..openError = StateError('/secret/path/of/user-A');
      final DataConnect dc = client(store: store, logs: logs);
      await run(dc, FetchPolicy.preferCache);
      final String warning = logs.singleWhere(
        (String line) => line.contains('cache'),
      );
      expect(warning, contains('StateError'));
      expect(warning, isNot(contains('secret')));
    });

    test('a failed write is skipped and a failed read is a miss; after three '
        'failures in a row the instance runs without a cache', () async {
      final List<String> logs = <String>[];
      final _RecordingStore store = _RecordingStore();
      final DataConnect dc = client(store: store, logs: logs);
      await run(dc, FetchPolicy.serverOnly);
      store.failing = true;
      // One failed read, one failed write, one failed read.
      await expectLater(
        run(dc, FetchPolicy.cacheOnly),
        throwsDataConnect(DataConnectExceptionCode.cacheMiss),
      );
      expect((await run(dc, FetchPolicy.serverOnly)).source, DataSource.server);
      expect(store.closes, 0);
      await expectLater(
        run(dc, FetchPolicy.cacheOnly),
        throwsDataConnect(DataConnectExceptionCode.cacheMiss),
      );
      expect(store.closes, 1);
      store.failing = false;
      expect(await cachedOrNull(dc), isNull, reason: 'the cache is off');
      expect(store.opens, 1);
      expect(
        logs.where((String line) => line.contains('cache')),
        hasLength(2),
        reason: 'one for the first failure, one for the end: $logs',
      );
    });

    test('a success between failures starts the count again', () async {
      final _RecordingStore store = _RecordingStore();
      final DataConnect dc = client(store: store);
      await run(dc, FetchPolicy.serverOnly);
      for (int i = 0; i < 4; i++) {
        store.failing = true;
        expect(await cachedOrNull(dc), isNull);
        expect(await cachedOrNull(dc), isNull);
        store.failing = false;
        expect(await cachedOrNull(dc), isNotNull);
      }
    });

    test('a store that cannot delete the files of earlier users only '
        'warns', () async {
      final List<String> logs = <String>[];
      final _RecordingStore store = _RecordingStore()..deleteOthersFails = true;
      final DataConnect dc = client(store: store, logs: logs);
      await run(dc, FetchPolicy.serverOnly);
      expect(await cachedOrNull(dc), isNotNull);
      expect(logs.where((String line) => line.contains('cache')), hasLength(1));
    });
  });
}

/// A provider without a user that can hold the calls the cache makes to learn whether it holds
/// a token ([QueryCache.holdsNoToken], found on the stack), and answers the token source at
/// once.
final class _HoldCacheChecks extends AuthTokenProvider {
  bool hold = false;
  final List<Completer<IdTokenResult>> _waiting = <Completer<IdTokenResult>>[];

  void release() {
    hold = false;
    for (final Completer<IdTokenResult> completer in _waiting) {
      if (!completer.isCompleted) {
        completer.complete(IdTokenResult(''));
      }
    }
  }

  @override
  String? get uid => null;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) {
    if (hold && StackTrace.current.toString().contains('holdsNoToken')) {
      final Completer<IdTokenResult> completer = Completer<IdTokenResult>();
      _waiting.add(completer);
      return completer.future;
    }
    return Future<IdTokenResult>.value(IdTokenResult(''));
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

/// A store that records the names it is given, and fails when told to.
final class _RecordingStore implements CacheStore {
  final MemoryCacheStore _inner = MemoryCacheStore();
  final Set<String> names = <String>{};
  final List<_RecordingPartition> _open = <_RecordingPartition>[];
  Object? openError;
  bool failing = false;
  bool deleteOthersFails = false;
  int opens = 0;
  int closes = 0;

  /// Every stored text.
  List<String> get texts => <String>[
    for (final List<String> partition in _inner.dump().values) ...partition,
  ];

  /// Replaces every stored text by [text], keeping its key.
  void replaceTexts(String text) {
    for (final _RecordingPartition partition in _open) {
      for (final String key in partition.keys.toList()) {
        partition._inner.write(
          key,
          CacheEntry(dataJson: text, fetchedAtMs: 0, writeId: 'other'),
        );
      }
    }
  }

  @override
  int get defaultMaxSizeBytes => _inner.defaultMaxSizeBytes;

  @override
  CachePartition open({
    required String scopeKey,
    required String? userKey,
    required int maxSizeBytes,
  }) {
    opens++;
    names.add(scopeKey);
    if (userKey != null) {
      names.add(userKey);
    }
    final Object? error = openError;
    if (error != null) {
      // The error of the test, whatever its type.
      // ignore: only_throw_errors
      throw error;
    }
    final _RecordingPartition partition = _RecordingPartition(
      this,
      _inner.open(
        scopeKey: scopeKey,
        userKey: userKey,
        maxSizeBytes: maxSizeBytes,
      ),
    );
    _open.add(partition);
    return partition;
  }

  @override
  void deleteOthers({required String scopeKey, required String? keepUserKey}) {
    if (deleteOthersFails) {
      throw const CacheStoreException('a file could not be deleted');
    }
    _inner.deleteOthers(scopeKey: scopeKey, keepUserKey: keepUserKey);
  }

  @override
  void deleteAll(String scopeKey) => _inner.deleteAll(scopeKey);
}

final class _RecordingPartition implements CachePartition {
  _RecordingPartition(this._store, this._inner);

  final _RecordingStore _store;
  final CachePartition _inner;
  final Set<String> keys = <String>{};

  void _check() {
    if (_store.failing) {
      throw const CacheStoreException('the disk is full');
    }
  }

  @override
  CacheEntry? read(String key) {
    _store.names.add(key);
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
    _store.names.add(key);
    _check();
    keys.add(key);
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
    keys.remove(key);
    return _inner.delete(key);
  }

  @override
  void clear() => _inner.clear();

  @override
  void close() {
    _store.closes++;
    _inner.close();
  }

  @override
  void destroy() => _inner.destroy();
}
