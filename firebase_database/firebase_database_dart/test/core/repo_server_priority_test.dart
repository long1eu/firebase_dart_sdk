// A server update that sets a priority the client cannot hold (Android 4ce359b19): an overwrite
// or a merge at a path ending in `.priority` whose value is an object, an array or a boolean.
// The update applies with that priority read as no priority; the rest of a merge applies too.
import 'package:firebase_database_dart/src/core/path.dart';
import 'package:firebase_database_dart/src/core/snap/leaf_node.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/view/event.dart';
import 'package:firebase_database_dart/src/core/view/query_params.dart';
import 'package:firebase_database_dart/src/core/user_write_record.dart';
import 'package:firebase_database_dart/src/testing/in_memory_persistence_storage_engine.dart';
import 'package:test/test.dart';

import 'repo_harness.dart';

void main() {
  const Map<String, Object?> object = <String, Object?>{'x': 1};

  List<String> errors(RepoHarness h) =>
      h.logs.where((String l) => l.startsWith('error')).toList();
  List<String> warnings(RepoHarness h) =>
      h.logs.where((String l) => l.startsWith('warning')).toList();

  // The priority of each event's snapshot at a, in order (null for none).
  late List<Object?> priorities;

  Object? priorityOf(DataEvent event) {
    final Node priority = event.snapshot.priority;
    return priority.isEmpty ? null : (priority as LeafNode).value;
  }

  Future<RepoHarness> listening() async {
    priorities = <Object?>[];
    final RepoHarness h = RepoHarness();
    h.listen('S', 'a', after: (DataEvent e) => priorities.add(priorityOf(e)));
    h.answer('a', <String, Object?>{'b': 1, '.priority': 3});
    await settle();
    return h;
  }

  test('an overwrite of .priority with an object clears the priority', () async {
    final RepoHarness h = await listening();
    h.repo.onDataUpdate('/a/.priority', object, isMerge: false);
    await settle();
    h.repo.onDataUpdate('/a/b', 2, isMerge: false);
    await settle();
    expect(h.log, <String>['S:V({"b":1})', 'S:V({"b":1})', 'S:V({"b":2})']);
    expect(priorities, <Object?>[3, null, null]);
    expect(errors(h), isEmpty);
    expect(warnings(h), <String>[
      'warning: The server set a priority the client cannot hold at /a/.priority; '
          'it is read as no priority',
    ]);
  });

  test(
    'an overwrite of .priority with an array or a boolean clears it',
    () async {
      for (final Object bad in <Object>[
        <Object>['p', 'q'],
        true,
        <String, Object?>{'.value': 4, '.priority': 5},
      ]) {
        final RepoHarness h = await listening();
        h.repo.onDataUpdate('/a/.priority', bad, isMerge: false);
        await settle();
        expect(h.log.last, 'S:V({"b":1})', reason: '$bad');
        expect(priorities, <Object?>[3, null], reason: '$bad');
        expect(errors(h), isEmpty, reason: '$bad');
      }
    },
  );

  test('a valid priority sent for .priority still applies', () async {
    final RepoHarness h = await listening();
    h.repo.onDataUpdate('/a/.priority', 'p', isMerge: false);
    h.repo.onDataUpdate('/a/.priority', <String, Object?>{
      '.sv': 'timestamp',
    }, isMerge: false);
    h.repo.onDataUpdate('/a/.priority', 7, isMerge: false);
    await settle();
    expect(priorities.first, 3);
    expect(priorities.last, 7);
    expect(h.logs.where((String l) => !l.startsWith('debug')), isEmpty);
  });

  test('a merge with an object .priority applies its other children', () async {
    final RepoHarness h = await listening();
    h.repo.onDataUpdate('/a', <String, Object?>{
      'b': 5,
      '.priority': object,
    }, isMerge: true);
    await settle();
    expect(h.log.last, 'S:V({"b":5})');
    expect(priorities, <Object?>[3, null]);
    expect(errors(h), isEmpty);
  });

  test('a merge one level up with an object c/.priority', () async {
    final RepoHarness h = RepoHarness();
    h.listen('S', '');
    h.answer('', <String, Object?>{
      'a': 1,
      'c': <String, Object?>{'d': 1, '.priority': 2},
    });
    await settle();
    h.repo.onDataUpdate('/', <String, Object?>{
      'a': 2,
      'c/.priority': <Object>[1, 2],
    }, isMerge: true);
    await settle();
    expect(h.log.last, 'S:V({"a":2,"c":{"d":1}})');
    expect(errors(h), isEmpty);
  });

  test(
    'a full resend with an object .priority inside the data applies',
    () async {
      final RepoHarness h = await listening();
      h.repo.onDataUpdate('/a/.priority', object, isMerge: false);
      // What a server holding the object priority sends when the listen hash differs.
      h.repo.onDataUpdate('/a', <String, Object?>{
        'b': 9,
        '.priority': object,
      }, isMerge: false);
      await settle();
      expect(h.log.last, 'S:V({"b":9})');
      expect(priorities.last, isNull);
      expect(errors(h), isEmpty);
    },
  );

  test(
    'a merge child with an object .priority inside applies with its siblings',
    () async {
      final RepoHarness h = await listening();
      h.repo.onDataUpdate('/a', <String, Object?>{
        'b': 5,
        'c': <String, Object?>{
          '.value': 1,
          '.priority': <Object>[1],
        },
        'd': <String, Object?>{'e': 1, '.priority': true},
      }, isMerge: true);
      await settle();
      expect(h.log.last, 'S:V({"b":5,"c":1,"d":{"e":1}})');
      expect(errors(h), isEmpty);
    },
  );

  test(
    'a get answer with an object .priority inside reads it as none',
    () async {
      final RepoHarness h = RepoHarness();
      h.get('a');
      await settle();
      h.server.respond(
        h.openGets('/a').single,
        data: <String, Object?>{'b': 1, '.priority': object},
      );
      await settle();
      expect(h.log, <String>['G:={"b":1}']);
      expect(errors(h), isEmpty);
    },
  );

  test('tagged updates with an object .priority apply the rest', () async {
    final RepoHarness h = RepoHarness();
    final QueryParams params = QueryParams.defaultParams.limitToFirst(5);
    h.listen('S', 'a', params: params);
    h.answer('a', <String, Object?>{'b': 1}, params: params);
    await settle();
    final int tag = h.server.activeListens.values.single.tag!;
    h.repo.onDataUpdate(
      '/a',
      <String, Object?>{
        'b': 2,
        'c/.priority': <Object>[1],
      },
      isMerge: true,
      tag: tag,
    );
    await settle();
    expect(h.log.last, 'S:V({"b":2})');
    h.repo.onDataUpdate('/a/b/.priority', object, isMerge: false, tag: tag);
    h.repo.onDataUpdate(
      '/a',
      <String, Object?>{'b': 3, '.priority': object},
      isMerge: false,
      tag: tag,
    );
    await settle();
    expect(h.log.last, 'S:V({"b":3})');
    expect(errors(h), isEmpty);
  });

  test(
    'the persisted server cache gets the merge, without the priority',
    () async {
      final InMemoryPersistenceStorageEngine engine =
          InMemoryPersistenceStorageEngine(<UserWriteRecord>[]);
      final RepoHarness h = RepoHarness(persistence: managerOver(engine));
      h.listen('S', 'a');
      h.answer('a', <String, Object?>{'b': 1, '.priority': 3});
      await settle();
      h.repo.onDataUpdate('/a', <String, Object?>{
        'b': 5,
        '.priority': object,
      }, isMerge: true);
      await settle();
      expect(json(engine.serverCache(Path('a'))), '{"b":5}');
      h.repo.onDataUpdate('/a/.priority', object, isMerge: false);
      await settle();
      expect(json(engine.serverCache(Path('a'))), '{"b":5}');
      expect(errors(h), isEmpty);
    },
  );
}
