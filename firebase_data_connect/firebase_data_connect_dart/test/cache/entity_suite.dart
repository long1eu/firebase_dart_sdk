/// The normalised entity cache (docs/data_connect_entity_cache.md) on every store: the memory
/// store here, real SQLite files in `package:firebase_data_connect_dart_sqlite`.
///
/// The responses carry entity metadata built by hand in the shape the upstream SDKs read
/// (`extensions.dataConnect[]` with `path`, `entityId`, `entityIds`); nobody has measured it
/// from production (P12), and the emulator sends none.
library;

import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/cache/query_cache.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/cache_harness.dart';

/// One scripted answer: the data and the entity metadata of a response.
typedef Scripted = ({
  Map<String, Object?> data,
  List<EntityIdsAtPath> ids,
  bool malformed,
});

/// A transport that answers each operation with what [answers] holds for its name now.
final class ScriptedTransport implements OperationTransport {
  /// The answers by operation name.
  final Map<String, Scripted> answers = <String, Scripted>{};

  /// How many requests were sent.
  int count = 0;

  /// Sets the answer of [name].
  void answer(
    String name,
    Map<String, Object?> data, [
    List<EntityIdsAtPath> ids = const <EntityIdsAtPath>[],
  ]) => answerMalformed(name, data, ids, malformed: false);

  /// Sets the answer of [name], with [malformed] metadata.
  void answerMalformed(
    String name,
    Map<String, Object?> data,
    List<EntityIdsAtPath> ids, {
    required bool malformed,
  }) => answers[name] = (data: data, ids: ids, malformed: malformed);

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
    count++;
    tokens.takeHeaders(tokenUrl(kind), auth: AuthHeaderStyle.firebaseAuthToken);
    final Scripted scripted = answers[operationName]!;
    return WireResponse(
      // Each response its own copy, as one decoded from the wire.
      data: jsonDecode(jsonEncode(scripted.data)) as Map<String, Object?>,
      errors: const <GraphqlError>[],
      entityIds: scripted.ids,
      entityIdsMalformed: scripted.malformed,
    );
  }

  @override
  Future<void> close() async {}
}

/// The answer of `ListMovies`: two movies, each with a director; production-shaped metadata
/// names both movies by `entityIds` and each director by `entityId`.
Map<String, Object?> listMovies({String title0 = 'Alien'}) => <String, Object?>{
  'movies': <Object?>[
    <String, Object?>{
      'id': 'm1',
      'title': title0,
      'director': <String, Object?>{'id': 'd1', 'name': 'Scott'},
    },
    <String, Object?>{
      'id': 'm2',
      'title': 'Heat',
      'director': <String, Object?>{'id': 'd2', 'name': 'Mann'},
    },
  ],
  'total': 2,
};

/// The metadata of [listMovies]. The ids are opaque texts that do not appear in the data.
const List<EntityIdsAtPath> listMoviesIds = <EntityIdsAtPath>[
  EntityIdsAtPath(
    <Object>['movies'],
    entityIds: <String>['ENTITY-MOVIE-1', 'ENTITY-MOVIE-2'],
  ),
  EntityIdsAtPath(<Object>['movies', 0, 'director'], entityId: 'ENTITY-DIR-1'),
  EntityIdsAtPath(<Object>['movies', 1, 'director'], entityId: 'ENTITY-DIR-2'),
];

/// The answer of `GetMovie`: movie 1 with another field set.
Map<String, Object?> getMovie(String title) => <String, Object?>{
  'movie': <String, Object?>{'id': 'm1', 'title': title, 'rating': 8.5},
};

/// The metadata of [getMovie].
const List<EntityIdsAtPath> getMovieIds = <EntityIdsAtPath>[
  EntityIdsAtPath(<Object>['movie'], entityId: 'ENTITY-MOVIE-1'),
];

/// Runs the suite on the stores of [newHarness], named [storeName] in the test names.
void entitySuite(String storeName, StoreHarness Function() newHarness) {
  group('entities on $storeName:', () {
    late StoreHarness harness;
    late ScriptedTransport transport;
    final List<DataConnect> clients = <DataConnect>[];

    DataConnect client(FirebaseApp app, {List<String>? logs}) {
      final DataConnect dc = cachedClient(
        app,
        transport,
        harness.store(),
        logs: logs,
      );
      clients.add(dc);
      return dc;
    }

    Future<Map<String, Object?>> fetch(DataConnect dc, String name) async =>
        (await ownerQuery(
          dc,
          name: name,
        ).execute(fetchPolicy: FetchPolicy.serverOnly)).data;

    Future<Map<String, Object?>?> cached(DataConnect dc, String name) async =>
        (await cachedOrNull(dc, name: name))?.data;

    /// Every stored text of every partition.
    List<String> stored() => <String>[
      for (final List<String> texts in harness.dump().values) ...texts,
    ];

    setUp(() {
      harness = newHarness();
      transport = ScriptedTransport();
    });

    tearDown(() async {
      for (final DataConnect dc in clients) {
        await dc.close();
      }
      clients.clear();
      harness.dispose();
    });

    test('production-shaped metadata: a result is rebuilt as it arrived, and '
        'shows the newer value of an entity another query fetched', () async {
      final DataConnect dc = client(appWith(IdentityAuth('A')));
      transport
        ..answer('ListMovies', listMovies(), listMoviesIds)
        ..answer('GetMovie', getMovie('Alien (1979)'), getMovieIds);
      expect(await fetch(dc, 'ListMovies'), listMovies());
      expect(await cached(dc, 'ListMovies'), listMovies());

      expect(await fetch(dc, 'GetMovie'), getMovie('Alien (1979)'));
      expect(
        await cached(dc, 'ListMovies'),
        listMovies(title0: 'Alien (1979)'),
        reason: 'movie 1 is one entity; the list reads only the fields it got',
      );
      expect(await cached(dc, 'GetMovie'), getMovie('Alien (1979)'));
      expect(transport.count, 2);
      for (final String text in stored()) {
        expect(text, isNot(contains('ENTITY-')), reason: 'no id in clear');
      }
    });

    test('a response without metadata is stored whole, as before', () async {
      final DataConnect dc = client(appWith(IdentityAuth('A')));
      transport.answer('ListMovies', listMovies());
      await fetch(dc, 'ListMovies');
      expect(await cached(dc, 'ListMovies'), listMovies());
      expect(stored(), <String>[jsonEncode(listMovies())]);
    });

    group('fail closed:', () {
      Future<void> expectNotStored(
        List<EntityIdsAtPath> ids, {
        bool malformed = false,
      }) async {
        final List<String> logs = <String>[];
        final DataConnect dc = client(appWith(IdentityAuth('A')), logs: logs);
        transport.answer('ListMovies', listMovies());
        await fetch(dc, 'ListMovies');
        expect(await cached(dc, 'ListMovies'), isNotNull);
        transport.answerMalformed(
          'ListMovies',
          listMovies(title0: 'new'),
          ids,
          malformed: malformed,
        );
        expect(
          await fetch(dc, 'ListMovies'),
          listMovies(title0: 'new'),
          reason: 'the caller still gets its data',
        );
        expect(
          await cached(dc, 'ListMovies'),
          isNull,
          reason: 'nothing is stored, and the older entry is gone',
        );
        expect(stored(), isEmpty);
        final List<String> warnings = logs
            .where((String l) => l.contains('entity ids'))
            .toList();
        expect(warnings, hasLength(1));
        expect(warnings.single, isNot(contains('ENTITY')));
        expect(warnings.single, isNot(contains('movies')));
      }

      test(
        'metadata the transport could not read',
        () => expectNotStored(const <EntityIdsAtPath>[], malformed: true),
      );
      test(
        'a path to nothing',
        () => expectNotStored(const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['movies', 5], entityId: 'ENTITY-X'),
        ]),
      );
      test(
        'an entityId at a scalar',
        () => expectNotStored(const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['total'], entityId: 'ENTITY-X'),
        ]),
      );
      test(
        'entityIds at an object',
        () => expectNotStored(const <EntityIdsAtPath>[
          EntityIdsAtPath(
            <Object>['movies', 0],
            entityIds: <String>['ENTITY-X'],
          ),
        ]),
      );
      test(
        'entityIds of another length than the list',
        () => expectNotStored(const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['movies'], entityIds: <String>['ENTITY-X']),
        ]),
      );
      test(
        'two entries for one path',
        () => expectNotStored(const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['movies', 0], entityId: 'ENTITY-X'),
          EntityIdsAtPath(
            <Object>['movies'],
            entityIds: <String>['ENTITY-Y', 'ENTITY-Z'],
          ),
        ]),
      );
    });

    test('the partition boundary: an entity written under A is never read '
        'under nobody or B, through the client', () async {
      final IdentityAuth auth = IdentityAuth(null);
      final DataConnect dc = client(appWith(auth));
      transport.answer('GetMovie', getMovie('public'), getMovieIds);
      await fetch(dc, 'GetMovie');

      auth.become('A');
      transport.answer(
        'ListMovies',
        listMovies(title0: 'seen by A'),
        listMoviesIds,
      );
      await fetch(dc, 'ListMovies');

      auth.become(null);
      expect(
        await cached(dc, 'GetMovie'),
        getMovie('public'),
        reason: 'the entity of nobody was not changed by what A fetched',
      );
      auth.become('B');
      expect(await cached(dc, 'ListMovies'), isNull);
      expect(await cached(dc, 'GetMovie'), isNull);
    });

    test('the partition boundary in the store: the entities of A are not '
        'read or merged under B', () {
      final CacheStore store = harness.store();
      final String scope = cacheKeyOf('scope');
      final String entity = cacheKeyOf('ENTITY-MOVIE-1');
      final CachePartition a = store.open(
        scopeKey: scope,
        userKey: cacheKeyOf('A'),
        maxSizeBytes: 1 << 20,
      );
      final CachePartition b = store.open(
        scopeKey: scope,
        userKey: cacheKeyOf('B'),
        maxSizeBytes: 1 << 20,
      );
      addTearDown(() {
        a.close();
        b.close();
      });
      a.write(
        cacheKeyOf('q'),
        _entry('{}', '[]'),
        entities: <String, Map<String, Object?>>{
          entity: <String, Object?>{'secret': 'of A'},
        },
      );
      expect(b.readEntities(<String>[entity]), isEmpty);
      b.write(
        cacheKeyOf('q'),
        _entry('{}', '[]'),
        entities: <String, Map<String, Object?>>{
          entity: <String, Object?>{'title': 'of B'},
        },
      );
      expect(
        jsonDecode(b.readEntities(<String>[entity])[entity]!),
        <String, Object?>{'title': 'of B'},
      );
      expect(
        jsonDecode(a.readEntities(<String>[entity])[entity]!),
        <String, Object?>{'secret': 'of A'},
      );
    });

    test('the size bound counts an entity once, however many results refer '
        'to it, and removes it with the last of them', () {
      final CachePartition partition = harness.store().open(
        scopeKey: cacheKeyOf('scope'),
        userKey: cacheKeyOf('A'),
        maxSizeBytes: 300,
      );
      addTearDown(partition.close);
      final String entity = cacheKeyOf('ENTITY-BIG');
      // 102 characters of entity text, and 20 for each entry.
      final Map<String, Object?> fields = <String, Object?>{'t': 'x' * 94};
      expect(jsonEncode(fields).length, 102);
      final Map<String, Map<String, Object?>> shared =
          <String, Map<String, Object?>>{entity: fields};
      for (int i = 0; i < 9; i++) {
        expect(
          partition
              .write(
                cacheKeyOf('q$i'),
                _entry('{"a":1}', '[1,2,3,4,5,6]', at: i),
                entities: shared,
              )
              .removed,
          isEmpty,
          reason: '9 × 20 + 102 = 282 fits 300; twice the entity would not',
        );
      }
      // One more entry passes the bound: the oldest goes, the entity stays.
      final CacheWriteResult result = partition.write(
        cacheKeyOf('q9'),
        _entry('{"a":1}', '[1,2,3,4,5,6]', at: 9),
        entities: shared,
      );
      expect(result.removed, <String>[cacheKeyOf('q0')]);
      expect(partition.readEntities(<String>[entity]), hasLength(1));
      // A large entry without the entity removes every other one, and the entity with them.
      partition.write(
        cacheKeyOf('big'),
        _entry(jsonEncode('y' * 200), null, at: 20),
      );
      expect(partition.readEntities(<String>[entity]), isEmpty);
      expect(partition.read(cacheKeyOf('q9')), isNull);
    });

    test('a stream of subscribe() gets the new value of an entity that '
        'another query fetched, marked as from the cache', () async {
      final DataConnect dc = client(appWith(IdentityAuth('A')));
      transport
        ..answer('ListMovies', listMovies(), listMoviesIds)
        ..answer('GetMovie', getMovie('Alien (1979)'), getMovieIds);
      final List<QueryResult<Map<String, Object?>, Map<String, Object?>>>
      events = <QueryResult<Map<String, Object?>, Map<String, Object?>>>[];
      final StreamSubscription<Object?> subscription = ownerQuery(
        dc,
        name: 'ListMovies',
      ).subscribe().listen(events.add);
      addTearDown(subscription.cancel);
      await settle();
      expect(events.last.data, listMovies());
      expect(events.last.source, DataSource.server);

      await fetch(dc, 'GetMovie');
      await settle();
      expect(events.last.data, listMovies(title0: 'Alien (1979)'));
      expect(events.last.source, DataSource.cache);
    });
  });
}

CacheEntry _entry(String data, String? refs, {int at = 0}) =>
    CacheEntry(dataJson: data, refsJson: refs, fetchedAtMs: at, writeId: 'w');
