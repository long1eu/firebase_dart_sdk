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

// Limits and timeouts: a server (or a network) that misbehaves gets a typed
// error or a bounded retry, never a spin, a hang or unbounded memory.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:firebase_admin_database_prototype/src/database/database.dart'
    show DatabaseStreamTiming;
import 'package:firebase_admin_database_prototype/src/database/sse_parser.dart';
import 'package:http/http.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'listen_test.dart' show FakeSseClient;

/// Answers every event-stream request with [script] and then keeps the
/// connection open; counts the connections.
class ScriptedSseClient extends BaseClient {
  ScriptedSseClient(this.script);

  final String Function(int connection) script;
  int connections = 0;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    final body = StreamController<List<int>>();
    if (request case Abortable(:final abortTrigger?)) {
      unawaited(abortTrigger.then((_) => body.close()));
    }
    body.add(utf8.encode(script(connections++)));
    return StreamedResponse(body.stream, 200);
  }
}

/// Never answers; records aborted requests.
class SilentClient extends BaseClient {
  final requests = <BaseRequest>[];
  int aborted = 0;

  @override
  Future<StreamedResponse> send(BaseRequest request) {
    requests.add(request);
    final never = Completer<StreamedResponse>();
    if (request case Abortable(:final abortTrigger?)) {
      unawaited(
        abortTrigger.then((_) {
          aborted++;
          never.completeError(RequestAbortedException(request.url));
        }),
      );
    }
    return never.future;
  }
}

const _revoked = 'event: auth_revoked\ndata: credential is no longer valid\n\n';
const _put = 'event: put\ndata: {"path":"/","data":1}\n\n';

void main() {
  DatabaseService serviceOf(
    Client client, {
    DatabaseStreamTiming timing = const DatabaseStreamTiming(
      keepAliveTimeout: Duration(seconds: 5),
      initialBackoff: Duration(milliseconds: 10),
      maxBackoff: Duration(milliseconds: 40),
    ),
  }) {
    final service = DatabaseService(
      client: client,
      databaseURL: testDatabaseUrl,
      streamTiming: timing,
    );
    addTearDown(service.delete);
    return service;
  }

  group('auth_revoked', () {
    test('a server that always revokes fails the stream with '
        'unauthenticated after three connections', () async {
      final client = ScriptedSseClient((_) => _revoked);
      final db = serviceOf(client).database();
      await expectLater(
        db.ref('q').onValue,
        emitsInOrder([
          emitsError(
            isDatabaseException(
              DatabaseErrorCode.unauthenticated,
              '3 listener connections in a row',
            ),
          ),
          emitsDone,
        ]),
      ).timeout(const Duration(seconds: 5));
      expect(client.connections, 3);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(client.connections, 3, reason: 'no reconnect after the failure');
    });

    test('revocations before any data are spaced by the backoff', () async {
      final client = ScriptedSseClient((_) => _revoked);
      final db = serviceOf(
        client,
        timing: const DatabaseStreamTiming(
          initialBackoff: Duration(milliseconds: 200),
          maxBackoff: Duration(seconds: 1),
          maxAuthRevocations: 1000,
        ),
      ).database();
      final subscription = db.ref('q').onValue.listen(null, onError: (_) {});
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await subscription.cancel();
      // 0 ms, then >= 100 ms, then >= 200 ms more: at most 3, not thousands.
      expect(client.connections, inInclusiveRange(2, 3));
    });

    test('a server that sends data and revokes every time is not reconnected '
        'in a loop', () async {
      final client = ScriptedSseClient((_) => '$_put$_revoked');
      final db = serviceOf(
        client,
        timing: const DatabaseStreamTiming(
          initialBackoff: Duration(milliseconds: 200),
          maxBackoff: Duration(seconds: 1),
        ),
      ).database();
      final errors = <Object>[];
      final subscription = db
          .ref('q')
          .onValue
          .listen(null, onError: errors.add);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await subscription.cancel();
      // One reconnect at once, the next ones after the backoff.
      expect(client.connections, inInclusiveRange(2, 4));
      expect(errors, isEmpty, reason: 'data resets the revocation count');
    });

    test('data between revocations resets the count', () async {
      // Revoked twice, then data, then revoked twice again: never three in
      // a row, so the stream stays up.
      final client = ScriptedSseClient((n) => n % 3 == 2 ? _put : _revoked);
      final db = serviceOf(client).database();
      final errors = <Object>[];
      final subscription = db
          .ref('q')
          .onValue
          .listen(null, onError: errors.add);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(client.connections, 3);
      expect(errors, isEmpty);
      await subscription.cancel();
    });
  });

  group('liveness', () {
    test('bytes of an unfinished event keep the connection alive', () async {
      final client = FakeSseClient();
      final db = serviceOf(
        client,
        timing: const DatabaseStreamTiming(
          keepAliveTimeout: Duration(milliseconds: 250),
          initialBackoff: Duration(milliseconds: 10),
        ),
      ).database();
      final values = <Object?>[];
      final subscription = db
          .ref('q')
          .onValue
          .listen((e) => values.add(e.snapshot.val()));
      final connection = await client.nextConnection;
      // One large put that takes 800 ms to arrive, in pieces.
      connection.raw('event: put\ndata: {"path":"/","data":"');
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        connection.raw('x' * 10);
      }
      connection.raw('"}\n\n');
      await pumpEventQueue();
      expect(client.connections, hasLength(1));
      expect(connection.aborted, isFalse);
      expect(values, ['x' * 80]);
      await subscription.cancel();
    });

    test('a connect that gets no answer is aborted and retried', () async {
      final client = SilentClient();
      final db = serviceOf(
        client,
        timing: const DatabaseStreamTiming(
          keepAliveTimeout: Duration(milliseconds: 50),
          initialBackoff: Duration(milliseconds: 10),
          maxBackoff: Duration(milliseconds: 20),
        ),
      ).database();
      final subscription = db.ref('q').onValue.listen(null);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(client.requests.length, greaterThanOrEqualTo(2));
      // Every attempt but the one still waiting was aborted.
      expect(client.aborted, client.requests.length - 1);
      await subscription.cancel();
      await pumpEventQueue();
      expect(client.aborted, client.requests.length);
    });

    test('a plain request that gets no answer is aborted with '
        'unavailable', () async {
      final client = SilentClient();
      final db = serviceOf(
        client,
        timing: const DatabaseStreamTiming(
          requestTimeout: Duration(milliseconds: 50),
        ),
      ).database();
      await expectLater(
        db.ref('a').get(),
        throwsDatabaseException(DatabaseErrorCode.unavailable, 'no progress'),
      );
      await expectLater(
        db.ref('a').set(1),
        throwsDatabaseException(DatabaseErrorCode.unavailable),
      );
      await pumpEventQueue();
      expect(client.aborted, 2);
    });

    test('a response body that stalls is aborted with unavailable', () async {
      final bodies = <StreamController<List<int>>>[];
      final client = _FunctionClient((request) {
        final body = StreamController<List<int>>()..add(utf8.encode('{"a":'));
        bodies.add(body);
        return StreamedResponse(body.stream, 200);
      });
      final db = serviceOf(
        client,
        timing: const DatabaseStreamTiming(
          requestTimeout: Duration(milliseconds: 50),
        ),
      ).database();
      await expectLater(
        db.ref('a').get(),
        throwsDatabaseException(DatabaseErrorCode.unavailable),
      );
      expect(bodies.single.hasListener, isFalse, reason: 'body cancelled');
    });
  });

  group('event stream limits', () {
    Future<List<Object>> parse(List<String> chunks, int maxLength) async {
      final seen = <Object>[];
      final done = Completer<void>();
      Stream<List<int>>.fromIterable(chunks.map(utf8.encode))
          .transform(SseParser(maxLength: maxLength))
          .listen(
            (e) => seen.add('${e.event}|${e.data}'),
            onError: seen.add,
            onDone: done.complete,
          );
      await done.future;
      return seen;
    }

    test('a line at the limit passes; one past it is an error and the '
        'end', () async {
      final atLimit = 'data: ${'x' * 94}'; // 100 characters
      expect(await parse(['$atLimit\n\n'], 100), ['message|${'x' * 94}']);
      final seen = await parse(['data: 1\n\n', '${atLimit}x\n\n', _put], 100);
      expect(seen, ['message|1', isA<SseTooLongException>()]);
    });

    test('a line with no end is cut off at the limit, whatever the '
        'chunks', () async {
      for (final size in [1, 7, 64, 1000]) {
        final seen = await parse([
          for (var i = 0; i < 2000; i += size) 'y' * size,
        ], 500);
        expect(seen, [isA<SseTooLongException>()], reason: 'chunks of $size');
      }
    });

    test('the data lines of one event share the limit', () async {
      final seen = await parse([
        for (var i = 0; i < 30; i++) 'data: ${'z' * 10}\n',
        '\n',
      ], 200);
      expect(seen, [isA<SseTooLongException>()]);
    });

    test('a retry too large for an int is ignored', () async {
      final events = await Stream<List<int>>.value(
        utf8.encode('retry: 99999999999999999999999\ndata: a\n\n'),
      ).transform(const SseParser()).toList();
      expect(events.single.retry, isNull);
    });

    test('an event past the limit ends the listener with too-big and no '
        'reconnect', () async {
      final client = ScriptedSseClient(
        (_) => 'event: put\ndata: {"path":"/","data":"${'x' * 500}"}\n\n',
      );
      final db = serviceOf(
        client,
        timing: const DatabaseStreamTiming(
          initialBackoff: Duration(milliseconds: 5),
          maxBackoff: Duration(milliseconds: 10),
          maxEventLength: 200,
        ),
      ).database();
      await expectLater(
        db.ref('q').onValue,
        emitsInOrder([
          emitsError(isDatabaseException(DatabaseErrorCode.tooBig)),
          emitsDone,
        ]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(client.connections, 1);
    });

    test('a huge retry: is capped at the longest backoff', () async {
      final client = FakeSseClient();
      final db = serviceOf(client).database(); // maxBackoff: 40 ms
      final subscription = db.ref('q').onValue.listen(null);
      final first = await client.nextConnection;
      first.raw('retry: 99999999999\n$_put');
      await pumpEventQueue();
      await first.end();
      await client.nextConnection.timeout(const Duration(seconds: 2));
      await subscription.cancel();
    });
  });

  group('responses that are not what they should be', () {
    test('a 200 that is not JSON is unknown-error', () async {
      final http = FakeHttp((_) => Response('<html>proxy</html>', 200));
      final db = testDatabase(http);
      await expectLater(
        db.ref('a').get(),
        throwsDatabaseException(DatabaseErrorCode.unknownError, 'not JSON'),
      );
      await expectLater(
        db.ref('a').transaction((v) => const TransactionUpdate.set(1)),
        throwsDatabaseException(DatabaseErrorCode.unknownError, 'not JSON'),
      );
      await expectLater(
        db.getRulesJSON(),
        throwsDatabaseException(DatabaseErrorCode.internalError, 'not JSON'),
      );
    });

    test('a FormatException of the transaction handler is not '
        'rewrapped', () async {
      final http = FakeHttp((_) => json(1, headers: {'etag': 'e1'}));
      await expectLater(
        testDatabase(
          http,
        ).ref('a').transaction((v) => throw const FormatException('mine')),
        throwsFormatException,
      );
    });

    test('invalid UTF-8 and broken gzip are unknown-error', () async {
      for (final bytes in [
        [0x22, 0xff, 0xfe, 0x22],
        [0x1f, 0x8b, 0x08, 0x00, 0x01, 0x02],
      ]) {
        final client = _FunctionClient(
          (_) => StreamedResponse(Stream.value(bytes), 200),
        );
        await expectLater(
          serviceOf(client).database().ref('a').get(),
          throwsDatabaseException(DatabaseErrorCode.unknownError),
        );
      }
    });
  });

  // Realtime Database serves at most 256 MB in one response; the tests lower
  // the limit, so that they need no such body.
  group('the size of a response body is bounded', () {
    const limit = 1024 * 1024;
    const timing = DatabaseStreamTiming(maxResponseBytes: limit);

    /// Spaces and then the JSON number 1, [length] bytes in all.
    Uint8List paddedOne(int length) => Uint8List(length)
      ..fillRange(0, length - 1, 0x20)
      ..[length - 1] = 0x31;

    test('the default limit is 256 MiB, the largest response the service '
        'sends', () {
      expect(const DatabaseStreamTiming().maxResponseBytes, 256 * 1024 * 1024);
    });

    test('a small gzip body that inflates past the limit is too-big', () async {
      final wire = gzip.encode(paddedOne(64 * limit));
      expect(wire.length, lessThan(limit ~/ 8));
      final client = _FunctionClient(
        (_) => StreamedResponse(Stream.value(wire), 200),
      );
      await expectLater(
        serviceOf(client, timing: timing).database().ref('a').get(),
        throwsDatabaseException(DatabaseErrorCode.tooBig, 'inflates to'),
      );
    });

    test('a gzip body that inflates to one byte past the limit is too-big, '
        'one that inflates to the limit is read', () async {
      var length = limit + 1;
      final client = _FunctionClient(
        (_) =>
            StreamedResponse(Stream.value(gzip.encode(paddedOne(length))), 200),
      );
      final db = serviceOf(client, timing: timing).database();
      await expectLater(
        db.ref('a').get(),
        throwsDatabaseException(DatabaseErrorCode.tooBig, '$limit bytes'),
      );
      length = limit;
      expect((await db.ref('a').get()).val(), 1);
    });

    test('a body longer than the limit is too-big and is not read to the '
        'end', () async {
      var sent = 0;
      var cancelled = false;
      var aborted = false;
      final client = _FunctionClient((request) {
        if (request case Abortable(:final abortTrigger?)) {
          unawaited(abortTrigger.then((_) => aborted = true));
        }
        // An endless body, 64 KiB per event.
        late final StreamController<List<int>> body;
        body = StreamController<List<int>>(
          onListen: () async {
            while (!cancelled) {
              body.add(Uint8List(64 * 1024)..fillRange(0, 64 * 1024, 0x20));
              sent += 64 * 1024;
              await Future<void>.delayed(Duration.zero);
            }
          },
          onCancel: () => cancelled = true,
        );
        return StreamedResponse(body.stream, 200);
      });
      await expectLater(
        serviceOf(
          client,
          timing: timing,
        ).database().ref('a').get().timeout(const Duration(seconds: 10)),
        throwsDatabaseException(DatabaseErrorCode.tooBig, '$limit bytes'),
      );
      expect(cancelled, isTrue);
      expect(aborted, isTrue);
      expect(sent, lessThanOrEqualTo(limit + 2 * 64 * 1024));
    });

    test('a body of exactly the limit is read', () async {
      final client = _FunctionClient(
        (_) => StreamedResponse(
          Stream.fromIterable([
            paddedOne(limit).sublist(0, limit ~/ 2),
            paddedOne(limit).sublist(limit ~/ 2),
          ]),
          200,
        ),
      );
      final snapshot = await serviceOf(
        client,
        timing: timing,
      ).database().ref('a').get();
      expect(snapshot.val(), 1);
    });
  });

  group('databaseAuthVariableOverride', () {
    test('a value that is not JSON is invalid-argument at once', () {
      expect(
        () => DatabaseService(
          client: FakeHttp().client,
          databaseAuthVariableOverride: {'at': DateTime.utc(2026)},
        ),
        throwsDatabaseException(DatabaseErrorCode.invalidArgument, 'DateTime'),
      );
    });

    test('it is copied: later changes to the map change nothing', () async {
      final http = FakeHttp();
      final claims = <String, Object?>{'role': 'reader'};
      final override = <String, Object?>{'uid': 'u1', 'claims': claims};
      final service = DatabaseService(
        client: http.client,
        databaseURL: testDatabaseUrl,
        databaseAuthVariableOverride: override,
      );
      addTearDown(service.delete);
      claims['role'] = 'admin';
      override['uid'] = 'u2';
      await service.database().ref('a').get();
      expect(
        jsonDecode(http.last.url.queryParameters['auth_variable_override']!),
        {
          'uid': 'u1',
          'claims': {'role': 'reader'},
        },
      );
    });
  });

  group('update with .priority', () {
    late FakeHttp http;
    late Database db;
    setUp(() {
      http = FakeHttp();
      db = testDatabase(http);
    });

    test('.priority may be the last segment of an update path', () async {
      await db.ref('a').update({'.priority': 1, 'b/.priority': 'p', 'c': 2});
      expect(http.last.method, 'PATCH');
      expect(http.last.url.path, '/a.json');
      expect(jsonDecode(http.last.body), {
        '.priority': 1,
        'b/.priority': 'p',
        'c': 2,
      });
    });

    test('its value must be a priority', () {
      expect(
        () => db.ref('a').update({
          'b/.priority': {'x': 1},
        }),
        throwsArgumentError,
      );
      expect(
        () => db.ref('a').update({'.priority': double.nan}),
        throwsArgumentError,
      );
    });

    test('.priority elsewhere in a path, and other dot keys, are still '
        'rejected', () {
      for (final key in ['.priority/b', 'a/.priority/b', '.value', 'a/.sv']) {
        expect(
          () => db.ref().update({key: 1}),
          throwsArgumentError,
          reason: key,
        );
      }
      expect(http.requests, isEmpty);
    });

    test('a location and its priority in one update overlap', () {
      expect(
        () => db.ref().update({'a': 1, 'a/.priority': 2}),
        throwsArgumentError,
      );
    });
  });
}

class _FunctionClient extends BaseClient {
  _FunctionClient(this.respond);

  final StreamedResponse Function(BaseRequest request) respond;

  @override
  Future<StreamedResponse> send(BaseRequest request) async => respond(request);
}
