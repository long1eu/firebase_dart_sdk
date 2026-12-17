// A server merge that sets a priority the client cannot hold (an object at `.priority`, Android
// 4ce359b19) is applied with that priority read as no priority, and the SQLite cache keeps the
// merge's other children across a restart. Needs firebase_database_dart after 0.3.1: before, the
// whole merge was dropped. The server is the client package's internal FakeServerActions; the bad
// merge goes straight to the client, as the fake server cannot store such a priority.
// ignore_for_file: invalid_use_of_internal_member, depend_on_referenced_packages
import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:firebase_database_dart/src/api/firebase_database.dart'
    show firebaseDatabaseWithConnection;
import 'package:firebase_database_dart/src/core/connection/server_actions.dart';
import 'package:firebase_database_dart/src/testing/fake_server_actions.dart';
import 'package:firebase_database_dart_sqlite/firebase_database_dart_sqlite.dart';
import 'package:test/test.dart';

FirebaseDatabase _open(
  FirebaseApp app,
  FakeServerActions server,
  String directory,
) => firebaseDatabaseWithConnection(
  app,
  connectionFactory: (ServerActionsDelegate delegate, DatabaseLogger? _) =>
      server..delegate = delegate,
  persistence: sqlitePersistence(directory),
);

typedef _Seen = (Object?, Object?);

StreamSubscription<DatabaseEvent> _listen(
  FirebaseDatabase db,
  String path,
  List<_Seen> seen,
) => db
    .ref(path)
    .onValue
    .listen(
      (DatabaseEvent e) => seen.add((e.snapshot.value, e.snapshot.priority)),
    );

void main() {
  test('a merge with an object .priority is cached without it, and the rest '
      'of the merge survives a restart', () async {
    final Directory dir = Directory.systemTemp.createTempSync('rtdb-objprio-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'test-key',
        appId: '1:1234567890:dart:test',
        projectId: 'test-project',
      ),
      name: 'rtdb-sqlite-object-priority',
    );

    // First run: p arrives with priority 3, then a merge sets b and an object priority.
    final FakeServerActions first = FakeServerActions()
      ..writeByOtherClient('p', <String, Object?>{'b': 1, '.priority': 3});
    final FirebaseDatabase db1 = _open(app, first, dir.path);
    final List<_Seen> seen1 = <_Seen>[];
    final StreamSubscription<DatabaseEvent> sub1 = _listen(db1, 'p', seen1);
    await pumpEventQueue();
    first.connect();
    await pumpEventQueue();
    final ServerCall listen = first.callsOf('listen').single;
    first.deliverDataUpdate('p', first.dataAt('p'));
    first.respond(listen);
    await pumpEventQueue();
    expect(seen1.last.$1, <String, Object?>{'b': 1});
    expect(seen1.last.$2, 3);
    first.delegate!.onDataUpdate('/p', <String, Object?>{
      'b': 5,
      '.priority': <String, Object?>{'x': 1},
    }, isMerge: true);
    await pumpEventQueue();
    expect(seen1.last.$1, <String, Object?>{'b': 5});
    expect(seen1.last.$2, isNull);
    await sub1.cancel();
    await db1.close();

    // Second run, offline: the cache gives the merged b and no priority.
    final FakeServerActions second = FakeServerActions();
    final FirebaseDatabase db2 = _open(app, second, dir.path);
    addTearDown(db2.close);
    final List<_Seen> seen2 = <_Seen>[];
    final StreamSubscription<DatabaseEvent> sub2 = _listen(db2, 'p', seen2);
    addTearDown(sub2.cancel);
    await pumpEventQueue();
    expect(seen2, hasLength(1));
    expect(seen2.single.$1, <String, Object?>{'b': 5});
    expect(seen2.single.$2, isNull);
  });
}
