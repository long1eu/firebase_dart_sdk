// Functions specification v3, §5.11 rule 6: caps on bytes as `package:http` delivers them
// (decompressed). Unary 2xx body 32 MiB; non-2xx body 1 MiB, cut with the status kept; one SSE
// event 32 MiB. Endless bodies run in real async (they produce a chunk on every event-loop turn).
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';

const int _mib = 1024 * 1024;
const int _successCap = 32 * _mib;
const int _errorCap = _mib;
const String _tooLarge = 'Response is larger than 32 MiB.';

/// A chunk of [size] bytes of `a`, which keeps a JSON string or an SSE line going.
Uint8List _letters(int size) => Uint8List(size)..fillRange(0, size, 0x61);

/// A JSON body of exactly [length] bytes: `{"result":"aaa…"}`.
Uint8List _resultOfLength(int length) {
  const String head = '{"result":"';
  const String tail = '"}';
  final Uint8List body = _letters(length);
  body.setRange(0, head.length, utf8.encode(head));
  body.setRange(length - tail.length, length, utf8.encode(tail));
  return body;
}

/// An error envelope of exactly [length] bytes: `{"error":{"status":"NOT_FOUND","message":"aaa…"}}`.
Uint8List _envelopeOfLength(int length) {
  const String head = '{"error":{"status":"NOT_FOUND","message":"';
  const String tail = '"}}';
  final Uint8List body = _letters(length);
  body.setRange(0, head.length, utf8.encode(head));
  body.setRange(length - tail.length, length, utf8.encode(tail));
  return body;
}

/// [prefix], then [chunk] for ever.
Iterable<List<int>> _endlessAfter(List<int> prefix, List<int> chunk) sync* {
  yield prefix;
  yield* repeatChunk(chunk);
}

FirebaseFunctions _open(http.Client client) {
  final FirebaseFunctions functions = FirebaseFunctions(
    testApp(),
    httpClient: client,
    onWarning: (String _) {},
  );
  addTearDown(functions.close);
  return functions;
}

Future<FirebaseFunctionsException> _failure(Future<Object?> future) async {
  try {
    await future;
  } on FirebaseFunctionsException catch (error) {
    return error;
  }
  fail('expected a FirebaseFunctionsException');
}

Future<FirebaseFunctionsException> _streamFailure(
  Stream<CallableStreamEvent> stream,
) async {
  final List<Object> errors = <Object>[];
  await stream.handleError(errors.add).drain<void>();
  return errors.single as FirebaseFunctionsException;
}

/// Waits until [condition] holds, polling every 10 ms for at most 20 s.
Future<void> _waitUntil(bool Function() condition, String what) async {
  final Stopwatch stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > const Duration(seconds: 20)) {
      fail('timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Checks that the client stopped reading [body] near [cap] (at most two chunks of [chunk] past it).
Future<void> _expectStoppedNear(FakeBody body, int cap, int chunk) async {
  await _waitUntil(() => body.isClosed || body.cancelled, 'the body to stop');
  expect(body.bytesRead, lessThanOrEqualTo(cap + 2 * chunk));
}

void main() {
  group('§5.11 rule 6: unary 2xx body, 32 MiB', () {
    test('endless 2xx body stops at 32 MiB', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.generated(
          () => _endlessAfter(utf8.encode('{"result":"'), _letters(_mib)),
          headers: jsonHeaders,
        ),
      );
      final FirebaseFunctionsException error = await _failure(
        _open(server).httpsCallable('f').call(),
      );
      expect(error.code, 'internal');
      expect(error.message, _tooLarge);
      expect(error.httpStatus, isNull);
      expect(error.cause, isNull);
      await _expectStoppedNear(server.exchanges.single.body, _successCap, _mib);
      expect(server.exchanges.single.request.aborted, isTrue);
    });

    test('a 2xx body of exactly 32 MiB is read', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.chunks(
          chunksOf(_resultOfLength(_successCap), _mib),
          headers: jsonHeaders,
        ),
      );
      final HttpsCallableResult result = await _open(
        server,
      ).httpsCallable('f').call();
      expect((result.data! as String).length, _successCap - 13);
    });

    test('a 2xx body of 32 MiB + 1 byte → internal', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.chunks(
          chunksOf(_resultOfLength(_successCap + 1), _mib),
          headers: jsonHeaders,
        ),
      );
      final FirebaseFunctionsException error = await _failure(
        _open(server).httpsCallable('f').call(),
      );
      expect(error.code, 'internal');
      expect(error.message, _tooLarge);
    });

    test('endless JSON answer to a stream request stops at 32 MiB', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.generated(
          () => _endlessAfter(utf8.encode('{"result":"'), _letters(_mib)),
          headers: jsonHeaders,
        ),
      );
      final FirebaseFunctionsException error = await _streamFailure(
        _open(server).httpsCallable('f').stream(),
      );
      expect(error.code, 'internal');
      expect(error.message, _tooLarge);
      expect(error.httpStatus, 200);
      await _expectStoppedNear(server.exchanges.single.body, _successCap, _mib);
    });
  });

  group('§5.11 rule 6: non-2xx body, cut at 1 MiB with the status kept', () {
    for (final int status in <int>[400, 404, 500, 503]) {
      test('endless error body cut at 1 MiB (HTTP $status)', () async {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.endless(
            _letters(64 * 1024),
            status: status,
            headers: htmlHeaders,
          ),
        );
        final FirebaseFunctionsException error = await _failure(
          _open(server).httpsCallable('f').call(),
        );
        expect(error.httpStatus, status);
        expect(error.code, switch (status) {
          400 => 'invalid-argument',
          404 => 'not-found',
          500 => 'internal',
          _ => 'unavailable',
        });
        expect(
          error.message,
          'The server answered HTTP $status without a callable error body.',
        );
        await _expectStoppedNear(
          server.exchanges.single.body,
          _errorCap,
          64 * 1024,
        );
      });
    }

    test('an endless error body that starts as an envelope is cut: not JSON, '
        'so the status decides', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.generated(
          () => _endlessAfter(
            utf8.encode('{"error":{"status":"NOT_FOUND","message":"'),
            _letters(64 * 1024),
          ),
          status: 500,
          headers: jsonHeaders,
        ),
      );
      final FirebaseFunctionsException error = await _failure(
        _open(server).httpsCallable('f').call(),
      );
      expect(error.code, 'internal');
      expect(error.httpStatus, 500);
      expect(error.details, isNull);
    });

    test('an error envelope of exactly 1 MiB is read; its message is cut at '
        '1 KiB', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.chunks(
          <List<int>>[_envelopeOfLength(_errorCap)],
          status: 500,
          headers: jsonHeaders,
        ),
      );
      final FirebaseFunctionsException error = await _failure(
        _open(server).httpsCallable('f').call(),
      );
      expect(error.code, 'not-found');
      expect(error.httpStatus, 500);
      expect(error.message, 'a' * 1024);
    });

    test(
      'an error envelope of 1 MiB + 1 byte is cut: the status decides',
      () async {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.chunks(
            <List<int>>[_envelopeOfLength(_errorCap + 1)],
            status: 500,
            headers: jsonHeaders,
          ),
        );
        final FirebaseFunctionsException error = await _failure(
          _open(server).httpsCallable('f').call(),
        );
        expect(error.code, 'internal');
        expect(error.httpStatus, 500);
        expect(
          error.message,
          'The server answered HTTP 500 without a callable error body.',
        );
      },
    );

    test('endless error body to a stream request cut at 1 MiB', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.endless(
          _letters(64 * 1024),
          status: 404,
          headers: htmlHeaders,
        ),
      );
      final FirebaseFunctionsException error = await _streamFailure(
        _open(server).httpsCallable('f').stream(),
      );
      expect(error.code, 'not-found');
      expect(error.httpStatus, 404);
      await _expectStoppedNear(
        server.exchanges.single.body,
        _errorCap,
        64 * 1024,
      );
    });
  });

  group('§5.11 rule 6: one SSE event, 32 MiB', () {
    test('endless SSE event stops at 32 MiB', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.generated(
          () => _endlessAfter(
            utf8.encode('${sseMessage(1)}data: {"message":"'),
            _letters(_mib),
          ),
          headers: sseHeaders,
        ),
      );
      final List<CallableStreamEvent> events = <CallableStreamEvent>[];
      final List<Object> errors = <Object>[];
      await _open(
        server,
      ).httpsCallable('f').stream().handleError(errors.add).forEach(events.add);
      expect(events, hasLength(1));
      expect((events.single as CallableMessage).data, 1);
      final FirebaseFunctionsException error =
          errors.single as FirebaseFunctionsException;
      expect(error.code, 'internal');
      expect(error.message, _tooLarge);
      expect(error.httpStatus, 200);
      await _expectStoppedNear(server.exchanges.single.body, _successCap, _mib);
    });

    test('endless SSE comment line stops at 32 MiB too', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.generated(
          () => _endlessAfter(utf8.encode(': '), _letters(_mib)),
          headers: sseHeaders,
        ),
      );
      final FirebaseFunctionsException error = await _streamFailure(
        _open(server).httpsCallable('f').stream(),
      );
      expect(error.code, 'internal');
      expect(error.message, _tooLarge);
      await _expectStoppedNear(server.exchanges.single.body, _successCap, _mib);
    });
  });

  group('§5.11 rule 6: a gzip bomb served through HttpServer stops at the cap', () {
    late HttpServer server;
    late http.Client client;
    late Future<void> Function(HttpRequest request) onRequest;
    late Completer<void> sourceCancelled;

    setUp(() async {
      sourceCancelled = Completer<void>();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest request) => unawaited(onRequest(request)));
      client = http.Client();
    });

    tearDown(() async {
      client.close();
      await server.close(force: true);
    });

    Uri url() => Uri.parse('http://127.0.0.1:${server.port}/f');

    /// Answers [request] with [status] and [source] gzipped; true when the client went away first.
    ///
    /// When the client goes away, dart:io may end `addStream` normally instead of throwing; it
    /// then cancels the source; [endless] completes [sourceCancelled] once its generator stops
    /// (on its next step, so the check awaits it).
    Future<bool> sendGzip(
      HttpRequest request,
      int status,
      Stream<List<int>> source, {
      ContentType? contentType,
    }) async {
      final HttpResponse response = request.response
        ..statusCode = status
        ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
        ..headers.contentType = contentType ?? ContentType.json;
      try {
        await response.addStream(source.transform(gzip.encoder));
        await response.close();
      } on Object {
        return true;
      }
      try {
        await sourceCancelled.future.timeout(const Duration(seconds: 5));
        return true;
      } on TimeoutException {
        return false;
      }
    }

    Stream<List<int>> endless(List<int> prefix, List<int> chunk) async* {
      try {
        yield prefix;
        while (true) {
          await Future<void>.delayed(Duration.zero);
          yield chunk;
        }
      } finally {
        sourceCancelled.complete();
      }
    }

    test('a gzip bomb served through HttpServer stops at the cap: '
        'an endless 2xx body (decompressed) → internal', () async {
      final Completer<bool> clientLeft = Completer<bool>();
      onRequest = (HttpRequest request) async {
        await request.drain<void>();
        clientLeft.complete(
          await sendGzip(
            request,
            200,
            endless(utf8.encode('{"result":"'), _letters(_mib)),
          ),
        );
      };
      final FirebaseFunctionsException error = await _failure(
        _open(client).httpsCallableFromUrl(url()).call(),
      );
      expect(error.code, 'internal');
      expect(error.message, _tooLarge);
      expect(error.httpStatus, isNull);
      expect(
        await clientLeft.future.timeout(const Duration(seconds: 20)),
        isTrue,
      );
    });

    test(
      'a finite gzip body of 33 MiB decompressed, small on the wire → internal',
      () async {
        onRequest = (HttpRequest request) async {
          await request.drain<void>();
          await sendGzip(
            request,
            200,
            Stream<List<int>>.fromIterable(
              chunksOf(_resultOfLength(33 * _mib), _mib),
            ),
          );
        };
        final FirebaseFunctionsException error = await _failure(
          _open(client).httpsCallableFromUrl(url()).call(),
        );
        expect(error.code, 'internal');
        expect(error.message, _tooLarge);
      },
    );

    test('a gzip body of 31 MiB decompressed is read', () async {
      onRequest = (HttpRequest request) async {
        await request.drain<void>();
        await sendGzip(
          request,
          200,
          Stream<List<int>>.fromIterable(
            chunksOf(_resultOfLength(31 * _mib), _mib),
          ),
        );
      };
      final HttpsCallableResult result = await _open(
        client,
      ).httpsCallableFromUrl(url()).call();
      expect((result.data! as String).length, 31 * _mib - 13);
    });

    test(
      'an endless gzip 500 body is cut at 1 MiB; the status stays',
      () async {
        final Completer<bool> clientLeft = Completer<bool>();
        onRequest = (HttpRequest request) async {
          await request.drain<void>();
          clientLeft.complete(
            await sendGzip(
              request,
              500,
              endless(utf8.encode('<html>'), _letters(_mib)),
              contentType: ContentType.html,
            ),
          );
        };
        final FirebaseFunctionsException error = await _failure(
          _open(client).httpsCallableFromUrl(url()).call(),
        );
        expect(error.code, 'internal');
        expect(error.httpStatus, 500);
        expect(
          error.message,
          'The server answered HTTP 500 without a callable error body.',
        );
        expect(
          await clientLeft.future.timeout(const Duration(seconds: 20)),
          isTrue,
        );
      },
    );

    test('an endless gzip SSE event stops at 32 MiB', () async {
      final Completer<bool> clientLeft = Completer<bool>();
      onRequest = (HttpRequest request) async {
        await request.drain<void>();
        clientLeft.complete(
          await sendGzip(
            request,
            200,
            endless(utf8.encode('data: {"message":"'), _letters(_mib)),
            contentType: ContentType('text', 'event-stream'),
          ),
        );
      };
      final FirebaseFunctionsException error = await _streamFailure(
        _open(client).httpsCallableFromUrl(url()).stream(),
      );
      expect(error.code, 'internal');
      expect(error.message, _tooLarge);
      expect(
        await clientLeft.future.timeout(const Duration(seconds: 20)),
        isTrue,
      );
    });
  });
}
