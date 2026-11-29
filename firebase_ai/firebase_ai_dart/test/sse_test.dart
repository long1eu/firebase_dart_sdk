// This client's layer over the shared SseDecoder (spec §5.9 rule 6): how the decoder's events and
// errors become chunks and exceptions. The decoder's own parsing contract is tested in
// _firebase_transport_dart. Runs on the VM and in Chrome (tool/test_browser_ai.sh).
library;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

const int _mib = 1024 * 1024;

/// The events and errors of a stream, once it ended.
final class _Drained {
  final List<GenerateContentResponse> events = <GenerateContentResponse>[];
  final List<Object> errors = <Object>[];

  List<String?> get texts => <String?>[
    for (final GenerateContentResponse event in events) event.text,
  ];

  FirebaseAIException get exception {
    expect(errors, hasLength(1), reason: 'exactly one error: $errors');
    expect(errors.single, isA<FirebaseAIException>());
    return errors.single as FirebaseAIException;
  }
}

Future<_Drained> _drain(Stream<GenerateContentResponse> stream) async {
  final _Drained drained = _Drained();
  final Completer<void> done = Completer<void>();
  stream.listen(
    drained.events.add,
    onError: (Object error) => drained.errors.add(error),
    onDone: done.complete,
  );
  await done.future;
  return drained;
}

Stream<GenerateContentResponse> _stream(
  AiTestEnv env, {
  Duration? streamIdleTimeout = const Duration(seconds: 180),
}) => env
    .googleAI()
    .generativeModel(model: 'ok', streamIdleTimeout: streamIdleTimeout)
    .generateContentStream(_prompt);

/// Starts a stream on a live answer whose body stays open, and returns its exchange.
Future<(FakeExchange, StreamRecorder<GenerateContentResponse>)> _live(
  AiTestEnv env,
) async {
  env.server.enqueue(ScriptedAnswer.live(headers: sseHeaders));
  final StreamRecorder<GenerateContentResponse> recorder = StreamRecorder(
    _stream(env),
  );
  await pumpEventQueue();
  expect(env.server.exchanges, hasLength(1));
  return (env.server.exchanges.single, recorder);
}

FirebaseAIException _single(StreamRecorder<GenerateContentResponse> recorder) {
  expect(recorder.errors, hasLength(1), reason: '${recorder.errors}');
  expect(recorder.errors.single, isA<FirebaseAIException>());
  return recorder.errors.single as FirebaseAIException;
}

void main() {
  group('SseEventTooLarge and SseStreamTooLarge → response-too-large', () {
    test(
      'an event past 64 MiB',
      () async {
        final AiTestEnv env = AiTestEnv();
        final List<int> mebibyte = List<int>.filled(_mib, 0x78); // 'x'
        env.server.enqueue(
          ScriptedAnswer.generated(() sync* {
            yield utf8.encode('data: ');
            yield* repeatChunk(mebibyte);
          }, headers: sseHeaders),
        );

        final _Drained drained = await _drain(_stream(env));

        expect(drained.events, isEmpty);
        final FirebaseAIException error = drained.exception;
        expect(error.code, 'response-too-large');
        expect(error.httpStatus, isNull);
        final FakeExchange exchange = env.server.exchanges.single;
        expect(exchange.request.aborted, isTrue, reason: 'cancel completed');
        expect(exchange.body.cancelled, isTrue);
        expect(
          exchange.body.bytesRead,
          lessThan(66 * _mib),
          reason: 'stopped at the cap',
        );
      },
      // 64 MiB through the byte-wise decoder is minutes of compiled JavaScript, and the browser
      // script runs the whole tree with each compiler; the cap mapping is the same code on every
      // platform, and security/limits_test.dart repeats it on the VM.
      testOn: 'vm',
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'a stream past 256 MiB of comment lines',
      () async {
        final AiTestEnv env = AiTestEnv();
        // One comment line of exactly 1 MiB: never an event, so only the stream cap applies.
        final List<int> line = utf8.encode(': ${'x' * (_mib - 3)}\n');
        expect(line, hasLength(_mib));
        env.server.enqueue(
          ScriptedAnswer.generated(
            () => repeatChunk(line),
            headers: sseHeaders,
          ),
        );

        final _Drained drained = await _drain(
          _stream(env, streamIdleTimeout: null),
        );

        expect(drained.events, isEmpty);
        expect(drained.exception.code, 'response-too-large');
        expect(drained.exception.httpStatus, isNull);
        final FakeExchange exchange = env.server.exchanges.single;
        expect(exchange.request.aborted, isTrue, reason: 'cancel completed');
        expect(exchange.body.cancelled, isTrue);
        expect(
          exchange.body.bytesRead,
          lessThan(258 * _mib),
          reason: 'stopped at the cap',
        );
      },
      // 256 MiB through the byte-wise decoder is minutes of compiled JavaScript; the cap mapping
      // is the same code on every platform, and security/limits_test.dart repeats it on the VM.
      testOn: 'vm',
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });

  group('SseMalformed → parse-failed', () {
    test('the body ends inside an event', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.sse('data: ${jsonEncode(generateResponseJson())}\n'),
      );

      final _Drained drained = await _drain(_stream(env));

      expect(drained.events, isEmpty);
      expect(drained.exception.code, 'parse-failed');
      expect(drained.exception.httpStatus, isNull);
    });

    test('the body ends inside a line after an event', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.sse(
          '${sseEvent(generateResponseJson(text: 'a'))}data: {"candid',
        ),
      );

      final _Drained drained = await _drain(_stream(env));

      expect(drained.texts, <String>['a']);
      expect(drained.exception.code, 'parse-failed');
      expect(drained.exception.response?.text, 'a');
    });

    test('invalid UTF-8', () async {
      final AiTestEnv env = AiTestEnv();
      final (
        FakeExchange exchange,
        StreamRecorder<GenerateContentResponse> recorder,
      ) = await _live(
        env,
      );

      exchange.body.add(<int>[
        ...utf8.encode('data: {"a":"'),
        0xFF,
        0x22,
        0x7D,
        0x0A,
        0x0A,
      ]);
      await pumpEventQueue();

      expect(recorder.events, isEmpty);
      expect(_single(recorder).code, 'parse-failed');
      expect(recorder.done, isTrue);
    });
  });

  group('cancel completed each time', () {
    // Each failure that the client finds while the body is still open aborts the request and stops
    // reading it.
    final Map<String, (List<int>, String)> failures =
        <String, (List<int>, String)>{
          'invalid UTF-8': (
            <int>[0x64, 0x61, 0x74, 0x61, 0x3A, 0x20, 0xC3, 0x28],
            'parse-failed',
          ),
          'data that is not JSON': (
            utf8.encode('data: {not json\n\n'),
            'parse-failed',
          ),
          'data that is a JSON array': (
            utf8.encode('data: [1, 2]\n\n'),
            'parse-failed',
          ),
          'data that is a JSON string': (
            utf8.encode('data: "text"\n\n'),
            'parse-failed',
          ),
          'an error event': (
            utf8.encode(
              sseEvent(errorEnvelopeJson(503, status: 'UNAVAILABLE')),
            ),
            'unavailable',
          ),
        };
    for (final MapEntry<String, (List<int>, String)> entry
        in failures.entries) {
      test(entry.key, () async {
        final AiTestEnv env = AiTestEnv();
        final (
          FakeExchange exchange,
          StreamRecorder<GenerateContentResponse> recorder,
        ) = await _live(
          env,
        );

        exchange.body.add(entry.value.$1);
        await pumpEventQueue();

        expect(_single(recorder).code, entry.value.$2);
        expect(recorder.done, isTrue);
        expect(exchange.request.aborted, isTrue);
        expect(exchange.body.cancelled, isTrue);

        exchange.body.addText(sseEvent(generateResponseJson(text: 'late')));
        await pumpEventQueue();
        expect(recorder.events, isEmpty);
        expect(recorder.errors, hasLength(1));
      });
    }
  });

  test('emitted chunks stay emitted', () async {
    final AiTestEnv env = AiTestEnv();
    final (
      FakeExchange exchange,
      StreamRecorder<GenerateContentResponse> recorder,
    ) = await _live(
      env,
    );

    exchange.body
      ..addText(sseEvent(generateResponseJson(text: 'a')))
      ..addText(sseEvent(generateResponseJson(text: 'b')));
    await pumpEventQueue();
    final List<GenerateContentResponse> before =
        List<GenerateContentResponse>.of(recorder.events);
    expect(before.map((GenerateContentResponse e) => e.text), <String>[
      'a',
      'b',
    ]);

    exchange.body.add(<int>[0xFF]);
    await pumpEventQueue();

    expect(recorder.events, before, reason: 'nothing emitted is taken back');
    final FirebaseAIException error = _single(recorder);
    expect(error.code, 'parse-failed');
    expect(error.response?.text, 'ab');
  });

  test('a document over two data: lines is one event', () async {
    final AiTestEnv env = AiTestEnv();
    env.server.enqueue(
      ScriptedAnswer.sse(
        'data: {"candidates": [{"content": {"role": "model",\n'
        'data: "parts": [{"text": "two lines"}]}}]}\n'
        '\n',
      ),
    );

    final _Drained drained = await _drain(_stream(env));

    expect(drained.errors, isEmpty);
    expect(drained.texts, <String>['two lines']);
  });

  group('the endings', () {
    const Map<String, String> endings = <String, String>{
      r'\n\n': '\n\n',
      r'\r\r': '\r\r',
      r'\r\n\r\n': '\r\n\r\n',
    };
    for (final MapEntry<String, String> ending in endings.entries) {
      String body() =>
          sseEvent(generateResponseJson(text: 'a'), ending: ending.value) +
          sseEvent(generateResponseJson(text: 'café'), ending: ending.value);

      test('${ending.key} in one chunk', () async {
        final AiTestEnv env = AiTestEnv();
        env.server.enqueue(ScriptedAnswer.sse(body()));

        final _Drained drained = await _drain(_stream(env));

        expect(drained.errors, isEmpty);
        expect(drained.texts, <String>['a', 'café']);
      });

      test('${ending.key} one byte per chunk', () async {
        // Splits every UTF-8 sequence and every CR LF pair across two chunks.
        final AiTestEnv env = AiTestEnv();
        env.server.enqueue(ScriptedAnswer.sse(body(), chunkSize: 1));

        final _Drained drained = await _drain(_stream(env));

        expect(drained.errors, isEmpty);
        expect(drained.texts, <String>['a', 'café']);
      });
    }

    test(r'a CR LF split between two chunks counts as one line end', () async {
      // One document over two data: lines. Read as CR, then a blank line LF, the first line
      // would be dispatched alone and fail to parse.
      final AiTestEnv env = AiTestEnv();
      const String text =
          'data: {"candidates": [{"content": {"role": "model",\r\n'
          'data: "parts": [{"text": "two lines"}]}}]}\r\n'
          '\r\n';
      final int firstCr = utf8.encode(text).indexOf(0x0D);
      env.server.enqueue(ScriptedAnswer.sse(text, cuts: <int>[firstCr + 1]));

      final _Drained drained = await _drain(_stream(env));

      expect(drained.errors, isEmpty, reason: 'the LF is not a blank line');
      expect(drained.texts, <String>['two lines']);
    });
  });

  group('durations past the longest browser timer are clamped', () {
    // A browser fires a timer longer than 2^31 - 1 ms at once. The answers below take real time
    // (headers after 50 ms, chunks 50 ms apart), so an unclamped 30-day timer ends the call first.
    const Duration days30 = Duration(days: 30);
    const Duration step = Duration(milliseconds: 50);

    test('a stream with a 30-day idle bound', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.chunks(
          <List<int>>[
            utf8.encode(sseEvent(generateResponseJson(text: 'a'))),
            utf8.encode(sseEvent(generateResponseJson(text: 'b'))),
          ],
          headers: sseHeaders,
          headersDelay: step,
          gap: step,
        ),
      );

      final _Drained drained = await _drain(
        _stream(env, streamIdleTimeout: days30),
      );

      expect(drained.errors, isEmpty);
      expect(drained.texts, <String>['a', 'b']);
    });

    test('a stream with a 30-day call timeout', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.chunks(
          <List<int>>[
            utf8.encode(sseEvent(generateResponseJson(text: 'a'))),
            utf8.encode(sseEvent(generateResponseJson(text: 'b'))),
          ],
          headers: sseHeaders,
          headersDelay: step,
          gap: step,
        ),
      );

      final _Drained drained = await _drain(
        env
            .googleAI()
            .generativeModel(model: 'ok')
            .generateContentStream(_prompt, timeout: days30),
      );

      expect(drained.errors, isEmpty);
      expect(drained.texts, <String>['a', 'b']);
    });

    test('a unary call with a 30-day timeout', () async {
      final AiTestEnv env = AiTestEnv();
      env.server.enqueue(
        ScriptedAnswer.chunks(
          <List<int>>[
            utf8.encode(jsonEncode(generateResponseJson(text: 'ok'))),
          ],
          headers: jsonHeaders,
          headersDelay: step,
        ),
      );

      final GenerateContentResponse response = await env
          .googleAI()
          .generativeModel(model: 'ok', requestTimeout: days30)
          .generateContent(_prompt);

      expect(response.text, 'ok');
    });
  });
}
