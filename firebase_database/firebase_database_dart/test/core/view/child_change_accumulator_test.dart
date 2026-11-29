// The merge table of JS `core/view/ChildChangeAccumulator.ts` (Android
// `ChildChangeAccumulator.java`): every pair of child change types for one child.
import 'package:firebase_database_dart/src/core/snap/child_key.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/view/change.dart';
import 'package:firebase_database_dart/src/core/view/filter/child_change_accumulator.dart';
import 'package:test/test.dart';

import 'view_helpers.dart';

final ChildKey a = k('a');

Change added(int v) => Change.childAdded(a, n(v));

Change changed(int v, int old) => Change.childChanged(a, n(v), n(old));

Change removed(int old) => Change.childRemoved(a, n(old));

List<String> track(List<Change> changes) {
  final ChildChangeAccumulator acc = ChildChangeAccumulator();
  changes.forEach(acc.trackChildChange);
  return describeAll(acc.changes);
}

void main() {
  test('a single change is kept', () {
    expect(track(<Change>[added(1)]), <String>['childAdded a 1']);
    expect(track(<Change>[changed(2, 1)]), <String>['childChanged a 2 old 1']);
    expect(track(<Change>[removed(1)]), <String>['childRemoved a 1']);
  });

  group('legal pairs', () {
    test('added then changed: added with the new node', () {
      expect(track(<Change>[added(1), changed(2, 1)]), <String>[
        'childAdded a 2',
      ]);
    });

    test('added then removed: nothing', () {
      expect(track(<Change>[added(1), removed(1)]), isEmpty);
    });

    test(
      'changed then changed: the new node of the second, the old of the first',
      () {
        expect(track(<Change>[changed(2, 1), changed(3, 2)]), <String>[
          'childChanged a 3 old 1',
        ]);
      },
    );

    test('changed then removed: removed with the old node of the change', () {
      expect(track(<Change>[changed(2, 1), removed(2)]), <String>[
        'childRemoved a 1',
      ]);
    });

    test('removed then added: changed from the removed node', () {
      expect(track(<Change>[removed(1), added(2)]), <String>[
        'childChanged a 2 old 1',
      ]);
    });

    test('a chain: removed, added, removed', () {
      // removed+added = changed(2, old 1); changed+removed = removed(1).
      expect(track(<Change>[removed(1), added(2), removed(2)]), <String>[
        'childRemoved a 1',
      ]);
    });
  });

  group('illegal pairs throw', () {
    final Map<String, List<Change>> illegal = <String, List<Change>>{
      'added then added': <Change>[added(1), added(2)],
      'changed then added': <Change>[changed(2, 1), added(3)],
      'removed then changed': <Change>[removed(1), changed(2, 1)],
      'removed then removed': <Change>[removed(1), removed(1)],
    };
    illegal.forEach((String name, List<Change> changes) {
      test(name, () {
        expect(() => track(changes), throwsStateError);
      });
    });
  });

  test('only child changes of non-priority children are tracked', () {
    final ChildChangeAccumulator acc = ChildChangeAccumulator();
    expect(() => acc.trackChildChange(Change.value(n(1))), throwsStateError);
    expect(
      () => acc.trackChildChange(Change.childMoved(a, n(1))),
      throwsStateError,
    );
    expect(
      () => acc.trackChildChange(Change.childAdded(ChildKey.priority, n(1))),
      throwsStateError,
    );
  });

  test('changes of different children keep their first-tracked order', () {
    final ChildChangeAccumulator acc = ChildChangeAccumulator()
      ..trackChildChange(Change.childAdded(k('z'), n(1)))
      ..trackChildChange(Change.childRemoved(k('b'), n(2)))
      ..trackChildChange(Change.childChanged(k('z'), n(3), n(1)));
    expect(describeAll(acc.changes), <String>[
      'childAdded z 3',
      'childRemoved b 2',
    ]);
  });

  group('a summary accumulator', () {
    // Each sequence on a full accumulator and a summary one: the summary is not empty exactly
    // when the full one holds a change. A step is a whole-node change (old, new) or a child
    // change.
    final Map<String, List<Object>> sequences = <String, List<Object>>{
      'nothing': <Object>[],
      'equal children': <Object>[
        (n(<String, Object?>{'a': 1}), n(<String, Object?>{'a': 1})),
      ],
      'only the priority differs': <Object>[
        (
          n(<String, Object?>{'a': 1}),
          n(<String, Object?>{'a': 1, '.priority': 3}),
        ),
      ],
      'a child added': <Object>[
        (n(null), n(<String, Object?>{'a': 1})),
      ],
      'a child removed': <Object>[
        (n(<String, Object?>{'a': 1, 'b': 2}), n(<String, Object?>{'a': 1})),
      ],
      'a child changed': <Object>[
        (n(<String, Object?>{'a': 1}), n(<String, Object?>{'a': 2})),
      ],
      'same count, other key': <Object>[
        (n(<String, Object?>{'a': 1}), n(<String, Object?>{'b': 1})),
      ],
      'leaf to leaf': <Object>[(n('x'), n('y'))],
      'leaf to empty': <Object>[(n('x'), n(null))],
      'leaf to children': <Object>[
        (n('x'), n(<String, Object?>{'a': 1})),
      ],
      'children to leaf': <Object>[
        (n(<String, Object?>{'a': 1}), n('x')),
      ],
      'a whole-node add, then the child removed': <Object>[
        (n(null), n(<String, Object?>{'a': 1})),
        removed(1),
      ],
      'a child added, then a whole-node change removing it': <Object>[
        added(1),
        (n(<String, Object?>{'a': 1}), n(null)),
      ],
      'two whole-node changes that cancel out': <Object>[
        (n(null), n(<String, Object?>{'a': 1})),
        (n(<String, Object?>{'a': 1}), n(null)),
      ],
      'two whole-node changes that do not': <Object>[
        (n(<String, Object?>{'a': 1}), n(<String, Object?>{'a': 1})),
        (n(<String, Object?>{'a': 1}), n(<String, Object?>{'a': 2})),
      ],
    };

    void apply(ChildChangeAccumulator acc, List<Object> steps) {
      for (final Object step in steps) {
        if (step is (Node, Node)) {
          acc.trackFullNodeChange(step.$1, step.$2);
        } else {
          acc.trackChildChange(step as Change);
        }
      }
    }

    final List<String> answers = <String>[];
    sequences.forEach((String name, List<Object> steps) {
      test('answers as the full one: $name', () {
        final ChildChangeAccumulator full = ChildChangeAccumulator();
        final ChildChangeAccumulator summary = ChildChangeAccumulator.summary();
        apply(full, steps);
        apply(summary, steps);
        expect(summary.isNotEmpty, full.changes.isNotEmpty);
        expect(full.isNotEmpty, full.changes.isNotEmpty);
        // Reading its changes walks what is pending: the same changes as the full one.
        expect(describeAll(summary.changes), describeAll(full.changes));
        answers.add('$name: ${summary.isNotEmpty}');
      });
    });

    test('the sequences cover both answers', () {
      expect(answers, <String>[
        'nothing: false',
        'equal children: false',
        'only the priority differs: false',
        'a child added: true',
        'a child removed: true',
        'a child changed: true',
        'same count, other key: true',
        'leaf to leaf: false',
        'leaf to empty: false',
        'leaf to children: true',
        'children to leaf: true',
        'a whole-node add, then the child removed: false',
        'a child added, then a whole-node change removing it: false',
        'two whole-node changes that cancel out: false',
        'two whole-node changes that do not: true',
      ]);
    });
  });
}
