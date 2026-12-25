// Cutting entities out of a result and putting them back, and reading the entity metadata of a
// response on both transports (docs/data_connect_entity_cache.md, sections 1, 2 and 5).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_data_connect_dart/src/cache/entities.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/struct_codec.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_decode.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:test/test.dart';

import 'entity_suite.dart';

String _key(String id) => 'key-of-$id';

/// [data] cut and rebuilt from the entities it was cut into.
Map<String, Object?>? _roundTrip(
  Map<String, Object?> data,
  List<EntityIdsAtPath> ids,
) {
  final NormalisedResult normalised = normaliseResult(data, ids, _key)!;
  // Through JSON, as a store keeps them.
  final Map<String, Object?> skeleton =
      jsonDecode(jsonEncode(normalised.skeleton)) as Map<String, Object?>;
  final List<Object?> refs =
      jsonDecode(jsonEncode(normalised.refs)) as List<Object?>;
  return rebuildResult(skeleton, refs, normalised.entities);
}

/// One entity at two places, with [first] and [second] in one field.
Map<String, Object?> _twice(Object? first, Object? second) => <String, Object?>{
  'a': <String, Object?>{'x': first},
  'b': <String, Object?>{'x': second},
};

const List<EntityIdsAtPath> _twiceIds = <EntityIdsAtPath>[
  EntityIdsAtPath(<Object>['a'], entityId: 'E'),
  EntityIdsAtPath(<Object>['b'], entityId: 'E'),
];

void main() {
  group('normalising', () {
    test('production-shaped metadata: a list of entities and an entity in '
        'each, cut out and put back as they arrived', () {
      final NormalisedResult normalised = normaliseResult(
        listMovies(),
        listMoviesIds,
        _key,
      )!;
      expect(normalised.skeleton, <String, Object?>{
        'movies': <Object?>[
          for (int i = 0; i < 2; i++)
            <String, Object?>{
              'id': null,
              'title': null,
              'director': <String, Object?>{'id': null, 'name': null},
            },
        ],
        'total': 2,
      });
      expect(normalised.entities, <String, Object?>{
        'key-of-ENTITY-MOVIE-1': <String, Object?>{
          'id': 'm1',
          'title': 'Alien',
        },
        'key-of-ENTITY-MOVIE-2': <String, Object?>{'id': 'm2', 'title': 'Heat'},
        'key-of-ENTITY-DIR-1': <String, Object?>{'id': 'd1', 'name': 'Scott'},
        'key-of-ENTITY-DIR-2': <String, Object?>{'id': 'd2', 'name': 'Mann'},
      });
      expect(_roundTrip(listMovies(), listMoviesIds), listMovies());
    });

    test('a list with an element without an id stays inline whole; its '
        'objects are still searched', () {
      final Map<String, Object?> data = <String, Object?>{
        'items': <Object?>[
          <String, Object?>{
            'a': 1,
            'inner': <String, Object?>{'b': 2},
          },
          <String, Object?>{'a': 3},
        ],
      };
      final NormalisedResult normalised = normaliseResult(
        data,
        const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['items', 0], entityId: 'E0'),
          EntityIdsAtPath(<Object>['items', 0, 'inner'], entityId: 'E-INNER'),
        ],
        _key,
      )!;
      expect(normalised.entities.keys, <String>['key-of-E-INNER']);
      expect(
        (normalised.skeleton['items']! as List<Object?>).first,
        <String, Object?>{
          'a': 1,
          'inner': <String, Object?>{'b': null},
        },
      );
      expect(
        _roundTrip(data, const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['items', 0], entityId: 'E0'),
          EntityIdsAtPath(<Object>['items', 0, 'inner'], entityId: 'E-INNER'),
        ]),
        data,
      );
    });

    test('an entry at the root is skipped, as on Android: the result is '
        'stored whole', () {
      expect(
        normaliseResult(listMovies(), const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>[], entityId: 'ROOT'),
        ], _key),
        isNull,
      );
      expect(
        normaliseResult(listMovies(), const <EntityIdsAtPath>[], _key),
        isNull,
      );
    });

    test('an entity at two places of one response has the fields of both, '
        'and each place gets back only its own', () {
      final Map<String, Object?> data = <String, Object?>{
        'a': <String, Object?>{'id': 1, 'x': 'one'},
        'b': <String, Object?>{'id': 1, 'y': 'two'},
      };
      const List<EntityIdsAtPath> ids = <EntityIdsAtPath>[
        EntityIdsAtPath(<Object>['a'], entityId: 'E'),
        EntityIdsAtPath(<Object>['b'], entityId: 'E'),
      ];
      expect(normaliseResult(data, ids, _key)!.entities, <String, Object?>{
        'key-of-E': <String, Object?>{'id': 1, 'x': 'one', 'y': 'two'},
      });
      expect(_roundTrip(data, ids), data);
    });

    test('one entity at two places with different scalars in one field is an '
        'EntityMismatch', () {
      for (final (Object? first, Object? second) in <(Object?, Object?)>[
        ('a', 'b'),
        (1, 2),
        (null, 'a'),
      ]) {
        expect(
          () => normaliseResult(_twice(first, second), _twiceIds, _key),
          throwsA(isA<EntityMismatch>()),
          reason: '$first and $second',
        );
      }
    });

    test('one entity at two places with different lists or objects: each '
        'place keeps its own', () {
      for (final (Object? first, Object? second) in <(Object?, Object?)>[
        (<Object?>[1], <Object?>[1, 2]),
        (<Object?>[], <Object?>[null]),
        (<String, Object?>{'v': 1}, <String, Object?>{'v': 2}),
        (<String, Object?>{'v': 1}, <String, Object?>{'w': 1}),
        (null, <String, Object?>{}),
        (5, <Object?>[5]),
      ]) {
        final Map<String, Object?> data = _twice(first, second);
        expect(_roundTrip(data, _twiceIds), data);
      }
    });

    test('a rebuilt result has the key order it arrived in', () {
      expect(
        jsonEncode(_roundTrip(listMovies(), listMoviesIds)),
        jsonEncode(listMovies()),
      );
    });

    test('an entity met twice is two copies after a rebuild', () {
      final Map<String, Object?> data = <String, Object?>{
        'a': <String, Object?>{
          'n': <String, Object?>{'v': 1},
        },
        'b': <String, Object?>{
          'n': <String, Object?>{'v': 1},
        },
      };
      final Map<String, Object?> rebuilt = _roundTrip(
        data,
        const <EntityIdsAtPath>[
          EntityIdsAtPath(<Object>['a'], entityId: 'E'),
          EntityIdsAtPath(<Object>['b'], entityId: 'E'),
        ],
      )!;
      ((rebuilt['a']! as Map<String, Object?>)['n']!
              as Map<String, Object?>)['v'] =
          2;
      expect(
        ((rebuilt['b']! as Map<String, Object?>)['n']!
            as Map<String, Object?>)['v'],
        1,
      );
    });

    group('metadata that does not fit is an EntityMismatch:', () {
      final Map<String, List<EntityIdsAtPath>> cases =
          <String, List<EntityIdsAtPath>>{
            'a path to nothing': const <EntityIdsAtPath>[
              EntityIdsAtPath(<Object>['nothing'], entityId: 'E'),
            ],
            'an index past the end': const <EntityIdsAtPath>[
              EntityIdsAtPath(<Object>['movies', 2], entityId: 'E'),
            ],
            'an entityId at a scalar': const <EntityIdsAtPath>[
              EntityIdsAtPath(<Object>['total'], entityId: 'E'),
            ],
            'an entityId at a list': const <EntityIdsAtPath>[
              EntityIdsAtPath(<Object>['movies'], entityId: 'E'),
            ],
            'entityIds at an object': const <EntityIdsAtPath>[
              EntityIdsAtPath(<Object>['movies', 0], entityIds: <String>['E']),
            ],
            'entityIds of another length': const <EntityIdsAtPath>[
              EntityIdsAtPath(
                <Object>['movies'],
                entityIds: <String>['E1', 'E2', 'E3'],
              ),
            ],
            'two entries for one path': const <EntityIdsAtPath>[
              EntityIdsAtPath(<Object>['movies', 1], entityId: 'E'),
              EntityIdsAtPath(
                <Object>['movies'],
                entityIds: <String>['E1', 'E2'],
              ),
            ],
          };
      cases.forEach((String name, List<EntityIdsAtPath> ids) {
        test(name, () {
          expect(
            () => normaliseResult(listMovies(), ids, _key),
            throwsA(isA<EntityMismatch>()),
          );
        });
      });

      test('entityIds at a list with an element that is not an object', () {
        expect(
          () => normaliseResult(
            <String, Object?>{
              'l': <Object?>[<String, Object?>{}, 'text'],
            },
            const <EntityIdsAtPath>[
              EntityIdsAtPath(<Object>['l'], entityIds: <String>['E1', 'E2']),
            ],
            _key,
          ),
          throwsA(isA<EntityMismatch>()),
        );
      });
    });
  });

  group('rebuilding', () {
    final NormalisedResult normalised = normaliseResult(
      listMovies(),
      listMoviesIds,
      _key,
    )!;

    test('a missing entity is a miss', () {
      final Map<String, Map<String, Object?>> entities =
          Map<String, Map<String, Object?>>.of(normalised.entities)
            ..remove('key-of-ENTITY-DIR-2');
      expect(
        rebuildResult(normalised.skeleton, normalised.refs, entities),
        isNull,
      );
    });

    test('an entity without a field the result received is a miss', () {
      final Map<String, Map<String, Object?>> entities =
          Map<String, Map<String, Object?>>.of(normalised.entities)
            ..['key-of-ENTITY-MOVIE-1'] = <String, Object?>{'id': 'm1'};
      expect(
        rebuildResult(normalised.skeleton, normalised.refs, entities),
        isNull,
      );
    });

    group('only the scalars the result received are read from the entity:', () {
      final Map<String, Object?> data = <String, Object?>{
        'movie': <String, Object?>{
          'id': 'm1',
          'stats': <String, Object?>{'views': 10},
          'actors': <Object?>[
            <String, Object?>{'name': 'Weaver'},
            <String, Object?>{'name': 'Holm'},
          ],
        },
      };
      const List<EntityIdsAtPath> ids = <EntityIdsAtPath>[
        EntityIdsAtPath(<Object>['movie'], entityId: 'M'),
      ];
      final NormalisedResult cut = normaliseResult(data, ids, _key)!;

      Map<String, Object?>? rebuiltWith(Map<String, Object?> stored) =>
          rebuildResult(cut.skeleton, cut.refs, <String, Map<String, Object?>>{
            'key-of-M': stored,
          });

      test('the stored entity as it was is the result as it arrived', () {
        expect(rebuiltWith(cut.entities['key-of-M']!), data);
      });

      test('fields the result did not receive are left out, and a list or an '
          'object is the one it received', () {
        expect(
          rebuiltWith(<String, Object?>{
            'id': 'm1',
            'title': 'Alien',
            'stats': <String, Object?>{'views': 11, 'likes': 3},
            'actors': <Object?>[],
          }),
          <String, Object?>{
            'movie': <String, Object?>{
              'id': 'm1',
              'stats': <String, Object?>{'views': 10},
              'actors': <Object?>[
                <String, Object?>{'name': 'Weaver'},
                <String, Object?>{'name': 'Holm'},
              ],
            },
          },
        );
      });

      final Map<String, Map<String, Object?>> misses =
          <String, Map<String, Object?>>{
            'a missing scalar': <String, Object?>{'title': 'Alien'},
            'an object where a scalar was': <String, Object?>{
              'id': <String, Object?>{'x': 1},
            },
            'a list where a scalar was': <String, Object?>{
              'id': <Object?>['m1'],
            },
          };
      misses.forEach((String name, Map<String, Object?> stored) {
        test('$name is a miss', () => expect(rebuiltWith(stored), isNull));
      });
    });

    test('refs of another shape are a FormatException', () {
      for (final Object? ref in <Object?>[
        'x',
        <String, Object?>{'e': 'k'},
        <String, Object?>{'p': <Object?>[], 'e': 'k'},
        <String, Object?>{
          'p': <Object?>['a'],
        },
        <String, Object?>{
          'p': <Object?>['a'],
          'l': <Object?>[1],
        },
        <String, Object?>{
          'p': <Object?>['a'],
          'l': 'k',
        },
      ]) {
        expect(
          () => entityKeysOf(<Object?>[ref]),
          throwsFormatException,
          reason: '$ref',
        );
      }
      expect(
        () => rebuildResult(normalised.skeleton, <Object?>[
          <String, Object?>{
            'p': <Object?>['total', 'x'],
            'e': 'key-of-ENTITY-MOVIE-1',
          },
        ], normalised.entities),
        throwsFormatException,
      );
    });
  });

  group('REST: extensions.dataConnect', () {
    WireResponse decode(Object? extensions) =>
        decodeSuccessBody(
              Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'data': listMovies(),
                    'extensions': extensions,
                  }),
                ),
              ),
            )
            as WireResponse;

    test('production-shaped entries are read; a max age alone is not an '
        'entry', () {
      final WireResponse response = decode(<String, Object?>{
        'dataConnect': <Object?>[
          <String, Object?>{
            'path': <Object?>['movies'],
            'entityIds': <Object?>['E1', 'E2'],
          },
          <String, Object?>{
            'path': <Object?>['movies', 0.0, 'director'],
            'entityId': 'D1',
          },
          <String, Object?>{'path': <Object?>[], 'maxAge': '3600s'},
        ],
      });
      expect(response.entityIdsMalformed, isFalse);
      expect(response.data, listMovies());
      expect(response.entityIds, hasLength(2));
      expect(response.entityIds[0].path, <Object>['movies']);
      expect(response.entityIds[0].entityIds, <String>['E1', 'E2']);
      expect(response.entityIds[1].path, <Object>['movies', 0, 'director']);
      expect(response.entityIds[1].entityId, 'D1');
    });

    test('no extensions, or none of Data Connect: nothing, and not '
        'malformed', () {
      for (final Object? extensions in <Object?>[
        null,
        <String, Object?>{'other': 1},
      ]) {
        final WireResponse response = decode(extensions);
        expect(response.entityIds, isEmpty);
        expect(response.entityIdsMalformed, isFalse);
      }
    });

    final Map<String, Object?> malformed = <String, Object?>{
      'extensions that are not an object': 'x',
      'dataConnect that is not a list': <String, Object?>{'dataConnect': 1},
      'an entry that is not an object': <String, Object?>{
        'dataConnect': <Object?>['x'],
      },
      'a path that is not a list': <String, Object?>{
        'dataConnect': <Object?>[
          <String, Object?>{'path': 'movies', 'entityId': 'E'},
        ],
      },
      'a path segment that is neither a name nor an index': <String, Object?>{
        'dataConnect': <Object?>[
          <String, Object?>{
            'path': <Object?>['movies', -1],
            'entityId': 'E',
          },
        ],
      },
      'an entityId that is not a text': <String, Object?>{
        'dataConnect': <Object?>[
          <String, Object?>{
            'path': <Object?>['movies'],
            'entityId': 7,
          },
        ],
      },
      'an empty text among entityIds': <String, Object?>{
        'dataConnect': <Object?>[
          <String, Object?>{
            'path': <Object?>['movies'],
            'entityIds': <Object?>['E1', ''],
          },
        ],
      },
    };
    malformed.forEach((String name, Object? extensions) {
      test('$name: malformed, and the data is still read', () {
        final WireResponse response = decode(extensions);
        expect(response.entityIdsMalformed, isTrue);
        expect(response.entityIds, isEmpty);
        expect(response.data, listMovies());
      });
    });
  });

  group('gRPC: GraphqlResponseExtensions', () {
    pb.ListValue path(List<pb.Value> values) => pb.ListValue(values: values);

    test('production-shaped entries are read; a max age alone is not an '
        'entry', () {
      final ({List<EntityIdsAtPath> entries, bool malformed}) ids =
          decodeEntityIds(
            pb.GraphqlResponseExtensions(
              dataConnect: <pb.DataConnectProperties>[
                pb.DataConnectProperties(
                  path: path(<pb.Value>[pb.Value(stringValue: 'movies')]),
                  entityIds: <String>['E1', 'E2'],
                ),
                pb.DataConnectProperties(
                  path: path(<pb.Value>[
                    pb.Value(stringValue: 'movies'),
                    pb.Value(numberValue: 0),
                    pb.Value(stringValue: 'director'),
                  ]),
                  entityId: 'D1',
                ),
                pb.DataConnectProperties(
                  path: path(<pb.Value>[]),
                  maxAge: pb.Duration(nanos: 1),
                ),
              ],
            ),
          );
      expect(ids.malformed, isFalse);
      expect(ids.entries, hasLength(2));
      expect(ids.entries[1].path, <Object>['movies', 0, 'director']);
      expect(ids.entries[1].entityId, 'D1');
      expect(ids.entries[0].entityIds, <String>['E1', 'E2']);
    });

    test('a path segment that is neither a name nor an index is '
        'malformed', () {
      for (final pb.Value bad in <pb.Value>[
        pb.Value(boolValue: true),
        pb.Value(numberValue: 0.5),
        pb.Value(numberValue: -1),
      ]) {
        expect(
          decodeEntityIds(
            pb.GraphqlResponseExtensions(
              dataConnect: <pb.DataConnectProperties>[
                pb.DataConnectProperties(
                  path: path(<pb.Value>[bad]),
                  entityId: 'E',
                ),
              ],
            ),
          ).malformed,
          isTrue,
        );
      }
    });

    test('an empty text among entity_ids is malformed', () {
      expect(
        decodeEntityIds(
          pb.GraphqlResponseExtensions(
            dataConnect: <pb.DataConnectProperties>[
              pb.DataConnectProperties(
                path: path(<pb.Value>[pb.Value(stringValue: 'movies')]),
                entityIds: <String>['E1', ''],
              ),
            ],
          ),
        ).malformed,
        isTrue,
      );
    });
  });
}
