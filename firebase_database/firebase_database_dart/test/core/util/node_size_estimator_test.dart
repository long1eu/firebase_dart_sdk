// NodeSizeEstimator (Android core/utilities/NodeSizeEstimator.java; no upstream test).
import 'package:firebase_database_dart/src/core/snap/children_node.dart';
import 'package:firebase_database_dart/src/core/snap/node_from_json.dart';
import 'package:firebase_database_dart/src/core/util/node_size_estimator.dart';
import 'package:test/test.dart';

void main() {
  test('leaves', () {
    expect(estimateSerializedNodeSize(ChildrenNode.empty), 4);
    expect(estimateSerializedNodeSize(nodeFromJson(1)), 8);
    expect(estimateSerializedNodeSize(nodeFromJson(1.5)), 8);
    expect(estimateSerializedNodeSize(nodeFromJson(true)), 4);
    expect(estimateSerializedNodeSize(nodeFromJson('abc')), 5);
  });

  test('leaf with priority adds the overhead and the priority', () {
    // 24 overhead + 5 ("abc") + 8 (number priority).
    expect(
      estimateSerializedNodeSize(
        nodeFromJson(<String, Object?>{'.value': 'abc', '.priority': 1}),
      ),
      37,
    );
  });

  test('children', () {
    // 1 + ("a": 1 + 4 + 8) + ("bb": 2 + 4 + 4) = 24.
    expect(
      estimateSerializedNodeSize(
        nodeFromJson(<String, Object?>{'a': 1, 'bb': true}),
      ),
      24,
    );
    // Plus 12 + 3 for the ".priority": "p" of the node.
    expect(
      estimateSerializedNodeSize(
        nodeFromJson(<String, Object?>{'a': 1, 'bb': true, '.priority': 'p'}),
      ),
      39,
    );
  });

  // Android 4ce359b19 (NodeSizeEstimatorTest): an unresolved server value, which the server
  // cache should never hold, is estimated like a number instead of throwing.
  test('an unresolved server value is estimated as 8 bytes, not thrown', () {
    const Map<String, Object?> sv = <String, Object?>{'.sv': 'timestamp'};
    expect(estimateSerializedNodeSize(nodeFromJson(sv)), 8);
    // 1 + ("t": 1 + 4 + 8) + ("x": 1 + 4 + 8) = 27, as with a number at t.
    expect(
      estimateSerializedNodeSize(
        nodeFromJson(<String, Object?>{'t': sv, 'x': 1}),
      ),
      estimateSerializedNodeSize(
        nodeFromJson(<String, Object?>{'t': 2, 'x': 1}),
      ),
    );
    // As a priority: 24 overhead + 5 ("abc") + 8.
    expect(
      estimateSerializedNodeSize(
        nodeFromJson(<String, Object?>{'.value': 'abc', '.priority': sv}),
      ),
      37,
    );
    // As the priority of a children node: 1 + ("a": 1 + 4 + 8) + 12 + 8.
    expect(
      estimateSerializedNodeSize(
        nodeFromJson(<String, Object?>{'a': 1, '.priority': sv}),
      ),
      34,
    );
  });

  test('nodeCount counts leaves', () {
    expect(nodeCount(ChildrenNode.empty), 0);
    expect(nodeCount(nodeFromJson('x')), 1);
    expect(
      nodeCount(
        nodeFromJson(<String, Object?>{
          'a': 1,
          'b': <String, Object?>{'c': 2, 'd': 3},
        }),
      ),
      3,
    );
  });
}
