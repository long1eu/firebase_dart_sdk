/// The normalised entity cache (docs/data_connect_entity_cache.md) on every store: the memory
/// store here, real SQLite files in `package:firebase_data_connect_dart_sqlite`.
///
/// The responses carry entity metadata built by hand in the shape the upstream SDKs read
/// (`extensions.dataConnect[]` with `path`, `entityId`, `entityIds`), which is the shape the
/// production kit measured (P12). What two queries may share is in `entity_values_suite.dart`.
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

  /// The next request of each name here waits, with the answer it had when it was sent, until
  /// its completer completes.
  final Map<String, Completer<void>> holds = <String, Completer<void>>{};

  /// Holds the next request of [name]; complete the result to let it answer.
  Completer<void> hold(String name) => holds[name] = Completer<void>();

  /// The next request of each name here is refused as `unauthenticated`, after its hold.
  final Set<String> refuse = <String>{};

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
    final Completer<void>? held = holds.remove(operationName);
    final bool refused = refuse.remove(operationName);
    if (held != null) {
      await held.future;
    }
    if (refused) {
      return const WireFailure(RpcStatus.unauthenticated);
    }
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
        'one entity with two values of one field in one response',
        () => expectNotStored(const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>[
            'movies',
            0,
            'director',
          ], entityId: 'ENTITY-X'),
          EntityIdsAtPath(<Object>[
            'movies',
            1,
            'director',
          ], entityId: 'ENTITY-X'),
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
        jsonDecode(b.readEntities(<String>[entity])[entity]!.json),
        <String, Object?>{'title': 'of B'},
      );
      expect(
        jsonDecode(a.readEntities(<String>[entity])[entity]!.json),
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

      // F5: a listener that joins later gets the same data, marked the same.
      final Completer<QueryResult<Map<String, Object?>, Map<String, Object?>>>
      late =
          Completer<QueryResult<Map<String, Object?>, Map<String, Object?>>>();
      final StreamSubscription<Object?> second =
          ownerQuery(dc, name: 'ListMovies').subscribe().listen((
            QueryResult<Map<String, Object?>, Map<String, Object?>> r,
          ) {
            if (!late.isCompleted) {
              late.complete(r);
            }
          });
      addTearDown(second.cancel);
      final QueryResult<Map<String, Object?>, Map<String, Object?>> replayed =
          await late.future;
      expect(replayed.data, listMovies(title0: 'Alien (1979)'));
      expect(replayed.source, DataSource.cache);
    });

    // F1 of the review of 2026-12-08: a response that started before a mutation, a token event
    // or a later request must not move an entity back under a result that is fresh after it.
    for (final String straddle in <String>[
      'mutation',
      'token event',
      'later request',
    ]) {
      test('an entity is never moved back by a response that started before a '
          '$straddle: nothing of that response is stored', () async {
        final IdentityAuth auth = IdentityAuth('A');
        final DataConnect dc = client(appWith(auth));
        transport
          ..answer('ListMovies', listMovies(), listMoviesIds)
          ..answer('GetMovie', getMovie('old'), getMovieIds)
          ..answer('Rename', <String, Object?>{'ok': true});
        await fetch(dc, 'ListMovies');
        final Completer<void> held = transport.hold('GetMovie');
        final Future<Map<String, Object?>> straddling = fetch(dc, 'GetMovie');
        await settle();
        switch (straddle) {
          case 'mutation':
            await dc.executeMutation('Rename');
          case 'token event':
            auth.refreshToken();
          default:
            break;
        }
        transport.answer(
          'ListMovies',
          listMovies(title0: 'new'),
          listMoviesIds,
        );
        await fetch(dc, 'ListMovies');
        held.complete();
        expect(await straddling, getMovie('old'), reason: 'the caller gets it');

        final int sent = transport.count;
        final QueryResult<Map<String, Object?>, Map<String, Object?>> answer =
            await ownerQuery(dc, name: 'ListMovies').execute();
        expect(answer.source, DataSource.cache);
        expect(answer.data, listMovies(title0: 'new'));
        expect(transport.count, sent);
        expect(await cached(dc, 'GetMovie'), isNull);
      });
    }

    test('two selections of an inline object of one entity: each result '
        'keeps its own', () async {
      final DataConnect dc = client(appWith(IdentityAuth('A')));
      const List<EntityIdsAtPath> ids = <EntityIdsAtPath>[
        EntityIdsAtPath(<Object>['movie'], entityId: 'ENTITY-MOVIE-1'),
      ];
      transport
        ..answer('Views', <String, Object?>{
          'movie': <String, Object?>{
            'id': 'm1',
            'stats': <String, Object?>{'views': 10},
          },
        }, ids)
        ..answer('Likes', <String, Object?>{
          'movie': <String, Object?>{
            'id': 'm1',
            'stats': <String, Object?>{'likes': 3},
          },
        }, ids);
      await fetch(dc, 'Views');
      await fetch(dc, 'Likes');
      expect(await cached(dc, 'Views'), <String, Object?>{
        'movie': <String, Object?>{
          'id': 'm1',
          'stats': <String, Object?>{'views': 10},
        },
      });
      expect(await cached(dc, 'Likes'), <String, Object?>{
        'movie': <String, Object?>{
          'id': 'm1',
          'stats': <String, Object?>{'likes': 3},
        },
      });
    });

    // F3 of the review: the bound holds on what is stored, entity fields included.
    test('the size bound holds when one entity gathers the fields of results '
        'that were removed', () {
      final CachePartition partition = harness.store().open(
        scopeKey: cacheKeyOf('scope'),
        userKey: cacheKeyOf('A'),
        maxSizeBytes: 300,
      );
      addTearDown(partition.close);
      final String entity = cacheKeyOf('ENTITY-WIDE');
      for (int i = 0; i < 8; i++) {
        partition.write(
          cacheKeyOf('q$i'),
          _entry('{}', null, at: i),
          entities: <String, Map<String, Object?>>{
            entity: <String, Object?>{'f$i': 'x' * 54},
          },
        );
        final int size = <String>[
          for (final List<String> texts in harness.dump().values) ...texts,
        ].fold(0, (int sum, String text) => sum + text.length);
        expect(size, lessThanOrEqualTo(300), reason: 'after write $i');
        expect(
          jsonDecode(partition.readEntities(<String>[entity])[entity]!.json),
          containsPair('f$i', 'x' * 54),
        );
      }
    });

    // R1 of the re-check: an inline list belongs to its result, so its rows keep their places.
    test('a row of an inline list of an entity never pairs with an entity of '
        'another response', () async {
      final DataConnect dc = client(appWith(IdentityAuth('A')));
      final Map<String, Object?> credits = <String, Object?>{
        'movie': <String, Object?>{
          'id': 'm1',
          'credits': <Object?>[
            <String, Object?>{
              'role': 'director',
              'person': <String, Object?>{'id': 'p1', 'name': 'Scott'},
            },
            <String, Object?>{
              'role': 'actor',
              'person': <String, Object?>{'id': 'p2', 'name': 'Weaver'},
            },
          ],
        },
      };
      transport
        ..answer('Credits', credits, const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['movie'], entityId: 'ENTITY-MOVIE-1'),
          EntityIdsAtPath(<Object>[
            'movie',
            'credits',
            0,
            'person',
          ], entityId: 'ENTITY-PERSON-1'),
          EntityIdsAtPath(<Object>[
            'movie',
            'credits',
            1,
            'person',
          ], entityId: 'ENTITY-PERSON-2'),
        ])
        // The same movie, its credits in the other order and without the persons.
        ..answer(
          'Roles',
          <String, Object?>{
            'movie': <String, Object?>{
              'id': 'm1',
              'credits': <Object?>[
                <String, Object?>{'role': 'actor'},
                <String, Object?>{'role': 'director'},
              ],
            },
          },
          const <EntityIdsAtPath>[
            EntityIdsAtPath(<Object>['movie'], entityId: 'ENTITY-MOVIE-1'),
          ],
        );
      await fetch(dc, 'Credits');
      expect(await cached(dc, 'Credits'), credits);
      await fetch(dc, 'Roles');
      expect(
        await cached(dc, 'Credits'),
        credits,
        reason: 'never {role: actor, person: Scott}',
      );
    });

    // R2 of the re-check: another writer may end the freshness of a result here, never make
    // its data fresh.
    group('two instances of one user on one store:', () {
      test('an entity another instance wrote makes a result here not fresh; '
          'cacheOnly still answers', () async {
        final FirebaseApp app = appWith(IdentityAuth('A'));
        final DataConnect one = client(app);
        final DataConnect two = client(app);
        transport
          ..answer('GetMovie', getMovie('one'), getMovieIds)
          ..answer('ListMovies', listMovies(title0: 'two'), listMoviesIds);
        await fetch(one, 'GetMovie');
        final int before = transport.count;
        expect(
          (await ownerQuery(one, name: 'GetMovie').execute()).source,
          DataSource.cache,
          reason: 'fresh while only this instance wrote its entity',
        );
        expect(transport.count, before);

        await fetch(two, 'ListMovies');
        final QueryResult<Map<String, Object?>, Map<String, Object?>> answer =
            await ownerQuery(one, name: 'GetMovie').execute();
        expect(answer.source, DataSource.server);
        expect(transport.count, before + 2);
        expect(await cached(one, 'GetMovie'), isNotNull);
      });

      test('a response of another instance that started before a mutation '
          'here never shows in a result fresh here', () async {
        final FirebaseApp app = appWith(IdentityAuth('A'));
        final DataConnect one = client(app);
        final DataConnect two = client(app);
        transport
          ..answer('ListMovies', listMovies(title0: 'old'), listMoviesIds)
          ..answer('GetMovie', getMovie('new'), getMovieIds)
          ..answer('Rename', <String, Object?>{'ok': true});
        final Completer<void> held = transport.hold('ListMovies');
        final Future<Map<String, Object?>> straddling = fetch(
          two,
          'ListMovies',
        );
        await settle();
        await one.executeMutation('Rename');
        await fetch(one, 'GetMovie');
        held.complete();
        await straddling;

        final int sent = transport.count;
        final QueryResult<Map<String, Object?>, Map<String, Object?>> answer =
            await ownerQuery(one, name: 'GetMovie').execute();
        expect(answer.source, DataSource.server);
        expect(answer.data, getMovie('new'));
        expect(transport.count, sent + 1);
      });
    });

    // T1 of the final re-check: a later write of this instance does not adopt the fields
    // another writer left in an entity.
    test('a write here after another writer replaces the entity: a result '
        'here that needs the other writer\'s fields asks the server', () async {
      final FirebaseApp app = appWith(IdentityAuth('A'));
      final DataConnect one = client(app);
      final DataConnect two = client(app);
      transport
        ..answer('ListMovies', listMovies(title0: 'old'), listMoviesIds)
        ..answer('GetMovie', getMovie('new'), getMovieIds)
        ..answer('Rename', <String, Object?>{'ok': true})
        ..answer('Rating', <String, Object?>{
          'movie': <String, Object?>{'id': 'm1', 'rating': 9},
        }, getMovieIds);
      final Completer<void> held = transport.hold('ListMovies');
      final Future<Map<String, Object?>> straddling = fetch(two, 'ListMovies');
      await settle();
      await one.executeMutation('Rename');
      await fetch(one, 'GetMovie');
      held.complete();
      await straddling;
      await fetch(one, 'Rating');

      final int sent = transport.count;
      final QueryResult<Map<String, Object?>, Map<String, Object?>> answer =
          await ownerQuery(one, name: 'GetMovie').execute();
      expect(answer.source, DataSource.server);
      expect(answer.data, getMovie('new'));
      expect(transport.count, sent + 1);
    });

    group('review of 2026-12-25:', () {
      /// The titles of movie 1 that the stream of [name] on [dc] showed.
      List<Object?> titles(DataConnect dc, String name) {
        final List<Object?> shown = <Object?>[];
        final StreamSubscription<Object?> subscription =
            ownerQuery(dc, name: name).subscribe().listen((
              QueryResult<Map<String, Object?>, Map<String, Object?>> r,
            ) {
              final Object? movie =
                  r.data['movie'] ?? (r.data['movies']! as List<Object?>).first;
              shown.add((movie! as Map<String, Object?>)['title']);
            });
        addTearDown(subscription.cancel);
        return shown;
      }

      Map<String, Object?> director(String name) => <String, Object?>{
        'director': <String, Object?>{'id': 'd1', 'name': name},
      };
      const List<EntityIdsAtPath> directorIds = <EntityIdsAtPath>[
        EntityIdsAtPath(<Object>['director'], entityId: 'ENTITY-DIR-1'),
      ];

      test('a stream does not go back to the value another instance wrote '
          'late', () async {
        final FirebaseApp app = appWith(IdentityAuth('A'));
        final DataConnect one = client(app);
        final DataConnect two = client(app);
        transport.answer('GetMovie', getMovie('OLD'), getMovieIds);
        final Completer<void> held = transport.hold('GetMovie');
        final Future<Object?> late = fetch(two, 'GetMovie');
        await settle();
        transport
          ..answer('ListMovies', listMovies(title0: 'NEW'), listMoviesIds)
          ..answer('Director', director('Ridley'), directorIds);
        final List<Object?> shown = titles(one, 'ListMovies');
        await settle();
        expect(shown, <Object?>['NEW']);
        held.complete();
        await late;
        await fetch(one, 'Director');
        await settle();
        expect(shown, isNot(contains('OLD')));
      });

      test('an answer that a token refresh of the same user overtook is '
          'stored, and is not fresh', () async {
        final IdentityAuth auth = IdentityAuth('A');
        final DataConnect dc = client(appWith(auth));
        transport.answer('GetMovie', getMovie('1'), getMovieIds);
        await fetch(dc, 'GetMovie');
        transport.answer('GetMovie', getMovie('2'), getMovieIds);
        final Completer<void> held = transport.hold('GetMovie');
        final Future<Object?> straddling = fetch(dc, 'GetMovie');
        await settle();
        auth.refreshToken();
        held.complete();
        await straddling;
        expect(await cached(dc, 'GetMovie'), getMovie('2'));
        expect(
          (await ownerQuery(dc, name: 'GetMovie').execute()).source,
          DataSource.server,
        );
      });

      for (final String overtaking in <String>[
        'a mutation',
        'a mutation and a token refresh',
        'a later request after a token refresh',
      ]) {
        test('an answer that $overtaking overtook is not stored; the older '
            'entry stays for cacheOnly and is not fresh', () async {
          final IdentityAuth auth = IdentityAuth('A');
          final DataConnect dc = client(appWith(auth));
          transport
            ..answer('GetMovie', getMovie('1'), getMovieIds)
            ..answer('Rename', <String, Object?>{'ok': true});
          await fetch(dc, 'GetMovie');
          transport.answer('GetMovie', getMovie('2'), getMovieIds);
          final Completer<void> held = transport.hold('GetMovie');
          final Future<Object?> straddling = fetch(dc, 'GetMovie');
          await settle();
          String expected = '1';
          if (overtaking.contains('mutation')) {
            await dc.executeMutation('Rename');
          }
          if (overtaking.contains('refresh')) {
            auth.refreshToken();
          }
          if (overtaking.contains('later')) {
            expected = '3';
            transport.answer(
              'ListMovies',
              listMovies(title0: expected),
              listMoviesIds,
            );
            await fetch(dc, 'ListMovies');
          }
          held.complete();
          expect(await straddling, getMovie('2'));
          expect(await cached(dc, 'GetMovie'), getMovie(expected));
          expect(
            (await ownerQuery(dc, name: 'GetMovie').execute()).source,
            DataSource.server,
          );
        });
      }

      for (final List<String?> users in <List<String?>>[
        <String?>[null],
        <String?>['B'],
        <String?>[null, 'A'],
        <String?>['B', 'A'],
      ]) {
        test('an answer that ${users.join(' and ')} overtook is stored for '
            'nobody, with a token refresh before and after too', () async {
          final IdentityAuth auth = IdentityAuth('A');
          final DataConnect dc = client(appWith(auth));
          transport.answer('GetMovie', getMovie('of A'), getMovieIds);
          await fetch(dc, 'GetMovie');
          final Completer<void> held = transport.hold('GetMovie');
          final Future<Object?> straddling = fetch(dc, 'GetMovie');
          await settle();
          auth.refreshToken();
          for (final String? user in users) {
            auth.become(user);
          }
          auth.refreshToken();
          held.complete();
          await straddling;
          expect(await cached(dc, 'GetMovie'), isNull);
          expect(stored(), isEmpty);
        });
      }

      test('without a user id a token event counts like a mutation: the '
          'overtaken answer is not stored', () async {
        final IdentityAuth auth = IdentityAuth(null);
        final DataConnect dc = client(appWith(auth));
        transport.answer('GetMovie', getMovie('1'), getMovieIds);
        await fetch(dc, 'GetMovie');
        transport.answer('GetMovie', getMovie('2'), getMovieIds);
        final Completer<void> held = transport.hold('GetMovie');
        final Future<Object?> straddling = fetch(dc, 'GetMovie');
        await settle();
        auth.refreshToken();
        held.complete();
        await straddling;
        expect(await cached(dc, 'GetMovie'), getMovie('1'));
      });

      test('after a token refresh a stream still gets the newer value of an '
          'entity; a listener that joins gets no replay', () async {
        final IdentityAuth auth = IdentityAuth('A');
        final DataConnect dc = client(appWith(auth));
        transport
          ..answer('ListMovies', listMovies(title0: '1'), listMoviesIds)
          ..answer('GetMovie', getMovie('2'), getMovieIds);
        final List<Object?> shown = titles(dc, 'ListMovies');
        await settle();
        auth.refreshToken();
        final List<Object?> joined = titles(dc, 'ListMovies');
        await settle();
        expect(joined, isEmpty);
        await fetch(dc, 'GetMovie');
        await settle();
        expect(shown, <Object?>['1', '2']);
        auth
          ..become(null)
          ..become('A');
        transport.answer('GetMovie', getMovie('3'), getMovieIds);
        await fetch(dc, 'GetMovie');
        await settle();
        expect(shown, <Object?>['1', '2'], reason: 'not after a sign-out');
      });

      test('an answer of its own query that a later request overtook brings a '
          'stream its lists and other fields, not the older scalar', () async {
        final DataConnect dc = client(appWith(IdentityAuth('A')));
        Map<String, Object?> movie(String title, String genre, int count) =>
            <String, Object?>{
              'movie': <String, Object?>{
                'id': 'm1',
                'title': title,
                'genre': genre,
                'n': <Object?>[count],
              },
            };
        transport
          ..answer('Movie', movie('1', 'a', 1), getMovieIds)
          ..answer('GetMovie', getMovie('3'), getMovieIds);
        final List<Object?> events = <Object?>[];
        final StreamSubscription<Object?> subscription =
            ownerQuery(dc, name: 'Movie').subscribe().listen(
              (QueryResult<Map<String, Object?>, Map<String, Object?>> r) =>
                  events.add(r.data),
            );
        addTearDown(subscription.cancel);
        await settle();
        transport.answer('Movie', movie('2', 'b', 2), getMovieIds);
        final Completer<void> held = transport.hold('Movie');
        final Future<Object?> own = fetch(dc, 'Movie');
        await settle();
        await fetch(dc, 'GetMovie');
        held.complete();
        expect(await own, movie('2', 'b', 2), reason: 'the caller gets it');
        await settle();
        expect(events, <Object?>[
          movie('1', 'a', 1),
          movie('3', 'a', 1),
          movie('3', 'b', 2),
        ]);
      });

      for (final String during in <String>[
        'the answer of a later request',
        'a mutation',
        'a mutation, a token refresh and the answer of a later request',
      ]) {
        test('a stream whose first answer arrives after $during still gets '
            'every newer value', () async {
          final IdentityAuth auth = IdentityAuth('A');
          final DataConnect dc = client(appWith(auth));
          transport
            ..answer('ListMovies', listMovies(title0: '1'), listMoviesIds)
            ..answer('Rename', <String, Object?>{'ok': true});
          final Completer<void> held = transport.hold('ListMovies');
          final List<Object?> shown = titles(dc, 'ListMovies');
          await settle();
          if (during.contains('mutation')) {
            await dc.executeMutation('Rename');
          }
          if (during.contains('refresh')) {
            auth.refreshToken();
          }
          final bool later = during.contains('later');
          if (later) {
            transport.answer('GetMovie', getMovie('2'), getMovieIds);
            await fetch(dc, 'GetMovie');
          }
          held.complete();
          await settle();
          expect(shown, <Object?>[if (later) '2' else '1']);
          expect(await cached(dc, 'ListMovies'), isNull, reason: 'not stored');
          for (final String title in <String>['3', '4']) {
            transport.answer('GetMovie', getMovie(title), getMovieIds);
            await fetch(dc, 'GetMovie');
          }
          await settle();
          expect(shown, <Object?>[if (later) '2' else '1', '3', '4']);
          expect(await cached(dc, 'GetMovie'), getMovie('4'));
        });
      }

      test('an answer that was not stored gets nothing newer after a '
          'sign-out, also when the user is back', () async {
        final IdentityAuth auth = IdentityAuth('A');
        final DataConnect dc = client(appWith(auth));
        transport
          ..answer('ListMovies', listMovies(title0: '1'), listMoviesIds)
          ..answer('GetMovie', getMovie('2'), getMovieIds);
        final Completer<void> held = transport.hold('ListMovies');
        final List<Object?> shown = titles(dc, 'ListMovies');
        await settle();
        await fetch(dc, 'GetMovie');
        held.complete();
        await settle();
        expect(shown, <Object?>['2']);
        for (final String? user in <String?>[null, 'B', 'A']) {
          auth.become(user);
          transport.answer('GetMovie', getMovie('of $user'), getMovieIds);
          await fetch(dc, 'GetMovie');
        }
        await settle();
        expect(shown, <Object?>['2']);
      });

      test('the answer of an attempt sent again after a refusal is newer than '
          'what arrived before that attempt', () async {
        final DataConnect dc = client(appWith(IdentityAuth('A')));
        transport
          ..answer('ListMovies', listMovies(title0: '0'), listMoviesIds)
          ..answer('GetMovie', getMovie('1'), getMovieIds);
        final List<Object?> shown = titles(dc, 'ListMovies');
        await settle();
        transport.refuse.add('ListMovies');
        final Completer<void> held = transport.hold('ListMovies');
        final Future<Object?> own = fetch(dc, 'ListMovies');
        await settle();
        await fetch(dc, 'GetMovie');
        transport.answer('ListMovies', listMovies(title0: '2'), listMoviesIds);
        held.complete();
        expect(await own, listMovies(title0: '2'));
        await settle();
        expect(shown, <Object?>['0', '1', '2']);
        expect(await cached(dc, 'GetMovie'), getMovie('2'));
      });

      test('a refused request that a change of user and back overtook does '
          'not reach the streams with its second attempt', () async {
        final IdentityAuth auth = IdentityAuth('A');
        final DataConnect dc = client(appWith(auth));
        transport.answer('ListMovies', listMovies(title0: '1'), listMoviesIds);
        final List<Object?> shown = titles(dc, 'ListMovies');
        await settle();
        transport.refuse.add('ListMovies');
        final Completer<void> held = transport.hold('ListMovies');
        final Future<Object?> own = fetch(dc, 'ListMovies');
        await settle();
        auth
          ..become('B')
          ..become('A');
        transport.answer('ListMovies', listMovies(title0: '2'), listMoviesIds);
        held.complete();
        await own;
        await settle();
        expect(shown, <Object?>['1']);
        expect(await cached(dc, 'ListMovies'), isNull);
      });

      test('an answer with two scalars in one field of an entity does not take '
          'a stream back, and the stream gets newer values after it', () async {
        final DataConnect dc = client(appWith(IdentityAuth('A')));
        Map<String, Object?> two(String a, String b) => <String, Object?>{
          'movie': <String, Object?>{'id': 'm1', 'title': a},
          'again': <String, Object?>{'id': 'm1', 'title': b},
        };
        const List<EntityIdsAtPath> ids = <EntityIdsAtPath>[
          ...getMovieIds,
          EntityIdsAtPath(<Object>['again'], entityId: 'ENTITY-MOVIE-1'),
        ];
        transport
          ..answer('Two', two('0', '0'), ids)
          ..answer('GetMovie', getMovie('5'), getMovieIds);
        final List<Object?> events = <Object?>[];
        final StreamSubscription<Object?> subscription =
            ownerQuery(dc, name: 'Two').subscribe().listen(
              (QueryResult<Map<String, Object?>, Map<String, Object?>> r) =>
                  events.add(r.data),
            );
        addTearDown(subscription.cancel);
        await settle();
        transport.answer('Two', two('1', '2'), ids);
        final Completer<void> held = transport.hold('Two');
        final Future<Object?> own = fetch(dc, 'Two');
        await settle();
        await fetch(dc, 'GetMovie');
        held.complete();
        expect(await own, two('1', '2'), reason: 'the caller gets it');
        await settle();
        transport.answer('GetMovie', getMovie('6'), getMovieIds);
        await fetch(dc, 'GetMovie');
        await settle();
        expect(events, <Object?>[
          two('0', '0'),
          two('5', '5'),
          two('5', '5'),
          two('6', '6'),
        ]);
      });

      test('a listener that joins after a token refresh gets nothing of the '
          'token before, also not with a newer value', () async {
        final IdentityAuth auth = IdentityAuth('A');
        final DataConnect dc = client(appWith(auth));
        transport
          ..answer('ListMovies', listMovies(title0: '1'), listMoviesIds)
          ..answer('GetMovie', getMovie('2'), getMovieIds);
        final List<Object?> shown = titles(dc, 'ListMovies');
        await settle();
        auth.refreshToken();
        final List<Object?> joined = titles(dc, 'ListMovies');
        await fetch(dc, 'GetMovie');
        await settle();
        expect(shown, <Object?>['1', '2']);
        expect(joined, isEmpty);
        transport.answer('ListMovies', listMovies(title0: '3'), listMoviesIds);
        await fetch(dc, 'ListMovies');
        transport.answer('GetMovie', getMovie('4'), getMovieIds);
        await fetch(dc, 'GetMovie');
        await settle();
        expect(shown, <Object?>['1', '2', '3', '4']);
        expect(joined, <Object?>['3', '4']);
      });
    });

    // F4 of the review: a provider without a user that gets a token is not "nobody".
    test('a stream shown to a caller without a token gets nothing more once '
        'that provider holds a token', () async {
      final _TokenLater auth = _TokenLater();
      final DataConnect dc = client(appWith(auth));
      transport
        ..answer('ListMovies', listMovies(), listMoviesIds)
        ..answer('GetMovie', getMovie('Alien (1979)'), getMovieIds);
      final List<Object?> events = <Object?>[];
      final StreamSubscription<Object?> subscription = ownerQuery(
        dc,
        name: 'ListMovies',
      ).subscribe().listen(events.add);
      addTearDown(subscription.cancel);
      await settle();
      final int shown = events.length;
      expect(shown, greaterThan(0));

      final Completer<void> held = transport.hold('GetMovie');
      final Future<Map<String, Object?>> inFlight = fetch(dc, 'GetMovie');
      await settle();
      auth.giveToken();
      held.complete();
      await inFlight;
      await settle();
      expect(events, hasLength(shown));
    });
  });
}

/// A provider without a user id that has no token until [giveToken] (a service account that
/// signs in later).
final class _TokenLater extends AuthTokenProvider {
  String _token = '';
  final StreamController<AuthTokenChange> _changes =
      StreamController<AuthTokenChange>.broadcast(sync: true);

  @override
  String? get uid => null;

  void giveToken() {
    _token = 'opaque.account.0';
    _changes.add(AuthTokenChange(_token));
  }

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult(_token);

  @override
  Stream<AuthTokenChange> get onTokenChanged => _changes.stream;
}

CacheEntry _entry(String data, String? refs, {int at = 0}) =>
    CacheEntry(dataJson: data, refsJson: refs, fetchedAtMs: at, writeId: 'w');
