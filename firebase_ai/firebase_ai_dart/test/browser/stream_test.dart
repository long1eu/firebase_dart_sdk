// Streaming through BrowserClient against tool/ai_fake_server.dart (spec §5.5, §5.10).
// Run with tool/test_browser_ai.sh.
@TestOn('browser')
@Tags(<String>['browser'])
library;

import 'dart:async';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';
import 'server_port.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

/// A model named [name] of a Developer API instance that talks to the fake server through fetch.
GenerativeModel _model(
  String name, {
  Duration? streamIdleTimeout = const Duration(seconds: 30),
}) {
  final http.Client client =
      http.Client(); // BrowserClient: fetch with a streamed body
  addTearDown(client.close);
  return AiTestEnv()
      .googleAI(httpClient: client, serverOrigin: serverOrigin)
      .generativeModel(model: name, streamIdleTimeout: streamIdleTimeout);
}

/// The events, errors and arrival times of a stream.
final class _Timed {
  _Timed(Stream<GenerateContentResponse> stream) {
    subscription = stream.listen(
      (GenerateContentResponse event) {
        events.add(event);
        arrivalsMs.add(clock.elapsedMilliseconds);
      },
      onError: (Object error) {
        errors.add(error);
        errorAtMs ??= clock.elapsedMilliseconds;
      },
      onDone: done.complete,
    );
  }

  final Stopwatch clock = Stopwatch()..start();
  late final StreamSubscription<GenerateContentResponse> subscription;
  final List<GenerateContentResponse> events = <GenerateContentResponse>[];
  final List<int> arrivalsMs = <int>[];
  final List<Object> errors = <Object>[];
  int? errorAtMs;
  final Completer<void> done = Completer<void>();

  /// Completes when the first event arrived.
  Future<void> firstEvent() async {
    while (events.isEmpty && !done.isCompleted) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  FirebaseAIException get exception {
    expect(errors, hasLength(1), reason: '$errors');
    expect(errors.single, isA<FirebaseAIException>());
    return errors.single as FirebaseAIException;
  }
}

void main() {
  setUpAll(loadServerPort);

  test(
    'the five chunks arrive 0.5 to 2.5 s apart',
    () async {
      final _Timed stream = _Timed(_model('ok').generateContentStream(_prompt));
      await stream.done.future;

      expect(stream.errors, isEmpty);
      expect(stream.events.map((GenerateContentResponse e) => e.text), <String>[
        '0',
        '1',
        '2',
        '3',
        '4',
      ]);
      expect(
        stream.events.last.candidates.single.finishReason,
        FinishReason.stop,
      );
      expect(stream.events.last.usageMetadata?.totalTokenCount, 2);
      expect(
        stream.arrivalsMs.first,
        lessThan(2500),
        reason: 'not held to the end of the body',
      );
      for (int i = 1; i < stream.arrivalsMs.length; i++) {
        final int gap = stream.arrivalsMs[i] - stream.arrivalsMs[i - 1];
        expect(
          gap,
          inInclusiveRange(500, 2500),
          reason: 'chunk $i: arrivals ${stream.arrivalsMs}',
        );
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('the split event decodes', () async {
    // One event in three flushes, split inside a UTF-8 sequence and inside the closing CR LF CR LF.
    final List<GenerateContentResponse> events = await _model(
      'split',
    ).generateContentStream(_prompt).toList();

    expect(events, hasLength(1));
    expect(events.single.text, 'café');
  });

  test(
    'the keep-alive route ends with deadline-exceeded',
    () async {
      // The server sends one event, then a comment every second: bytes keep coming, events do not.
      final _Timed stream = _Timed(
        _model(
          'keepalive',
          streamIdleTimeout: const Duration(seconds: 3),
        ).generateContentStream(_prompt),
      );
      await stream.done.future;

      expect(stream.events.single.text, 'first');
      final FirebaseAIException error = stream.exception;
      expect(error.code, 'deadline-exceeded');
      expect(error.httpStatus, isNull);
      expect(error.response?.text, 'first');
      final int afterEvent = stream.errorAtMs! - stream.arrivalsMs.single;
      expect(
        afterEvent,
        inInclusiveRange(2500, 8000),
        reason: 'about 3 s after the event',
      );
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('cancel aborts', () async {
    final _Timed stream = _Timed(_model('ok').generateContentStream(_prompt));
    await stream.firstEvent();
    expect(stream.events, hasLength(1));

    await stream.subscription.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 2500));

    expect(stream.events, hasLength(1), reason: 'nothing after the cancel');
    expect(stream.errors, isEmpty, reason: 'a cancel is not an error');
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('abort against deadline, first wins', () {
    test('the abort first', () async {
      final Completer<void> trigger = Completer<void>();
      final _Timed stream = _Timed(
        _model(
          'keepalive',
          streamIdleTimeout: const Duration(seconds: 3),
        ).generateContentStream(_prompt, abortTrigger: trigger.future),
      );
      await stream.firstEvent();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      trigger.complete();
      await stream.done.future;
      await Future<void>.delayed(const Duration(seconds: 4));

      expect(stream.exception.code, 'cancelled');
      expect(stream.exception.response?.text, 'first');
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('the deadline first', () async {
      // A call timeout of 700 ms replaces the idle bound; the server spaces its events by 1 s.
      final Completer<void> trigger = Completer<void>();
      final _Timed stream = _Timed(
        _model('ok').generateContentStream(
          _prompt,
          timeout: const Duration(milliseconds: 700),
          abortTrigger: trigger.future,
        ),
      );
      await stream.done.future;
      trigger.complete();
      await Future<void>.delayed(const Duration(milliseconds: 500));

      expect(stream.exception.code, 'deadline-exceeded');
      expect(stream.exception.httpStatus, isNull);
      expect(stream.events.length, lessThan(5));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  test('the Agent Platform path streams too', () async {
    final http.Client client = http.Client();
    addTearDown(client.close);
    final List<GenerateContentResponse> events = await AiTestEnv()
        .agentPlatform(httpClient: client, serverOrigin: serverOrigin)
        .generativeModel(model: 'split')
        .generateContentStream(_prompt)
        .toList();

    expect(events.single.text, 'café');
  });
}
