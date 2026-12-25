/// What two queries may share of one entity (docs/data_connect_entity_cache.md, section 2), on
/// every store and through the response decoders of both transports: only its plain scalars. A
/// list, an object without an id, and which entities stand in a relation are values of the query.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/struct_codec.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_decode.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'support/cache_harness.dart';

typedef _Json = Map<String, Object?>;

/// An object of a response that the service gives the id [id].
final class _Row {
  _Row(this.id, this.fields);

  final String id;
  final _Json fields;
}

/// [node] without its ids: the `data` of a response.
Object? _plain(Object? node) => switch (node) {
  _Row(:final _Json fields) => _plain(fields),
  final _Json map => <String, Object?>{
    for (final MapEntry<String, Object?> e in map.entries)
      e.key: _plain(e.value),
  },
  final List<Object?> list => list.map(_plain).toList(),
  _ => node,
};

/// The metadata of [node], in the shape the emulator and production send.
List<_Json> _metadata(Object? node, [List<Object> path = const <Object>[]]) {
  final List<_Json> entries = <_Json>[];
  void down(Object? child, Object segment) =>
      entries.addAll(_metadata(child, <Object>[...path, segment]));
  switch (node) {
    case _Row(:final String id, :final _Json fields):
      if (path.last is String) {
        entries.add(<String, Object?>{'path': path, 'entityId': id});
      }
      fields.forEach((String name, Object? value) => down(value, name));
    case final _Json map:
      map.forEach((String name, Object? value) => down(value, name));
    case final List<Object?> list:
      if (list.every((Object? e) => e is _Row)) {
        // An empty list has an entry without ids.
        entries.add(<String, Object?>{
          'path': path,
          'entityIds': <String>[for (final Object? e in list) (e! as _Row).id],
        });
      }
      for (int i = 0; i < list.length; i++) {
        down(list[i], i);
      }
  }
  return entries;
}

WireResponse _overRest(_Json data, List<_Json> metadata) =>
    decodeSuccessBody(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'data': data,
              'extensions': <String, Object?>{'dataConnect': metadata},
            }),
          ),
        )
        as WireResponse;

WireResponse _overGrpc(_Json data, List<_Json> metadata) {
  final ({List<EntityIdsAtPath> entries, bool malformed}) ids = decodeEntityIds(
    pb.GraphqlResponseExtensions.fromBuffer(
      pb.GraphqlResponseExtensions(
        dataConnect: <pb.DataConnectProperties>[
          for (final _Json entry in metadata)
            pb.DataConnectProperties(
              path: pb.ListValue(
                values: <pb.Value>[
                  for (final Object? segment in entry['path']! as List<Object>)
                    segment is int
                        ? pb.Value(numberValue: segment.toDouble())
                        : pb.Value(stringValue: segment! as String),
                ],
              ),
              entityId: entry['entityId'] as String?,
              entityIds: entry['entityIds'] as List<String>?,
            ),
        ],
      ).writeToBuffer(),
    ),
  );
  return WireResponse(
    data: decodeStruct(
      pb.Struct.fromBuffer(encodeStruct(data).writeToBuffer()),
    ),
    errors: const <GraphqlError>[],
    entityIds: ids.entries,
    entityIdsMalformed: ids.malformed,
  );
}

typedef _Encode = WireResponse Function(_Json data, List<_Json> metadata);

/// A transport that answers with [answer] of the operation and its variables, through [_encode].
final class _TreeTransport implements OperationTransport {
  _TreeTransport(this._encode);

  final _Encode _encode;
  late _Json Function(String name, _Json variables) answer;

  /// While it returns a future, a request waits for it with the answer of when it was sent.
  Future<void>? Function() hold = () => null;

  /// Whether a request is refused as `unauthenticated`; asked for its first attempt only.
  bool Function() refuse = () => false;

  /// Called as a refusal arrives.
  void Function() onRefused = () {};
  final Set<Object?> _refused = Set<Object?>.identity();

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
    tokens.takeHeaders(tokenUrl(kind), auth: AuthHeaderStyle.firebaseAuthToken);
    if (kind == OperationKind.mutation) {
      await hold();
      return const WireResponse(
        data: <String, Object?>{'ok': true},
        errors: <GraphqlError>[],
      );
    }
    // Both attempts of a call carry one variables object.
    if (!_refused.remove(variables) && refuse()) {
      _refused.add(variables);
      await hold();
      onRefused();
      return const WireFailure(RpcStatus.unauthenticated);
    }
    final _Json tree = answer(operationName, variables ?? <String, Object?>{});
    await hold();
    return _encode(_plain(tree)! as _Json, _metadata(tree));
  }

  @override
  Future<void> close() async {}
}

/// `author` with [fields] next to its id.
_Json _author(_Json fields) => <String, Object?>{
  'author': _Row('E-A', <String, Object?>{'id': 'a', ...fields}),
};

_Row _book(String id, [_Json more = const <String, Object?>{}]) =>
    _Row('E-$id', <String, Object?>{'id': id, ...more});

/// Two results of one entity that must not change each other.
final Map<String, (_Json, _Json)> _pairs = <String, (_Json, _Json)>{
  'a count of a relation with another variable': (
    _author(<String, Object?>{
      'n': <Object?>[
        <String, Object?>{'_count': 1},
      ],
    }),
    _author(<String, Object?>{
      'n': <Object?>[
        <String, Object?>{'_count': 3},
      ],
    }),
  ),
  'two sums under one alias': (
    _author(<String, Object?>{
      's': <Object?>[
        <String, Object?>{'total': 21},
      ],
    }),
    _author(<String, Object?>{
      's': <Object?>[
        <String, Object?>{'total': 10.5},
      ],
    }),
  ),
  'groups in another number': (
    _author(<String, Object?>{
      'g': <Object?>[
        <String, Object?>{'genre': 'x', '_count': 1},
        <String, Object?>{'genre': 'y', '_count': 2},
      ],
    }),
    _author(<String, Object?>{
      'g': <Object?>[
        <String, Object?>{'genre': 'y', '_count': 2},
      ],
    }),
  ),
  'a list of scalars': (
    _author(<String, Object?>{
      'tags': <Object?>['x', 'y'],
    }),
    _author(<String, Object?>{'tags': <Object?>[]}),
  ),
  'the relevance of another search': (
    _author(<String, Object?>{
      '_metadata': <String, Object?>{'relevance': 0.06, 'distance': null},
    }),
    _author(<String, Object?>{
      '_metadata': <String, Object?>{'relevance': 0.09, 'distance': null},
    }),
  ),
  'another selection of an object without an id': (
    _author(<String, Object?>{
      'stats': <String, Object?>{'books': 2},
    }),
    _author(<String, Object?>{
      'stats': <String, Object?>{'pages': 7},
    }),
  ),
  'an object without an id that is null for the other': (
    _author(<String, Object?>{
      'stats': <String, Object?>{'books': 2},
    }),
    _author(<String, Object?>{'stats': null}),
  ),
  'a relation that is empty with another variable': (
    _author(<String, Object?>{
      'books': <Object?>[_book('b1'), _book('b2')],
    }),
    _author(<String, Object?>{'books': <Object?>[]}),
  ),
  'one relation under one alias with other arguments': (
    _author(<String, Object?>{
      'some': <Object?>[_book('b1'), _book('b2')],
    }),
    _author(<String, Object?>{
      'some': <Object?>[_book('b2'), _book('b3')],
    }),
  ),
  'one entity at two places with other lists': (
    <String, Object?>{
      'first': _author(<String, Object?>{
        'n': <Object?>[1],
        'some': <Object?>[_book('b1')],
      })['author'],
      'second': _author(<String, Object?>{
        'n': <Object?>[2, 3],
        'some': <Object?>[],
      })['author'],
    },
    _author(<String, Object?>{
      'n': <Object?>[],
      'some': <Object?>[_book('b9')],
    }),
  ),
  'rows below a list without ids, in the other order': (
    _author(<String, Object?>{
      'credits': <Object?>[
        <String, Object?>{'role': 'x', 'book': _book('b1')},
        <String, Object?>{'role': 'y', 'book': _book('b2')},
      ],
    }),
    _author(<String, Object?>{
      'credits': <Object?>[
        <String, Object?>{'role': 'y', 'book': _book('b2')},
        <String, Object?>{'role': 'x', 'book': null},
      ],
    }),
  ),
};

/// Runs the suite on the stores of [newHarness], named [storeName] in the test names.
void entityValuesSuite(String storeName, StoreHarness Function() newHarness) {
  <String, _Encode>{'REST': _overRest, 'gRPC': _overGrpc}.forEach((
    String transportName,
    _Encode encode,
  ) {
    group('entity values on $storeName over $transportName:', () {
      late StoreHarness harness;
      late _TreeTransport transport;
      late DataConnect dc;

      setUp(() {
        harness = newHarness();
        transport = _TreeTransport(encode);
        dc = cachedClient(
          appWith(IdentityAuth('A')),
          transport,
          harness.store(),
        );
      });

      tearDown(() async {
        await dc.close();
        harness.dispose();
      });

      Future<_Json> fetch(String name, [_Json? variables]) async =>
          (await ownerQuery(
            dc,
            name: name,
            variables: variables,
          ).execute(fetchPolicy: FetchPolicy.serverOnly)).data;

      Future<_Json?> cached(String name, [_Json? variables]) async =>
          (await cachedOrNull(dc, name: name, variables: variables))?.data;

      _pairs.forEach((String what, (_Json, _Json) pair) {
        test('$what: each result keeps its own', () async {
          final Map<String, _Json> trees = <String, _Json>{
            'One': pair.$1,
            'Two': pair.$2,
          };
          transport.answer = (String name, _Json _) => trees[name]!;
          for (final List<String> order in <List<String>>[
            <String>['One', 'Two'],
            <String>['Two', 'One'],
          ]) {
            for (final String name in order) {
              expect(await fetch(name), _plain(trees[name]));
            }
            for (final String name in order) {
              expect(await cached(name), _plain(trees[name]), reason: name);
            }
          }
        });
      });

      test('a row below a list without ids is shared, and stays in its '
          'place', () async {
        _Json credits(String t1, String t2) => _author(<String, Object?>{
          'credits': <Object?>[
            <String, Object?>{
              'role': 'x',
              'book': _book('b1', <String, Object?>{'title': t1}),
            },
            <String, Object?>{
              'role': 'y',
              'book': _book('b2', <String, Object?>{'title': t2}),
            },
          ],
        });
        final Map<String, _Json> trees = <String, _Json>{
          'Credits': credits('1', '2'),
          'Book': <String, Object?>{
            'book': _book('b2', <String, Object?>{'title': 'new'}),
          },
        };
        transport.answer = (String name, _Json _) => trees[name]!;
        await fetch('Credits');
        await fetch('Book');
        expect(await cached('Credits'), _plain(credits('1', 'new')));
      });

      test('a stream gets an event for a new scalar, and none when another '
          'response changes nothing it shows', () async {
        int count = 1;
        String name = 'Ann';
        transport.answer = (String _, _Json variables) =>
            _author(<String, Object?>{
              'name': name,
              'n': <Object?>[
                <String, Object?>{'_count': count},
              ],
            });
        final List<QueryResult<_Json, _Json>> events =
            <QueryResult<_Json, _Json>>[];
        final StreamSubscription<Object?> subscription = ownerQuery(
          dc,
          name: 'Count',
          variables: <String, Object?>{'t': 1},
        ).subscribe().listen(events.add);
        addTearDown(subscription.cancel);
        await settle();
        expect(events, hasLength(1));
        count = 2;
        await fetch('Count', <String, Object?>{'t': 2});
        await settle();
        expect(events, hasLength(1));
        name = 'Bea';
        await fetch('Count', <String, Object?>{'t': 2});
        await settle();
        expect(events, hasLength(2));
        expect(events.last.source, DataSource.cache);
        expect(
          events.last.data,
          _plain(
            _author(<String, Object?>{
              'name': 'Bea',
              'n': <Object?>[
                <String, Object?>{'_count': 1},
              ],
            }),
          ),
        );
      });

      int sharedEvents = 0;
      int comparedAtEnd = 0;
      int seedsRun = 0;
      tearDownAll(() {
        if (seedsRun == 25) {
          // Not every seed has queries that share an entity.
          expect(sharedEvents, greaterThan(100));
          expect(comparedAtEnd, greaterThan(100));
        }
      });
      for (int seed = 0; seed < 25; seed++) {
        test('two instances, held answers, token refreshes, mutations and '
            'refusals: a stream never shows an older value than before, and '
            'ends at the newest (seed $seed)', () async {
          final Random random = Random(seed);
          final _Model model = _Model(random, unique: true);
          final IdentityAuth auth = IdentityAuth('A');
          final FirebaseApp app = appWith(auth);
          final CacheStore store = harness.store();
          // The client forces one token refresh a minute; here each refusal gets its own.
          Duration clock = Duration.zero;
          // Every other seed: each instance has a cache scope of its own, so that all that is
          // stored there is its own.
          final bool shared = seed.isOdd;
          final List<DataConnect> instances = <DataConnect>[
            cachedClient(
              app,
              transport,
              store,
              elapsed: () => clock,
              requestTimeout: const Duration(days: 1),
            ),
            cachedClient(
              app,
              transport,
              store,
              elapsed: () => clock,
              requestTimeout: const Duration(days: 1),
              connector: shared
                  ? cacheTestConnector
                  : const ConnectorConfig(
                      location: 'us-central1',
                      serviceId: 'svc',
                      connector: 'other',
                    ),
            ),
          ];
          final List<Completer<void>> held = <Completer<void>>[];
          bool holding = true;
          transport
            ..answer = model.answer
            ..onRefused = (() => clock += const Duration(seconds: 61))
            ..refuse = (() => holding && random.nextInt(6) == 0)
            ..hold = () {
              if (!holding || random.nextInt(3) > 0) {
                return null;
              }
              held.add(Completer<void>());
              return held.last.future;
            };

          // By instance, query and variable: what the first stream showed last.
          final Map<(int, int, int), _Json> last = <(int, int, int), _Json>{};
          final List<StreamSubscription<Object?>> streams =
              <StreamSubscription<Object?>>[];
          int events = 0;
          void subscribe(int i, int q, int v) {
            // The newest version of each value that this stream showed.
            final Map<String, int> newest = <String, int>{};
            streams.add(
              ownerQuery(
                instances[i],
                name: 'Q$q',
                variables: <String, Object?>{'v': v},
              ).subscribe().listen((QueryResult<_Json, _Json> r) {
                last[(i, q, v)] = r.data;
                events++;
                sharedEvents += r.source == DataSource.cache ? 1 : 0;
                model.versions(r.data).forEach((String slot, int version) {
                  expect(
                    version,
                    greaterThanOrEqualTo(newest[slot] ?? 0),
                    reason: 'seed $seed: $slot on stream Q$q($v) of $i',
                  );
                  newest[slot] = version;
                });
              }),
            );
          }

          for (int q = 0; q < 4; q++) {
            subscribe(0, q, 0);
            subscribe(1, q, 0);
          }
          Future<void> run(int instance, int query, int variable) => ownerQuery(
            instances[instance],
            name: 'Q$query',
            variables: <String, Object?>{'v': variable},
          ).execute(fetchPolicy: FetchPolicy.serverOnly);

          final List<Future<void>> running = <Future<void>>[];
          for (int step = 0; step < 60; step++) {
            model.change();
            switch (random.nextInt(11)) {
              case 0:
                auth.refreshToken();
              case 10:
                running.add(instances[random.nextInt(2)].executeMutation('M'));
              case 4 when step.isEven:
                subscribe(
                  random.nextInt(2),
                  random.nextInt(_Model.queries),
                  random.nextInt(_Model.variables),
                );
              case 1 || 2 || 3:
                if (held.isNotEmpty) {
                  held.removeAt(random.nextInt(held.length)).complete();
                }
              default:
                running.add(
                  run(
                    random.nextInt(2),
                    random.nextInt(_Model.queries),
                    random.nextInt(_Model.variables),
                  ),
                );
            }
            await settle();
          }
          holding = false;
          for (final Completer<void> waiting in held) {
            waiting.complete();
          }
          await Future.wait(running);
          await settle();
          if (!shared) {
            for (int i = 0; i < 2; i++) {
              final Map<String, int> stored = <String, int>{};
              for (int q = 0; q < _Model.queries; q++) {
                for (int v = 0; v < _Model.variables; v++) {
                  final QueryResult<_Json, _Json>? hit = await cachedOrNull(
                    instances[i],
                    name: 'Q$q',
                    variables: <String, Object?>{'v': v},
                  );
                  stored.addAll(model.versions(hit?.data));
                }
              }
              for (final MapEntry<(int, int, int), _Json> stream
                  in last.entries.where(
                    (MapEntry<(int, int, int), _Json> e) => e.key.$1 == i,
                  )) {
                model.versions(stream.value).forEach((String slot, int shown) {
                  comparedAtEnd++;
                  expect(
                    shown,
                    greaterThanOrEqualTo(stored[slot] ?? 0),
                    reason: 'seed $seed: $slot of ${stream.key} at the end',
                  );
                });
              }
            }
          }
          for (final (int i, int q, int v) in last.keys.toList()) {
            await run(i, q, v);
            await settle();
            expect(
              last[(i, q, v)],
              _plain(model.last),
              reason: 'Q$q($v) of $i',
            );
          }
          expect(last.length, greaterThanOrEqualTo(8));
          expect(events, greaterThan(16));
          seedsRun++;
          for (final StreamSubscription<Object?> stream in streams) {
            await stream.cancel();
          }
          for (final DataConnect instance in instances) {
            await instance.close();
          }
        });
      }

      for (int seed = 0; seed < 12; seed++) {
        test(
          'random queries over a small model: every cached result is what '
          'the query received, with the newest scalars (seed $seed)',
          () async {
            final _Model model = _Model(Random(seed));
            transport.answer = model.answer;
            final Map<(int, int), _Json> received = <(int, int), _Json>{};
            final Map<(String, String), Object?> newest =
                <(String, String), Object?>{};
            int shared = 0;
            for (int step = 0; step < 40; step++) {
              model.change();
              final int query = model.random.nextInt(_Model.queries);
              final int variable = model.random.nextInt(_Model.variables);
              _Json variables(int v) => <String, Object?>{'v': v};
              await fetch('Q$query', variables(variable));
              received[(query, variable)] = model.last;
              _collect(model.last, newest);
              for (final MapEntry<(int, int), _Json> entry
                  in received.entries) {
                final Object? expected = _newest(entry.value, newest);
                expect(
                  await cached('Q${entry.key.$1}', variables(entry.key.$2)),
                  expected,
                  reason:
                      'seed $seed, step $step: Q${entry.key} after '
                      'Q${(query, variable)}',
                );
                if (jsonEncode(expected) != jsonEncode(_plain(entry.value))) {
                  shared++;
                }
              }
            }
            expect(shared, greaterThan(0), reason: 'the test shares something');
          },
        );
      }
    });
  });
}

bool _isScalar(Object? value) =>
    value is! _Row && value is! Map && value is! List;

/// Puts the scalars of every row in [node] into [newest], by entity id and field.
void _collect(Object? node, Map<(String, String), Object?> newest) {
  switch (node) {
    case _Row(:final String id, :final _Json fields):
      fields.forEach((String name, Object? value) {
        if (_isScalar(value)) {
          newest[(id, name)] = value;
        } else {
          _collect(value, newest);
        }
      });
    case final _Json map:
      for (final Object? value in map.values) {
        _collect(value, newest);
      }
    case final List<Object?> list:
      for (final Object? value in list) {
        _collect(value, newest);
      }
  }
}

/// The data of [node] with the scalars of its rows taken from [newest].
Object? _newest(Object? node, Map<(String, String), Object?> newest) =>
    switch (node) {
      _Row(:final String id, :final _Json fields) => <String, Object?>{
        for (final MapEntry<String, Object?> e in fields.entries)
          e.key: _isScalar(e.value)
              ? newest[(id, e.key)]
              : _newest(e.value, newest),
      },
      final _Json map => <String, Object?>{
        for (final MapEntry<String, Object?> e in map.entries)
          e.key: _newest(e.value, newest),
      },
      final List<Object?> list => <Object?>[
        for (final Object? e in list) _newest(e, newest),
      ],
      _ => node,
    };

/// Three authors and six books that change, and random queries over them. An alias of a scalar
/// or of a single relation always means one field, as the compiler demands; an alias of a list
/// takes arguments, or names another aggregate, per query.
final class _Model {
  _Model(this.random, {this.unique = false}) {
    for (int i = 0; i < 3; i++) {
      authors.add(<String, Object?>{'id': 'a$i', 'name': 'n$i', 'nick': null});
    }
    for (int i = 0; i < 6; i++) {
      books.add(<String, Object?>{
        'id': 'b$i',
        'title': 't$i',
        'pages': i,
        'tags': <Object?>['x'],
        'meta': null,
        'author': random.nextInt(3),
        'editor': null,
      });
    }
    for (int i = 0; i < queries; i++) {
      _roots.add(_root());
    }
  }

  /// Whether a scalar never takes a value it had before (nor null), for [versions].
  final bool unique;

  static const int queries = 8;
  static const int variables = 2;

  final Random random;
  final List<_Json> authors = <_Json>[];
  final List<_Json> books = <_Json>[];
  final List<Object? Function(int v)> _roots = <Object? Function(int v)>[];
  late int _version = unique ? 1000 : 0;

  /// The last answer.
  late _Json last;

  _Json answer(String name, _Json arguments) => last = <String, Object?>{
    'root': _roots[int.parse(name.substring(1))](arguments['v']! as int),
  };

  bool get _maybe => random.nextBool();

  /// Changes a few values of the rows.
  void change() {
    for (int i = random.nextInt(3); i > 0; i--) {
      final String value = 'v${_version++}';
      final _Json book = books[random.nextInt(books.length)];
      final _Json author = authors[random.nextInt(authors.length)];
      switch (random.nextInt(8)) {
        case 0:
          author['name'] = value;
        case 1:
          author['nick'] = unique || _maybe ? value : null;
        case 2:
          book['title'] = value;
        case 3:
          book['pages'] = _version;
        case 4:
          book['tags'] = <Object?>[
            for (int j = random.nextInt(3); j > 0; j--) value,
          ];
        case 5:
          book['meta'] = <Object?>[
            null,
            _version,
            <String, Object?>{'k': value},
            <Object?>[value, <Object?>[]],
          ][random.nextInt(4)];
        case 6:
          book['author'] = random.nextInt(3);
        default:
          book['editor'] = _maybe ? random.nextInt(3) : null;
      }
    }
  }

  /// The version of each scalar of a row in [data] that changed since the start, by row and
  /// response field; for a [unique] model. A row without its `id` field is left out.
  Map<String, int> versions(Object? data) {
    final Map<String, int> found = <String, int>{};
    void visit(Object? node) {
      if (node is List<Object?>) {
        node.forEach(visit);
      } else if (node is _Json) {
        final Object? id = node['id'];
        node.forEach((String field, Object? value) {
          final int? version = switch (value) {
            final String text when text.startsWith('v') => int.parse(
              text.substring(1),
            ),
            final num pages when field == 'pages' && pages > 100 =>
              pages.toInt(),
            _ => null,
          };
          if (id != null && version != null) {
            found['$id.$field'] = version;
          }
          visit(value);
        });
      }
    }

    visit(data);
    return found;
  }

  Object? Function(int v) _root() {
    final Object? Function(_Json row, int v) book = _bookFields(3);
    final Object? Function(_Json row, int v) author = _authorFields(3);
    return switch (random.nextInt(4)) {
      0 => (int v) => book(books[v], v),
      1 => (int v) => author(authors[v], v),
      2 => (int v) => <Object?>[
        for (final _Json b in _some(books, v)) book(b, v),
      ],
      // Groups: rows without an id, with an entity below them.
      _ => (int v) => <Object?>[
        for (final _Json a in authors)
          <String, Object?>{
            '_count': _of(a).length + v,
            'author': author(a, v),
          },
      ],
    };
  }

  Iterable<_Json> _some(List<_Json> rows, int v) => v == 0
      ? rows.reversed.take(4)
      : rows.where((_Json b) => (b['pages']! as int).isEven);

  List<_Json> _of(_Json author) => <_Json>[
    for (final _Json b in books)
      if ('a${b['author']}' == author['id']) b,
  ];

  _Row Function(_Json row, int v) _bookFields(int depth) {
    final bool id = unique || _maybe,
        title = _maybe,
        alias = _maybe,
        pages = _maybe;
    final bool tags = _maybe, meta = _maybe, relevance = _maybe;
    final _Row Function(_Json, int)? author = depth > 0 && _maybe
        ? _authorFields(depth - 1)
        : null;
    final _Row Function(_Json, int)? editor = depth > 0 && _maybe
        ? _authorFields(depth - 1)
        : null;
    return (_Json row, int v) => _Row('E-${row['id']}', <String, Object?>{
      if (id) 'id': row['id'],
      if (author != null) 'author': author(authors[row['author']! as int], v),
      if (title) 'title': row['title'],
      if (alias) 'label': row['title'],
      if (pages) 'pages': row['pages'],
      if (tags) 'tags': row['tags'],
      if (meta) 'meta': row['meta'],
      if (relevance)
        '_metadata': <String, Object?>{'relevance': 0.5 + v, 'distance': null},
      if (editor != null)
        'editor': switch (row['editor']) {
          final int e => editor(authors[e], v),
          _ => null,
        },
    });
  }

  _Row Function(_Json row, int v) _authorFields(int depth) {
    final bool id = unique || _maybe, name = _maybe, nick = _maybe;
    final bool sums = _maybe, sumPages = _maybe, stats = _maybe;
    final bool reversed = _maybe;
    final _Row Function(_Json, int)? some = depth > 0 && _maybe
        ? _bookFields(depth - 1)
        : null;
    final _Row Function(_Json, int)? grouped = depth > 0 && _maybe
        ? _bookFields(depth - 1)
        : null;
    return (_Json row, int v) {
      final List<_Json> mine = _of(row);
      final Iterable<_Json> picked = reversed ? mine.reversed : mine;
      return _Row('E-${row['id']}', <String, Object?>{
        if (id) 'id': row['id'],
        if (some != null)
          'some': <Object?>[for (final _Json b in picked.skip(v)) some(b, v)],
        if (name) 'name': row['name'],
        if (nick) 'nick': row['nick'],
        if (sums)
          'sums': <Object?>[
            <String, Object?>{'total': sumPages ? mine.length : v},
          ],
        if (stats) 'stats': <String, Object?>{'books': mine.length * 10 + v},
        if (grouped != null)
          'groups': <Object?>[
            for (final _Json b in picked)
              <String, Object?>{'_count': v, 'book': grouped(b, v)},
          ],
      });
    };
  }
}
