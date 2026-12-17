// Children that arrive in key order (as the server sends them) build the same tree as children
// in any other order, which take the sort; both match a tree built one child at a time.
import 'dart:convert';
import 'dart:math';

import 'package:firebase_database_dart/src/core/snap/child_key.dart';
import 'package:firebase_database_dart/src/core/snap/child_set.dart';
import 'package:firebase_database_dart/src/core/snap/comparators.dart';
import 'package:firebase_database_dart/src/core/snap/children_node.dart';
import 'package:firebase_database_dart/src/core/snap/leaf_node.dart';
import 'package:firebase_database_dart/src/core/snap/named_node.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/snap/node_from_json.dart';
import 'package:firebase_database_dart/src/core/snap/priority.dart';
import 'package:firebase_database_dart/src/core/util/sorted_map.dart';
import 'package:test/test.dart';

/// [json] with the entries of every object in the opposite order.
Object? _reversed(Object? json) => switch (json) {
  final Map<Object?, Object?> m => <Object?, Object?>{
    for (final MapEntry<Object?, Object?> e in m.entries.toList().reversed)
      e.key: _reversed(e.value),
  },
  final List<Object?> l => <Object?>[for (final Object? e in l) _reversed(e)],
  _ => json,
};

/// [json] with the entries of every object shuffled by [random].
Object? _shuffled(Object? json, Random random) => switch (json) {
  final Map<Object?, Object?> m => <Object?, Object?>{
    for (final MapEntry<Object?, Object?> e
        in m.entries.toList()..shuffle(random))
      e.key: _shuffled(e.value, random),
  },
  final List<Object?> l => <Object?>[
    for (final Object? e in l) _shuffled(e, random),
  ],
  _ => json,
};

/// [json] with the entries of every object in key order, as the server sends them.
Object? _serverOrder(Object? json) => switch (json) {
  final Map<Object?, Object?> m => <Object?, Object?>{
    for (final MapEntry<Object?, Object?> e
        in m.entries.toList()..sort(
          (MapEntry<Object?, Object?> a, MapEntry<Object?, Object?> b) =>
              ChildKey('${a.key}').compareTo(ChildKey('${b.key}')),
        ))
      e.key: _serverOrder(e.value),
  },
  final List<Object?> l => <Object?>[
    for (final Object? e in l) _serverOrder(e),
  ],
  _ => json,
};

/// The tree of plain data [json] built one child at a time (no bulk construction).
Node _oneByOne(Object? json) {
  if (json is Map && (json.containsKey('.value') || json.containsKey('.sv'))) {
    return nodeFromJson(json);
  }
  if (json is! Map && json is! List) {
    return nodeFromJson(json);
  }
  final Map<Object?, Object?> map = json is List
      ? <Object?, Object?>{for (int i = 0; i < json.length; i++) '$i': json[i]}
      : json as Map<Object?, Object?>;
  Node node = ChildrenNode.empty;
  for (final MapEntry<Object?, Object?> e in map.entries) {
    final String name = '${e.key}';
    if (!name.startsWith('.')) {
      node = node.updateImmediateChild(ChildKey(name), _oneByOne(e.value));
    }
  }
  final Object? priority = map['.priority'];
  return priority == null ? node : node.updatePriority(parsePriority(priority));
}

List<String> _names(SortedMap<ChildKey, Node> map) => <String>[
  for (final MapEntry<ChildKey, Node> e in map.entries) e.key.name,
];

List<String> _priorityOrder(ChildrenNode node) {
  final SortedMap<NamedNode, Node>? index = node.indexMap.get('.priority');
  return index == null
      ? const <String>[]
      : <String>[
          for (final MapEntry<NamedNode, Node> e in index.entries)
            e.key.name.name,
        ];
}

/// Expects [actual] and [expected] to be the same tree: value, priority, hash, export form, child
/// order, the form of each child map, the priority index and the hidden state, at every depth.
void _expectSameTree(Node actual, Node expected, {String at = '/'}) {
  expect(actual.runtimeType, expected.runtimeType, reason: at);
  // A server value leaf is `==` only to itself (its map is compared by identity).
  if (!(actual is LeafNode && actual.leafType == LeafType.deferredValue)) {
    expect(actual, expected, reason: at);
  }
  expect(actual.hash(), expected.hash(), reason: at);
  expect(
    jsonEncode(actual.toJson(exportFormat: true)),
    jsonEncode(expected.toJson(exportFormat: true)),
    reason: at,
  );
  expect(actual.priority, expected.priority, reason: at);
  if (actual is! ChildrenNode || expected is! ChildrenNode) {
    return;
  }
  debugCheckSortedMap(actual.children);
  expect(_names(actual.children), _names(expected.children), reason: at);
  expect(
    debugIsArraySortedMap(actual.children),
    debugIsArraySortedMap(expected.children),
    reason: at,
  );
  expect(_priorityOrder(actual), _priorityOrder(expected), reason: at);
  expect(actual.keptPriority, expected.keptPriority, reason: at);
  expect(
    actual.hiddenKeys.map((ChildKey k) => k.name).toList(),
    expected.hiddenKeys.map((ChildKey k) => k.name).toList(),
    reason: at,
  );
  for (final ChildKey key in <ChildKey>[
    for (final MapEntry<ChildKey, Node> e in actual.children.entries) e.key,
    ...actual.hiddenKeys,
  ]) {
    _expectSameTree(
      actual.getImmediateChild(key),
      expected.getImmediateChild(key),
      at: '$at${key.name}/',
    );
  }
}

/// Checks [json] in key order, reversed and shuffled, through both entry points, against each
/// other and (for plain data) against the tree built one child at a time.
void _check(Object? json, {bool oneByOne = true}) {
  final Object? sorted = _serverOrder(json);
  for (final Node Function(Object?) parse in <Node Function(Object?)>[
    nodeFromJson,
    nodeFromServerJson,
  ]) {
    final Node expected = parse(_reversed(sorted));
    _expectSameTree(parse(sorted), expected);
    _expectSameTree(parse(json), expected);
    _expectSameTree(parse(_shuffled(json, Random(7))), expected);
  }
  if (oneByOne) {
    _expectSameTree(nodeFromJson(sorted), _oneByOne(json));
  }
}

Object? _randomJson(Random random, int depth) {
  final int kind = random.nextInt(depth <= 0 ? 4 : 7);
  const List<String> names = <String>[
    'a',
    'b',
    'name',
    'Z',
    '0',
    '1',
    '01',
    '9',
    '10',
    '-1',
    '-0',
    '007',
    '2147483647',
    '2147483648',
    '-2147483648',
    '-2147483649',
    'k1',
    '',
    ' ',
    'é',
    'ab',
    'a b',
  ];
  Object? priority() => switch (random.nextInt(5)) {
    0 => random.nextInt(5),
    1 => 'p${random.nextInt(3)}',
    2 => random.nextDouble(),
    _ => null,
  };
  switch (kind) {
    case 0:
      return random.nextInt(100) - 50;
    case 1:
      return 'v${random.nextInt(10)}';
    case 2:
      return random.nextBool();
    case 3:
      return random.nextBool() ? null : random.nextDouble();
    case 4:
      return <Object?>[
        for (int i = random.nextInt(4); i > 0; i--)
          _randomJson(random, depth - 1),
      ];
    default:
      final Map<String, Object?> map = <String, Object?>{
        for (int i = random.nextInt(8); i > 0; i--)
          names[random.nextInt(names.length)]: _randomJson(random, depth - 1),
      };
      final Object? p = priority();
      if (p != null) {
        map['.priority'] = p;
      }
      if (random.nextInt(10) == 0) {
        return <String, Object?>{
          '.value': random.nextInt(9),
          '.priority': p ?? 1,
        };
      }
      return map;
  }
}

void main() {
  test(
    'priorities on leaves, objects and the root, and the priority index',
    () {
      _check(<String, Object?>{
        '.priority': 'root',
        'a': <String, Object?>{'.value': 1, '.priority': 3},
        'b': <String, Object?>{'.value': 'x', '.priority': 'p'},
        'c': <String, Object?>{'x': 1, '.priority': 1.5},
        'd': 4,
        'e': <String, Object?>{'.value': true, '.priority': 3},
      });
    },
  );

  // Not '-0': it ties with '00' (both 0 with two characters, as in JS nameCompare), and tied
  // names keep the order the sort leaves them in, in the old builder as in this one.
  test('integer-like names sort numerically before the others', () {
    _check(<String, Object?>{
      for (final String k in <String>[
        'a',
        '1',
        '01',
        '001',
        '10',
        '9',
        '-1',
        '-01',
        '0',
        '00',
        '2147483647',
        '2147483648',
        '-2147483648',
        '-2147483649',
        '1a',
        ' 1',
        '',
        'B',
        'b',
      ])
        k: k.isEmpty ? 'empty' : k,
    });
  });

  test('tied names (00 and -0) are ordered by the sort, as before', () {
    final Random random = Random(3);
    for (int round = 0; round < 50; round++) {
      final List<String> names = <String>[
        for (int i = 0; i < 60; i++) 'k$i',
        '00',
        '-0',
        '000',
        '-00',
      ]..shuffle(random);
      // Ascending apart from the tie, in either order of the tied pair.
      names.sort((String a, String b) => ChildKey(a).compareTo(ChildKey(b)));
      final Map<String, Object?> json = <String, Object?>{
        for (final String n in names) n: n,
      };
      final SortedMap<ChildKey, Node> expected = buildChildSet<ChildKey, Node>(
        <NamedNode>[
          for (final String n in names) NamedNode(ChildKey(n), nodeFromJson(n)),
        ],
        nameOnlyComparator,
        keyOf: (NamedNode n) => n.name,
        valueOf: (NamedNode n) => n.node,
        keyCompare: nameComparator,
      );
      expect(
        _names((nodeFromServerJson(json) as ChildrenNode).children),
        _names(expected),
      );
    }
  });

  test('null and empty children are left out', () {
    _check(<String, Object?>{
      'a': null,
      'b': <String, Object?>{},
      'c': <String, Object?>{'d': null, 'e': <String, Object?>{}},
      'f': <Object?>[],
      'g': 1,
      '.meta': 2,
    });
    _check(<String, Object?>{'a': null, 'b': <String, Object?>{}});
  });

  test('nested trees and lists', () {
    _check(<String, Object?>{
      'z': <String, Object?>{
        'y': <String, Object?>{
          'x': 1,
          'w': <Object?>[1, null, 3],
        },
        'v': 'u',
      },
      'list': <Object?>[
        for (int i = 0; i < 30; i++) <String, Object?>{'i': i},
      ],
    });
  });

  test('leaves and server values', () {
    for (final Object? json in <Object?>[
      1,
      -0.0,
      1.0,
      // 2^53 + 1, parsed: dart2js refuses the literal, which JavaScript cannot hold exactly.
      int.parse('9007199254740993'),
      'text',
      true,
      <String, Object?>{'.sv': 'timestamp'},
      <String, Object?>{'.value': 3},
      <String, Object?>{'.value': 3, '.priority': 'p'},
    ]) {
      _check(json);
    }
  });

  test('hidden state (server data) in any order', () {
    _check(<String, Object?>{
      'a': <String, Object?>{'.priority': 1},
      'b': 2,
      'c': <String, Object?>{
        'd': <String, Object?>{'.priority': 'x'},
      },
      'e': <String, Object?>{
        '.priority': 2,
        'f': <String, Object?>{'.priority': 3},
      },
    }, oneByOne: false);
  });

  test('sizes around the array threshold and very large child counts', () {
    for (final int n in <int>[
      2,
      sortedMapArrayThreshold - 1,
      sortedMapArrayThreshold,
      sortedMapArrayThreshold + 1,
      1000,
    ]) {
      _check(<String, Object?>{
        for (int i = 0; i < n; i++)
          'k${i * 7919 % n}': <String, Object?>{'n': i},
      });
    }
    final Map<String, Object?> large = <String, Object?>{
      for (int i = 0; i < 100000; i++)
        'k${i.toString().padLeft(7, '0')}': <String, Object?>{
          'name': 'n$i',
          'i': i,
          if (i.isEven) '.priority': i % 13,
        },
    };
    final Node sorted = nodeFromServerJson(large);
    _expectSameTree(sorted, nodeFromServerJson(_reversed(large)));
    expect(sorted.numChildren, 100000);
  });

  // A priority the client cannot hold is an error in a user's value and read as no priority in
  // server data.
  final List<Object?> invalidPriorities = <Object?>[
    <String, Object?>{
      'a': 1,
      'b': <String, Object?>{'.priority': true, 'c': 1},
    },
    <String, Object?>{
      'a': 1,
      'b': <String, Object?>{'.priority': <Object?>[]},
    },
    <String, Object?>{'.priority': true, 'a': 1},
  ];

  test('invalid values throw the same error in any order', () {
    for (final (Object? json, List<Node Function(Object?)> parsers)
        in <(Object?, List<Node Function(Object?)>)>[
          for (final Object? json in invalidPriorities)
            (json, <Node Function(Object?)>[nodeFromJson]),
          for (final Object? json in <Object?>[
            <String, Object?>{'a': 1, 'b': Object()},
            <String, Object?>{
              'a': 1,
              'b': <String, Object?>{'.value': Object()},
            },
          ])
            (json, <Node Function(Object?)>[nodeFromJson, nodeFromServerJson]),
        ]) {
      for (final Node Function(Object?) parse in parsers) {
        String error(Object? data) {
          try {
            parse(data);
          } on ArgumentError catch (e) {
            return '${e.runtimeType} $e';
          }
          fail('no error for $data');
        }

        final String expected = error(_reversed(json));
        expect(error(json), expected);
        expect(error(_serverOrder(json)), expected);
      }
    }
  });

  test('server data reads an invalid priority as none, in any order', () {
    final List<Object?> withoutPriority = <Object?>[
      <String, Object?>{
        'a': 1,
        'b': <String, Object?>{'c': 1},
      },
      <String, Object?>{'a': 1},
      <String, Object?>{'a': 1},
    ];
    for (int i = 0; i < invalidPriorities.length; i++) {
      final Object? json = invalidPriorities[i];
      final Node expected = nodeFromServerJson(withoutPriority[i]);
      for (final Object? form in <Object?>[
        json,
        _reversed(json),
        _serverOrder(json),
      ]) {
        _expectSameTree(nodeFromServerJson(form), expected);
      }
    }
  });

  test('random trees build the same in any order', () {
    for (int seed = 0; seed < 500; seed++) {
      final Random random = Random(seed);
      final Object? json = _randomJson(random, 4);
      _check(json);
    }
  });
}
