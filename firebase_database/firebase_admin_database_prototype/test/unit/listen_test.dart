// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:firebase_admin_database_prototype/src/database/database.dart'
    show DatabaseStreamTiming;
import 'package:http/http.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// One event-stream request the fake server holds open.
class Connection {
  Connection(this.request);

  final BaseRequest request;
  final body = StreamController<List<int>>();
  bool aborted = false;

  void event(String type, Object? data) =>
      body.add(utf8.encode('event: $type\ndata: ${jsonEncode(data)}\n\n'));

  void put(String path, Object? data) =>
      event('put', {'path': path, 'data': data});

  void patch(String path, Map<String, Object?> data) =>
      event('patch', {'path': path, 'data': data});

  void raw(String text) => body.add(utf8.encode(text));

  Future<void> end() => body.close();
}

/// A client that answers event-stream requests with [Connection]s (or with
/// [nextStatus] once) and everything else with `null`.
class FakeSseClient extends BaseClient {
  final connections = <Connection>[];
  final _opened = StreamController<Connection>.broadcast();
  (int, String)? nextStatus;

  var _taken = 0;

  /// The next connection not yet returned by this getter (it may already be
  /// open).
  Future<Connection> get nextConnection async {
    while (connections.length <= _taken) {
      await _opened.stream.first;
    }
    return connections[_taken++];
  }

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    if (request.headers['Accept'] != 'text/event-stream') {
      return StreamedResponse(Stream.value(utf8.encode('null')), 200);
    }
    if (nextStatus case (final status, final body)) {
      nextStatus = null;
      return StreamedResponse(Stream.value(utf8.encode(body)), status);
    }
    final connection = Connection(request);
    connections.add(connection);
    if (request case Abortable(:final abortTrigger?)) {
      unawaited(
        abortTrigger.then((_) {
          connection.aborted = true;
          if (!connection.body.isClosed) {
            connection.body.addError(RequestAbortedException(request.url));
            unawaited(connection.body.close());
          }
        }),
      );
    }
    _opened.add(connection);
    return StreamedResponse(
      connection.body.stream,
      200,
      headers: {'content-type': 'text/event-stream'},
    );
  }
}

String describe(DatabaseEvent e) {
  final base = '${e.type.wireName} ${e.snapshot.key}';
  return switch (e.type) {
    EventType.value => '$base ${jsonEncode(e.snapshot.val())}',
    EventType.childRemoved => base,
    _ => '$base after:${e.previousChildKey}',
  };
}

void main() {
  late FakeSseClient client;
  late Database db;

  setUp(() {
    client = FakeSseClient();
    final service = DatabaseService(
      client: client,
      databaseURL: testDatabaseUrl,
      streamTiming: const DatabaseStreamTiming(
        keepAliveTimeout: Duration(seconds: 5),
        initialBackoff: Duration(milliseconds: 10),
        maxBackoff: Duration(milliseconds: 40),
      ),
    );
    addTearDown(service.delete);
    db = service.database();
  });

  /// Collects the events of [types] on [query] in one list, in order.
  (List<String>, Future<void> Function()) collect(
    Query query,
    List<EventType> types,
  ) {
    final seen = <String>[];
    final subscriptions = [
      for (final type in types)
        query.on(type).listen((e) => seen.add(describe(e))),
    ];
    return (seen, () => Future.wait(subscriptions.map((s) => s.cancel())));
  }

  test('the request: GET, event-stream, format=export, query params', () async {
    final opened = client.nextConnection;
    final sub = db
        .ref('q')
        .orderByChild('n')
        .limitToFirst(2)
        .onValue
        .listen(null);
    final connection = await opened;
    expect(connection.request.method, 'GET');
    expect(connection.request.url.path, '/q.json');
    expect(connection.request.url.queryParameters, {
      'orderBy': '"n"',
      'limitToFirst': '2',
      'format': 'export',
    });
    await sub.cancel();
    await pumpEventQueue();
    expect(connection.aborted, isTrue);
  });

  test('initial put: child_added in order, then value', () async {
    final (seen, cancel) = collect(db.ref('q').orderByChild('n'), [
      EventType.value,
      EventType.childAdded,
    ]);
    final c = await client.nextConnection;
    c.put('/', {
      'a': {'n': 3},
      'b': {'n': 1},
      'c': {'n': 2},
    });
    await pumpEventQueue();
    expect(seen, [
      'child_added b after:null',
      'child_added c after:b',
      'child_added a after:c',
      'value q {"a":{"n":3},"b":{"n":1},"c":{"n":2}}',
    ]);
    await cancel();
  });

  test('an empty location gives one value null', () async {
    final (seen, cancel) = collect(db.ref('empty'), [
      EventType.value,
      EventType.childAdded,
    ]);
    (await client.nextConnection).put('/', null);
    await pumpEventQueue();
    expect(seen, ['value empty null']);
    await cancel();
  });

  test('put and patch produce removed, added, moved, changed, value', () async {
    final (seen, cancel) = collect(
      db.ref('q').orderByChild('n'),
      EventType.values,
    );
    final c = await client.nextConnection;
    c.put('/', {
      'a': {'n': 1},
      'b': {'n': 2},
      'c': {'n': 3},
    });
    await pumpEventQueue();
    seen.clear();

    c.patch('/', {
      'a': null,
      'd': {'n': 0},
      'c/n': -1,
      'b/x': true,
    });
    await pumpEventQueue();
    expect(seen, [
      'child_removed a',
      'child_added d after:c',
      'child_moved c after:null',
      'child_changed c after:null',
      'child_changed b after:d',
      'value q {"b":{"n":2,"x":true},"c":{"n":-1},"d":{"n":0}}',
    ]);
    seen.clear();

    // A put that changes nothing reports nothing.
    c.put('/b/n', 2);
    await pumpEventQueue();
    expect(seen, isEmpty);
    await cancel();
  });

  test('priorities in the stream move children of a plain location', () async {
    final (seen, cancel) = collect(db.ref('p'), [
      EventType.childMoved,
      EventType.value,
    ]);
    final c = await client.nextConnection;
    c.put('/', {
      'a': {'.value': 1, '.priority': 1},
      'b': {'.value': 2, '.priority': 2},
    });
    await pumpEventQueue();
    seen.clear();
    c.put('/a/.priority', 3);
    await pumpEventQueue();
    expect(seen, ['child_moved a after:b', 'value p {"a":1,"b":2}']);
    await cancel();
  });

  test('a limited window drops children that leave it', () async {
    // What the emulator sends for limitToFirst(2): entering children, never
    // the ones that leave.
    final query = db.ref('q').orderByChild('n').limitToFirst(2);
    final (seen, cancel) = collect(query, [
      EventType.childAdded,
      EventType.childRemoved,
      EventType.value,
    ]);
    final c = await client.nextConnection;
    c.put('/', {
      'b': {'n': 1},
      'c': {'n': 2},
    });
    await pumpEventQueue();
    seen.clear();
    c.patch('/', {
      'a': {'n': 3},
      'b': {'n': 9},
    });
    await pumpEventQueue();
    expect(seen, [
      'child_removed b',
      'child_added a after:c',
      'value q {"a":{"n":3},"c":{"n":2}}',
    ]);
    seen.clear();
    c.put('/e', {'n': 0});
    await pumpEventQueue();
    expect(seen, [
      'child_removed a',
      'child_added e after:null',
      'value q {"c":{"n":2},"e":{"n":0}}',
    ]);
    await cancel();
  });

  test('a range drops children whose value leaves it', () async {
    final query = db.ref('q').orderByChild('n').startAfter(1).endAt(5);
    final (seen, cancel) = collect(query, [EventType.value]);
    final c = await client.nextConnection;
    c.put('/', {
      'a': {'n': 2},
      'b': {'n': 5},
    });
    await pumpEventQueue();
    c.put('/a/n', 1);
    c.put('/b/n', 6);
    await pumpEventQueue();
    expect(seen, [
      'value q {"a":{"n":2},"b":{"n":5}}',
      'value q {"b":{"n":5}}',
      'value q null',
    ]);
    await cancel();
  });

  test('listeners of one query share one connection; a late one gets the '
      'current data', () async {
    final first = db.ref('q').onValue.listen(null);
    final c = await client.nextConnection;
    c.put('/', {'x': 1, 'y': 2});
    await pumpEventQueue();

    final added = <String>[];
    final values = <String>[];
    final second = db
        .ref('q')
        .onChildAdded
        .listen((e) => added.add(describe(e)));
    final third = db.ref('q').onValue.listen((e) => values.add(describe(e)));
    await pumpEventQueue();
    expect(client.connections, hasLength(1));
    expect(added, ['child_added x after:null', 'child_added y after:x']);
    expect(values, ['value q {"x":1,"y":2}']);

    await first.cancel();
    await second.cancel();
    await pumpEventQueue();
    expect(c.aborted, isFalse);
    await third.cancel();
    await pumpEventQueue();
    expect(c.aborted, isTrue);
  });

  test('different queries use different connections', () async {
    final a = db.ref('q').onValue.listen(null);
    final b = db.ref('q').limitToFirst(1).onValue.listen(null);
    await pumpEventQueue();
    expect(client.connections, hasLength(2));
    await a.cancel();
    await b.cancel();
  });

  test('cancel ends the stream with permission-denied', () async {
    final errors = <Object>[];
    final done = Completer<void>();
    db
        .ref('q')
        .onValue
        .listen(null, onError: errors.add, onDone: done.complete);
    final c = await client.nextConnection;
    c.put('/', 1);
    c.raw('event: cancel\ndata: Permission denied\n\n');
    await done.future;
    expect(
      errors.single,
      isDatabaseException(
        DatabaseErrorCode.permissionDenied,
        'Permission denied',
      ),
    );
    expect(c.aborted, isTrue);
  });

  test('a denial at connect ends the stream without retrying', () async {
    client.nextStatus = (401, 'Permission denied');
    await expectLater(
      db.ref('q').onValue,
      emitsError(isDatabaseException(DatabaseErrorCode.permissionDenied)),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(client.connections, isEmpty);
  });

  test('auth_revoked reconnects at once; the reconnect reports only '
      'changes', () async {
    final (seen, cancel) = collect(db.ref('q'), [
      EventType.value,
      EventType.childAdded,
    ]);
    final first = await client.nextConnection;
    first.put('/', {'a': 1});
    await pumpEventQueue();
    seen.clear();

    final reconnect = client.nextConnection;
    first.raw('event: auth_revoked\ndata: credential is no longer valid\n\n');
    final second = await reconnect;
    expect(first.aborted, isTrue);
    second.put('/', {'a': 1});
    await pumpEventQueue();
    expect(seen, isEmpty);
    second.put('/', {'a': 1, 'b': 2});
    await pumpEventQueue();
    expect(seen, ['child_added b after:a', 'value q {"a":1,"b":2}']);
    await cancel();
  });

  test('silence past the keep-alive timeout reconnects; keep-alive resets '
      'it', () async {
    final service = DatabaseService(
      client: client,
      databaseURL: testDatabaseUrl,
      streamTiming: const DatabaseStreamTiming(
        keepAliveTimeout: Duration(milliseconds: 300),
        initialBackoff: Duration(milliseconds: 10),
      ),
    );
    addTearDown(service.delete);
    final sub = service.database().ref('q').onValue.listen(null);
    final first = await client.nextConnection;
    first.put('/', 1);
    // Keep-alives every 100 ms hold the connection past 300 ms.
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      first.event('keep-alive', null);
    }
    expect(client.connections, hasLength(1));
    // Then silence: the stream is dropped and reopened.
    final second = await client.nextConnection.timeout(
      const Duration(seconds: 2),
    );
    expect(first.aborted, isTrue);
    expect(second, isNot(same(first)));
    await sub.cancel();
  });

  test('a server that closes the stream is reconnected with backoff', () async {
    final sub = db.ref('q').onValue.listen(null);
    for (var i = 0; i < 4; i++) {
      final c = await client.nextConnection.timeout(const Duration(seconds: 2));
      await c.end();
    }
    expect(client.connections.length, greaterThanOrEqualTo(4));
    await sub.cancel();
  });

  test('once(childAdded) is the first child', () async {
    final once = db.ref('q').once(EventType.childAdded);
    (await client.nextConnection).put('/', {'b': 2, 'a': 1});
    final snapshot = await once;
    expect(snapshot.key, 'a');
    await pumpEventQueue();
    expect(client.connections.single.aborted, isTrue);
  });

  test('deleting the service closes listeners', () async {
    final service = DatabaseService(
      client: client,
      databaseURL: testDatabaseUrl,
    );
    final done = Completer<void>();
    service.database().ref('q').onValue.listen(null, onDone: done.complete);
    final c = await client.nextConnection;
    await service.delete();
    await done.future;
    expect(c.aborted, isTrue);
  });
}
