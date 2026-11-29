// FirebaseAI (spec §5.2): option checks, the location and origin rules, durations, close() and the
// app's deletion.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

final List<Content> _prompt = <Content>[Content.text('Say hi')];

Matcher _argumentError({required String naming, String? notNaming}) =>
    isA<ArgumentError>()
        .having((ArgumentError e) => e.toString(), 'toString', contains(naming))
        .having(
          (ArgumentError e) => e.toString(),
          'toString',
          notNaming == null ? anything : isNot(contains(notNaming)),
        );

Matcher _stateError(String naming) => isA<StateError>().having(
  (StateError e) => e.message,
  'message',
  contains(naming),
);

Matcher _code(String code) => isA<FirebaseAIException>().having(
  (FirebaseAIException e) => e.code,
  'code',
  code,
);

void main() {
  group('malformed options → ArgumentError at construction', () {
    final FakeServer server = FakeServer();

    void expectRefused(
      FirebaseApp app, {
      required String naming,
      required String value,
    }) {
      for (final FirebaseAI Function() build in <FirebaseAI Function()>[
        () => FirebaseAI.googleAI(app: app, httpClient: server),
        () => FirebaseAI.agentPlatform(app: app, httpClient: server),
      ]) {
        expect(
          build,
          throwsA(_argumentError(naming: naming, notNaming: value)),
        );
      }
    }

    test('an apiKey a header cannot carry', () {
      expectRefused(
        testApp(apiKey: 'FAKE-KEY-MARKER\r\nX-Injected: 1'),
        naming: 'apiKey',
        value: 'FAKE-KEY-MARKER',
      );
    });

    test('an appId a header cannot carry', () {
      expectRefused(
        testApp(appId: '1:2:web:FAKE-APPID-MARKER\n'),
        naming: 'appId',
        value: 'FAKE-APPID-MARKER',
      );
    });

    test('a projectId outside the pattern', () {
      for (final String projectId in <String>[
        'bad/id',
        '../other',
        '-leading',
        'has space',
        'a?b',
        'x' * 129,
      ]) {
        expectRefused(
          testApp(projectId: projectId),
          naming: 'projectId',
          value: projectId,
        );
      }
    });

    test('valid project ids construct', () {
      for (final String projectId in <String>[
        'demo',
        'my-project.v2',
        'google.com:p_1',
        'x' * 128,
      ]) {
        expect(
          FirebaseAI.googleAI(
            app: testApp(projectId: projectId),
            httpClient: server,
          ),
          isA<FirebaseAI>(),
        );
      }
    });
  });

  group(
    'a missing or empty option constructs; the first call throws StateError naming it',
    () {
      test('an empty apiKey', () async {
        final AiTestEnv env = AiTestEnv(app: testApp(apiKey: ''));
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );

        await expectLater(
          model.generateContent(_prompt),
          throwsA(_stateError('apiKey')),
        );
        await expectLater(
          model.countTokens(_prompt),
          throwsA(_stateError('apiKey')),
        );
        await expectLater(
          model.generateContentStream(_prompt).toList(),
          throwsA(_stateError('apiKey')),
        );
        await expectLater(
          model.startChat().sendMessage(Content.text('x')),
          throwsA(_stateError('apiKey')),
        );
        expect(env.server.requests, isEmpty);
      });

      for (final String? projectId in <String?>[null, '']) {
        test('projectId ${projectId == null ? 'null' : 'empty'}', () async {
          final AiTestEnv env = AiTestEnv(app: testApp(projectId: projectId));
          for (final FirebaseAI ai in <FirebaseAI>[
            env.googleAI(),
            env.agentPlatform(),
          ]) {
            final GenerativeModel model = ai.generativeModel(model: 'ok');
            await expectLater(
              model.generateContent(_prompt),
              throwsA(_stateError('projectId')),
            );
            await expectLater(
              model.countTokens(_prompt),
              throwsA(_stateError('projectId')),
            );
            expect(
              () => model.generateContentStream(_prompt),
              throwsA(_stateError('projectId')),
              reason: 'a stream checks before it returns',
            );
            final ChatSession chat = model.startChat();
            await expectLater(
              chat.sendMessage(Content.text('x')),
              throwsA(_stateError('projectId')),
            );
            expect(
              () => chat.sendMessageStream(Content.text('x')),
              throwsA(_stateError('projectId')),
            );
          }
          expect(env.server.requests, isEmpty);
        });
      }

      // An empty appId cannot be tested: FirebaseApp.withOptions refuses it with an ArgumentError
      // before firebase_ai_dart sees the app.
    },
  );

  group('the location pattern', () {
    test('valid locations', () {
      final FirebaseApp app = testApp();
      for (final String location in <String>[
        'global',
        'us-central1',
        'europe-west4',
        'a1-b2-c3',
      ]) {
        final FirebaseAI ai = FirebaseAI.agentPlatform(
          app: app,
          location: location,
          httpClient: FakeServer(),
        );
        expect(ai.location, location);
      }
      expect(
        FirebaseAI.googleAI(app: app, httpClient: FakeServer()).location,
        isNull,
      );
      expect(
        FirebaseAI.agentPlatform(app: app, httpClient: FakeServer()).location,
        'global',
      );
    });

    test('invalid locations', () {
      final FirebaseApp app = testApp();
      for (final String location in <String>[
        '',
        'US-central1',
        'us_central1',
        '-us',
        'us-',
        'us--central1',
        'us central1',
        'us/central1',
        '../x',
        'us-central1?x=1',
      ]) {
        expect(
          () => FirebaseAI.agentPlatform(
            app: app,
            location: location,
            httpClient: FakeServer(),
          ),
          throwsA(_argumentError(naming: 'location')),
          reason: 'location "$location"',
        );
      }
    });
  });

  group('durations of generativeModel', () {
    test('negative requestTimeout and streamIdleTimeout', () {
      final FirebaseAI ai = AiTestEnv().googleAI();
      expect(
        () => ai.generativeModel(
          model: 'ok',
          requestTimeout: const Duration(microseconds: -1),
        ),
        throwsA(_argumentError(naming: 'requestTimeout')),
      );
      expect(
        () => ai.generativeModel(
          model: 'ok',
          streamIdleTimeout: const Duration(seconds: -1),
        ),
        throwsA(_argumentError(naming: 'streamIdleTimeout')),
      );
    });

    test('zero, null and very long durations are accepted', () {
      final FirebaseAI ai = AiTestEnv().googleAI();
      expect(
        ai.generativeModel(
          model: 'ok',
          requestTimeout: Duration.zero,
          streamIdleTimeout: null,
        ),
        isA<GenerativeModel>(),
      );
      expect(
        ai.generativeModel(
          model: 'ok',
          requestTimeout: const Duration(days: 365),
          streamIdleTimeout: Duration.zero,
        ),
        isA<GenerativeModel>(),
      );
    });
  });

  group('the serverOrigin table', () {
    final Map<String, String> accepted = <String, String>{
      'https://example.com': 'https://example.com',
      'https://example.com/': 'https://example.com',
      'https://EXAMPLE.com:8443': 'https://example.com:8443',
      'http://127.0.0.1:1': 'http://127.0.0.1:1',
      'http://127.9.9.9:80': 'http://127.9.9.9',
      'http://localhost:9': 'http://localhost:9',
      'http://[::1]:8': 'http://[::1]:8',
    };
    for (final MapEntry<String, String> entry in accepted.entries) {
      test('accepted: ${entry.key}', () async {
        final AiTestEnv env = AiTestEnv();
        env.server.enqueue(ScriptedAnswer.json(generateResponseJson()));
        final FirebaseAI ai = env.googleAI(serverOrigin: Uri.parse(entry.key));

        await ai.generativeModel(model: 'ok').generateContent(_prompt);

        expect(
          env.server.requests.single.url,
          modelUrl('ok', 'generateContent', origin: Uri.parse(entry.value)),
        );
      });
    }

    final Map<String, String?> refused = <String, String?>{
      'http://example.com': null,
      'http://10.0.0.1': null,
      'http://127.0.0.1.example.com': null,
      'ftp://127.0.0.1': null,
      'ws://127.0.0.1:1': null,
      'https://user:FAKE-PASSWORD@example.com': 'FAKE-PASSWORD',
      'https://example.com/v1beta': null,
      'https://example.com?key=FAKE-QUERY': 'FAKE-QUERY',
      'https://example.com#fragment': null,
      'https:///no-host': null,
    };
    for (final MapEntry<String, String?> entry in refused.entries) {
      test('refused: ${entry.key}', () {
        final FirebaseApp app = testApp();
        for (final FirebaseAI Function() build in <FirebaseAI Function()>[
          () => FirebaseAI.test(
            app: app,
            httpClient: FakeServer(),
            serverOrigin: Uri.parse(entry.key),
          ),
          () => FirebaseAI.test(
            app: app,
            location: 'global',
            httpClient: FakeServer(),
            serverOrigin: Uri.parse(entry.key),
          ),
        ]) {
          expect(
            build,
            throwsA(_argumentError(naming: 'origin', notNaming: entry.value)),
          );
        }
      });
    }
  });

  group('close()', () {
    test('is idempotent', () async {
      final FirebaseAI ai = AiTestEnv().googleAI();
      final Future<void> first = ai.close();
      final Future<void> second = ai.close();
      expect(identical(first, second), isTrue);
      await first;
      await ai.close();
    });

    test('in-flight unary and stream calls fail with ai-closed', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        // generateContent stalls before its headers, countTokens inside its body, the stream
        // after one chunk.
        env.server.handler = (RecordedRequest request) =>
            switch (routeKey(request.url)) {
              'ok:countTokens' => ScriptedAnswer.live(headers: jsonHeaders),
              'ok:streamGenerateContent' => ScriptedAnswer.live(
                headers: sseHeaders,
              ),
              _ => ScriptedAnswer.live(holdHeaders: true),
            };
        FakeExchange exchangeOf(String task) =>
            env.server.exchanges.singleWhere(
              (FakeExchange exchange) =>
                  routeKey(exchange.request.url) == 'ok:$task',
            );
        final FirebaseAI ai = env.googleAI();
        final GenerativeModel model = ai.generativeModel(model: 'ok');

        final Probe<GenerateContentResponse> beforeHeaders = Probe(
          model.generateContent(_prompt),
        );
        final Probe<CountTokensResponse> inBody = Probe(
          model.countTokens(_prompt),
        );
        final StreamRecorder<GenerateContentResponse> stream = StreamRecorder(
          model.generateContentStream(_prompt),
        );
        final Probe<GenerateContentResponse> chat = Probe(
          model.startChat().sendMessage(Content.text('x')),
        );
        async.flushMicrotasks();
        expect(env.server.requests, hasLength(4));
        exchangeOf('countTokens').body.addText('{"totalTo');
        exchangeOf(
          'streamGenerateContent',
        ).body.addText(sseEvent(generateResponseJson(text: 'a')));
        async.flushMicrotasks();

        unawaited(ai.close());
        async.flushMicrotasks();

        expect(beforeHeaders.error, _code('ai-closed'));
        expect(inBody.error, _code('ai-closed'));
        expect(stream.errors.single, _code('ai-closed'));
        expect(stream.events, hasLength(1));
        expect(chat.error, _code('ai-closed'));
        expect((beforeHeaders.error as FirebaseAIException).httpStatus, isNull);
        for (final FakeExchange exchange in env.server.exchanges) {
          expect(
            exchange.request.aborted,
            isTrue,
            reason: '${exchange.request.url}',
          );
        }
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test(
      'later calls on the instance, its models and its chats fail with ai-closed',
      () async {
        final AiTestEnv env = AiTestEnv();
        final FirebaseAI ai = env.googleAI();
        final GenerativeModel model = ai.generativeModel(model: 'ok');
        final ChatSession chat = model.startChat();
        final Stream<GenerateContentResponse> created = model
            .generateContentStream(_prompt);
        await ai.close();

        await expectLater(
          model.generateContent(_prompt),
          throwsA(_code('ai-closed')),
        );
        await expectLater(
          model.countTokens(_prompt),
          throwsA(_code('ai-closed')),
        );
        await expectLater(
          model.generateContentStream(_prompt).toList(),
          throwsA(_code('ai-closed')),
        );
        await expectLater(created.toList(), throwsA(_code('ai-closed')));
        await expectLater(
          chat.sendMessage(Content.text('x')),
          throwsA(_code('ai-closed')),
        );
        await expectLater(
          chat.sendMessageStream(Content.text('x')).toList(),
          throwsA(_code('ai-closed')),
        );
        final GenerativeModel later = ai.generativeModel(model: 'ok');
        await expectLater(
          later.generateContent(_prompt),
          throwsA(_code('ai-closed')),
        );
        expect(env.server.requests, isEmpty);
      },
    );

    test('only an owned client is closed', () async {
      final AiTestEnv env = AiTestEnv();
      final FirebaseAI first = env.googleAI();
      await first.close();
      expect(
        env.server.closeCalls,
        0,
        reason: 'the injected client is not closed',
      );

      env.server.enqueue(
        ScriptedAnswer.json(generateResponseJson(text: 'still works')),
      );
      final GenerateContentResponse response = await env
          .googleAI()
          .generativeModel(model: 'ok')
          .generateContent(_prompt);
      expect(response.text, 'still works');

      final FirebaseAI owning = FirebaseAI.test(
        app: env.app,
        serverOrigin: testOrigin,
      );
      await owning.close();
      await expectLater(
        owning.generativeModel(model: 'ok').generateContent(_prompt),
        throwsA(_code('ai-closed')),
      );
    });
  });

  group('the app deletion', () {
    test('auto-close on onDeleteApp', () {
      fakeAsync((FakeAsync async) {
        final AiTestEnv env = AiTestEnv(autoTearDown: false);
        env.server.enqueue(ScriptedAnswer.live(holdHeaders: true));
        final GenerativeModel model = env.googleAI().generativeModel(
          model: 'ok',
        );
        final Probe<GenerateContentResponse> inFlight = Probe(
          model.generateContent(_prompt),
        );
        async.flushMicrotasks();
        expect(env.server.requests, hasLength(1));

        unawaited(env.app.delete());
        async.flushMicrotasks();

        expect(inFlight.error, _code('ai-closed'));
        expect(env.server.exchanges.single.request.aborted, isTrue);
        final Probe<GenerateContentResponse> later = Probe(
          model.generateContent(_prompt),
        );
        async.flushMicrotasks();
        expect(later.error, _code('ai-closed'));
        expect(env.server.requests, hasLength(1));
        env.dispose();
        async.flushMicrotasks();
      });
    });

    test('a call in the window after delete() gets ai-closed', () async {
      final AiTestEnv env = AiTestEnv();
      final GenerativeModel model = env.googleAI().generativeModel(model: 'ok');
      final ChatSession chat = model.startChat();

      // Called in the same synchronous turn as delete(): the app's getters already throw and
      // onDeleteApp has not been delivered yet.
      unawaited(env.app.delete());
      final Future<GenerateContentResponse> unary = model.generateContent(
        _prompt,
      );
      final Future<CountTokensResponse> count = model.countTokens(_prompt);
      final Future<List<GenerateContentResponse>> stream = model
          .generateContentStream(_prompt)
          .toList();
      final Future<GenerateContentResponse> send = chat.sendMessage(
        Content.text('x'),
      );

      // All four listened to at once: one awaited after another would leave the later ones
      // failing with no listener.
      await Future.wait(<Future<void>>[
        expectLater(unary, throwsA(_code('ai-closed'))),
        expectLater(count, throwsA(_code('ai-closed'))),
        expectLater(stream, throwsA(_code('ai-closed'))),
        expectLater(send, throwsA(_code('ai-closed'))),
      ]);
      expect(env.server.requests, isEmpty);
    });
  });

  test('two constructor calls give independent instances', () async {
    final AiTestEnv env = AiTestEnv();
    env.server.enqueue(ScriptedAnswer.json(generateResponseJson(text: 'b')));
    final FirebaseAI a = env.googleAI();
    final FirebaseAI b = env.googleAI();
    expect(identical(a, b), isFalse);

    await a.close();
    final GenerateContentResponse response = await b
        .generativeModel(model: 'ok')
        .generateContent(_prompt);
    expect(response.text, 'b');
  });

  test('the constructors send nothing', () {
    final AiTestEnv env = AiTestEnv();
    env.googleAI().generativeModel(model: 'ok').startChat();
    env.agentPlatform(location: 'us-central1').generativeModel(model: 'ok');
    expect(env.server.requests, isEmpty);
  });
}
