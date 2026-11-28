// AI Logic specification v3, §5.9 rules 3 and 5 and §6 row 9: every cap with an endless body, a
// gzip body that stops at the cap of its decompressed bytes, and the JSON depth guard of 128.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';

const int _mib = 1024 * 1024;
const int _generateCap = 64 * _mib;
const int _countCap = _mib;

/// The bound of the tests that push 256 MiB through the SSE decoder.
const Timeout _slow = Timeout(Duration(minutes: 2));

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// One MiB of `a`: not JSON, so only a cap can end a body made of it.
final List<int> _megabyte = List<int>.filled(_mib, 0x61);

/// The exception [future] fails with.
Future<FirebaseAIException> _failure(Future<Object?> future) async {
  try {
    await future;
  } on FirebaseAIException catch (error) {
    return error;
  }
  fail('expected a FirebaseAIException');
}

void _expectTooLarge(FirebaseAIException error, String message) {
  expect(error.code, 'response-too-large');
  expect(error.message, message);
  expect(error.httpStatus, isNull);
  expect(error.cause, isNull);
}

/// `{"x": [[…]]}` nested [depth] levels in all (the top-level object is level 1), plus [extra]
/// fields.
String _nested(int depth, {String extra = ''}) =>
    '{$extra"x":${'[' * (depth - 1)}${']' * (depth - 1)}}';

void main() {
  group('each cap with an endless body', () {
    test('generateContent success body: 64 MiB, request aborted', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.endless(_megabyte, headers: jsonHeaders),
      );
      final AiTestEnv env = AiTestEnv(server: server);
      final FirebaseAIException error = await _failure(
        env.googleAI().generativeModel(model: 'ok').generateContent(_prompt),
      );
      _expectTooLarge(
        error,
        'The response body is longer than its cap of $_generateCap bytes.',
      );
      final FakeExchange exchange = server.exchanges.single;
      // The abort trigger is completed with the failure; the fake records it one turn later.
      await pumpEventQueue();
      expect(exchange.request.aborted, isTrue);
      expect(exchange.body.bytesRead, greaterThan(_generateCap));
      expect(
        exchange.body.bytesRead,
        lessThanOrEqualTo(_generateCap + 2 * _mib),
      );
    });

    test('countTokens success body: 1 MiB, request aborted', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.endless(_megabyte, headers: jsonHeaders),
      );
      final AiTestEnv env = AiTestEnv(server: server);
      final FirebaseAIException error = await _failure(
        env.googleAI().generativeModel(model: 'ok').countTokens(_prompt),
      );
      _expectTooLarge(
        error,
        'The response body is longer than its cap of $_countCap bytes.',
      );
      final FakeExchange exchange = server.exchanges.single;
      // The abort trigger is completed with the failure; the fake records it one turn later.
      await pumpEventQueue();
      expect(exchange.request.aborted, isTrue);
      expect(exchange.body.bytesRead, lessThanOrEqualTo(3 * _mib));
    });

    test(
      'countTokens: a body of exactly 1 MiB is read, one byte more is not',
      () async {
        String body(int length) {
          const String head = '{"totalTokens":3,"pad":"';
          const String tail = '"}';
          return '$head${'a' * (length - head.length - tail.length)}$tail';
        }

        final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.text(
            body(_countCap),
            headers: jsonHeaders,
            chunkSize: 64 * 1024,
          ),
          ScriptedAnswer.text(
            body(_countCap + 1),
            headers: jsonHeaders,
            chunkSize: 64 * 1024,
          ),
        ]);
        final AiTestEnv env = AiTestEnv(server: server);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        expect((await model.countTokens(_prompt)).totalTokens, 3);
        _expectTooLarge(
          await _failure(model.countTokens(_prompt)),
          'The response body is longer than its cap of $_countCap bytes.',
        );
      },
    );

    for (final int status in <int>[400, 500]) {
      test('error body ($status): cut at 64 KiB, the status\'s code kept', () async {
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.generated(
            () => repeatChunk(_megabyte, count: 8),
            status: status,
            headers: jsonHeaders,
          ),
          // Aborts are only recorded, so a cancelled body shows the client stopped reading by itself.
          // The body ends a few MiB past the cap: a client that never stops fails instead of hanging.
          honourAbort: false,
        );
        final AiTestEnv env = AiTestEnv(server: server);
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        final String code = status == 400 ? 'invalid-argument' : 'internal';
        for (final Future<Object?> Function() call
            in <Future<Object?> Function()>[
              () => model.generateContent(_prompt),
              () => model.countTokens(_prompt),
              () => model.generateContentStream(_prompt).toList(),
            ]) {
          final FirebaseAIException error = await _failure(call());
          expect(error.code, code);
          expect(error.httpStatus, status);
          expect(
            error.message,
            'The server answered $status. The error body was cut at 64 KiB.',
          );
          expect(error.serverMessage, isNull);
          expect(error.serverStatus, isNull);
          expect(error.reason, isNull);
          expect(error.retryAfter, isNull);
        }
        for (final FakeExchange exchange in server.exchanges) {
          expect(exchange.body.bytesRead, lessThanOrEqualTo(2 * _mib));
          // Both on every path: the abort trigger completes (recorded one turn later) and the
          // subscription to the body is cancelled.
          await pumpEventQueue();
          expect(exchange.request.aborted, isTrue);
          expect(exchange.body.cancelled, isTrue);
        }
      });
    }

    test('one SSE event: 64 MiB → response-too-large, request aborted', () async {
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.generated(() sync* {
          yield utf8.encode('data: ');
          yield* repeatChunk(_megabyte, count: 72);
        }, headers: sseHeaders),
        // Aborts are only recorded, so a cancelled body shows the client stopped reading by itself.
        // The body ends a few MiB past the cap: a client that never stops fails instead of hanging.
        honourAbort: false,
      );
      final AiTestEnv env = AiTestEnv(server: server);
      final FirebaseAIException error = await _failure(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt)
            .toList(),
      );
      _expectTooLarge(
        error,
        'A stream event is longer than its cap of 64 MiB.',
      );
      expect(error.response, isNull);
      final FakeExchange exchange = server.exchanges.single;
      // Both: the abort trigger completes (recorded one turn later) and the body subscription is
      // cancelled.
      await pumpEventQueue();
      expect(exchange.request.aborted, isTrue);
      expect(exchange.body.cancelled, isTrue);
      expect(
        exchange.body.bytesRead,
        lessThanOrEqualTo(_generateCap + 2 * _mib),
      );
    });

    test('one stream: 256 MiB → response-too-large with the chunks so far', () async {
      final List<int> commentLine = <int>[
        ...utf8.encode(': '),
        ...List<int>.filled(_mib - 3, 0x61),
        0x0a,
      ];
      final FakeServer server = FakeServer(
        answer: ScriptedAnswer.generated(() sync* {
          yield utf8.encode(sseEvent(generateResponseJson(text: 'first')));
          yield* repeatChunk(commentLine, count: 264);
        }, headers: sseHeaders),
        // Aborts are only recorded, so a cancelled body shows the client stopped reading by itself.
        // The body ends a few MiB past the cap: a client that never stops fails instead of hanging.
        honourAbort: false,
      );
      final AiTestEnv env = AiTestEnv(server: server);
      final List<GenerateContentResponse> chunks = <GenerateContentResponse>[];
      final FirebaseAIException error = await _failure(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt)
            .forEach(chunks.add),
      );
      _expectTooLarge(error, 'The stream is longer than its cap of 256 MiB.');
      expect(chunks.single.text, 'first');
      expect(error.response?.text, 'first');
      final FakeExchange exchange = server.exchanges.single;
      // Both: the abort trigger completes (recorded one turn later) and the body subscription is
      // cancelled.
      await pumpEventQueue();
      expect(exchange.request.aborted, isTrue);
      expect(exchange.body.cancelled, isTrue);
      expect(exchange.body.bytesRead, greaterThan(255 * _mib));
      expect(exchange.body.bytesRead, lessThanOrEqualTo(258 * _mib));
    });
  });

  group('a gzip body served by HttpServer stops at the cap', () {
    late HttpServer server;
    late http.Client client;
    bool serving = true;

    setUp(() async {
      serving = true;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      client = http.Client();
    });

    tearDown(() async {
      serving = false;
      client.close();
      await server.close(force: true);
    });

    /// Serves, at the next request, a gzip body of [decompressedBytes] spaces (a JSON prefix that
    /// never becomes a document), written 1 MiB at a time. Completes with the number of bytes
    /// that went on the wire once the whole body was written.
    ///
    /// dart:io keeps reading a response body after its subscription is cancelled (it drains the
    /// connection), so the server always writes the whole body: its size is bounded for that
    /// reason, and [serving] stops it when the test ends.
    Future<int> serveGzip(int decompressedBytes) {
      final List<int> spaces = List<int>.filled(_mib, 0x20);
      final Completer<int> written = Completer<int>();
      server.listen((HttpRequest request) async {
        await request.drain<void>();
        final HttpResponse response = request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
        response.done.ignore();
        final _CountingSink wire = _CountingSink(response);
        final ByteConversionSink sink = gzip.encoder.startChunkedConversion(
          wire,
        );
        try {
          for (
            int sent = 0;
            sent < decompressedBytes && serving;
            sent += _mib
          ) {
            sink.add(spaces);
            await response.flush();
          }
          sink.close();
          await response.close();
          written.complete(wire.bytes);
        } on Object catch (error, stackTrace) {
          written.completeError(error, stackTrace);
        }
      });
      return written.future;
    }

    for (final (String task, int cap) in <(String, int)>[
      ('generateContent', _generateCap),
      ('countTokens', _countCap),
    ]) {
      test('$task: response-too-large at $cap decompressed bytes', () async {
        final Future<int> wireBytes = serveGzip(4 * cap);
        final AiTestEnv env = AiTestEnv();
        final GenerativeModel model = env
            .googleAI(
              httpClient: client,
              serverOrigin: Uri.parse('http://127.0.0.1:${server.port}'),
            )
            .generativeModel(model: 'ok');
        final FirebaseAIException error = await _failure(
          task == 'countTokens'
              ? model.countTokens(_prompt)
              : model.generateContent(_prompt),
        ).timeout(const Duration(seconds: 30));
        _expectTooLarge(
          error,
          'The response body is longer than its cap of $cap bytes.',
        );
        expect(
          await wireBytes.timeout(const Duration(seconds: 30)),
          lessThan(cap),
          reason: 'only the decompressed body is over the cap',
        );
      });
    }
  });

  group('exact SSE caps', () {
    const int eventCap = 64 * _mib;
    const int streamCap = 256 * _mib;

    /// One event whose `data:` line is [lineBytes] long, fed lazily in 1 MiB pieces:
    /// `data: {"pad":"aaa…"}` and its blank line.
    Iterable<List<int>> eventOfLine(int lineBytes) sync* {
      const String head = 'data: {"pad":"';
      const String tail = '"}';
      yield utf8.encode(head);
      int left = lineBytes - head.length - tail.length;
      while (left > 0) {
        final int size = left < _mib ? left : _mib;
        yield size == _mib ? _megabyte : List<int>.filled(size, 0x61);
        left -= size;
      }
      yield utf8.encode('$tail\n\n');
    }

    test('one event of exactly 64 MiB is delivered', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.generated(
            () => eventOfLine(eventCap),
            headers: sseHeaders,
          ),
        ),
      );
      final List<GenerateContentResponse> chunks = await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContentStream(_prompt)
          .toList();
      expect(chunks, hasLength(1));
      expect(
        (chunks.single.raw['pad']! as String).length,
        eventCap - 'data: {"pad":"'.length - '"}'.length,
      );
    });

    test('one event of 64 MiB + 1 byte is response-too-large', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.generated(
            () => eventOfLine(eventCap + 1),
            headers: sseHeaders,
          ),
        ),
      );
      _expectTooLarge(
        await _failure(
          env
              .googleAI()
              .generativeModel(model: 'ok')
              .generateContentStream(_prompt)
              .toList(),
        ),
        'A stream event is longer than its cap of 64 MiB.',
      );
    });

    /// A stream of exactly [total] bytes, fed lazily: one small event, then comment lines of at
    /// most 1 MiB each.
    Iterable<List<int>> streamOf(int total) sync* {
      final List<int> event = utf8.encode('data: {}\n\n');
      final Uint8List commentLine = _comment(_mib);
      yield event;
      int left = total - event.length;
      while (left > 0) {
        final int size = left < _mib ? left : _mib;
        yield size == _mib ? commentLine : _comment(size);
        left -= size;
      }
    }

    test('a stream of exactly 256 MiB completes', timeout: _slow, () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.generated(
            () => streamOf(streamCap),
            headers: sseHeaders,
          ),
        ),
      );
      final List<GenerateContentResponse> chunks = await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContentStream(_prompt)
          .toList();
      expect(chunks, hasLength(1));
      expect(env.server.exchanges.single.body.bytesRead, streamCap);
    });

    test(
      'a stream of 256 MiB + 1 byte is response-too-large',
      timeout: _slow,
      () async {
        final AiTestEnv env = AiTestEnv(
          server: FakeServer(
            answer: ScriptedAnswer.generated(
              () => streamOf(streamCap + 1),
              headers: sseHeaders,
            ),
          ),
        );
        final FirebaseAIException error = await _failure(
          env
              .googleAI()
              .generativeModel(model: 'ok')
              .generateContentStream(_prompt)
              .toList(),
        );
        _expectTooLarge(error, 'The stream is longer than its cap of 256 MiB.');
        expect(
          error.response,
          isNotNull,
          reason: 'the first event was emitted',
        );
      },
    );
  });

  group('request encoding depth', () {
    const String args = 'prompt[0].parts[0].functionCall.args';

    /// [leaf] inside [lists] nested lists.
    Object? nest(int lists, Object? leaf) {
      Object? value = leaf;
      for (int i = 0; i < lists; i++) {
        value = <Object?>[value];
      }
      return value;
    }

    List<Content> promptWith(Object? value) => <Content>[
      Content.model(<Part>[
        FunctionCall('f', <String, Object?>{'v': value}),
      ]),
    ];

    Future<ArgumentError> refusal(List<Content> prompt) async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.json(generateResponseJson())),
      );
      try {
        await env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContent(prompt);
      } on ArgumentError catch (error) {
        expect(env.server.requests, isEmpty);
        return error;
      }
      fail('expected an ArgumentError');
    }

    test('a value nested 128 deep encodes and is sent', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(answer: ScriptedAnswer.json(generateResponseJson())),
      );
      // args is level 0 and args.v level 1: 127 lists put the leaf at level 128.
      await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContent(promptWith(nest(127, 'leaf')));
      expect(env.server.requests, hasLength(1));
    });

    test('a NaN at level 128 is named by its full path', () async {
      final ArgumentError error = await refusal(
        promptWith(nest(127, double.nan)),
      );
      expect(error.name, '$args.v${'[0]' * 127}');
    });

    test(
      'a NaN below level 128 is named by its path cut at level 129',
      () async {
        final ArgumentError error = await refusal(
          promptWith(nest(200, double.nan)),
        );
        expect(error.name, '$args.v${'[0]' * 128}');
      },
    );
  });

  group('the JSON depth guard', () {
    test('depth 129 refused in a generateContent body; 128 accepted', () async {
      final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
        ScriptedAnswer.text(
          _nested(128, extra: '"candidates":[],'),
          headers: jsonHeaders,
        ),
        ScriptedAnswer.text(
          _nested(129, extra: '"candidates":[],'),
          headers: jsonHeaders,
        ),
      ]);
      final AiTestEnv env = AiTestEnv(server: server);
      final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
      final GenerateContentResponse accepted = await model.generateContent(
        _prompt,
      );
      expect(accepted.candidates, isEmpty);
      final FirebaseAIException error = await _failure(
        model.generateContent(_prompt),
      );
      expect(error.code, 'parse-failed');
      expect(
        error.message,
        'The response is not a JSON object within 128 levels of nesting, or is not valid UTF-8.',
      );
      expect(error.httpStatus, isNull);
    });

    test('depth 129 refused in a countTokens body', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          answer: ScriptedAnswer.text(
            _nested(129, extra: '"totalTokens":3,'),
            headers: jsonHeaders,
          ),
        ),
      );
      final FirebaseAIException error = await _failure(
        env.googleAI().generativeModel(model: 'ok').countTokens(_prompt),
      );
      expect(error.code, 'parse-failed');
    });

    test('depth 129 refused in an SSE event; 128 emitted', () async {
      final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
        sseBody(<Object?>[_nested(128, extra: '"candidates":[],')]),
        sseBody(<Object?>[generateResponseJson(text: 'first'), _nested(129)]),
      ]);
      final AiTestEnv env = AiTestEnv(server: server);
      final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
      final List<GenerateContentResponse> accepted = await model
          .generateContentStream(_prompt)
          .toList();
      expect(accepted, hasLength(1));
      final FirebaseAIException error = await _failure(
        model.generateContentStream(_prompt).toList(),
      );
      expect(error.code, 'parse-failed');
      expect(error.response?.text, 'first');
    });

    test('an error body nested 129 deep is not read; 128 is', () async {
      String envelope(int depth) {
        // Top object 1, "error" 2, "details" 3: the nested list adds the rest.
        final int lists = depth - 3;
        return '{"error":{"code":400,"status":"RESOURCE_EXHAUSTED","message":"slow down",'
            '"details":[${'[' * lists}${']' * lists}]}}';
      }

      final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
        ScriptedAnswer.text(envelope(128), status: 400, headers: jsonHeaders),
        ScriptedAnswer.text(envelope(129), status: 400, headers: jsonHeaders),
      ]);
      final AiTestEnv env = AiTestEnv(server: server);
      final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
      final FirebaseAIException read = await _failure(
        model.generateContent(_prompt),
      );
      expect(read.code, 'resource-exhausted');
      expect(read.serverMessage, 'slow down');
      final FirebaseAIException notRead = await _failure(
        model.generateContent(_prompt),
      );
      expect(
        notRead.code,
        'invalid-argument',
        reason: 'the HTTP status decides',
      );
      expect(notRead.httpStatus, 400);
      expect(notRead.serverMessage, isNull);
      expect(notRead.serverStatus, isNull);
    });
  });
}

/// Counts the bytes written to [_inner]; closing it does not close [_inner].
final class _CountingSink implements Sink<List<int>> {
  _CountingSink(this._inner);

  final IOSink _inner;

  /// The bytes written so far.
  int bytes = 0;

  @override
  void add(List<int> data) {
    bytes += data.length;
    _inner.add(data);
  }

  @override
  void close() {}
}

/// A comment line of [size] bytes: `:`, `a` repeated, and a line feed.
Uint8List _comment(int size) => Uint8List(size)
  ..fillRange(0, size, 0x61)
  ..[0] = 0x3a
  ..[size - 1] = 0x0a;
