// The model name rule of §5.2 ("name table") and the URL each backend builds from it (§3.2, §6 row 6).
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _generateBody =
    '{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]}}]}';

int _appCounter = 0;

final class _Rig {
  _Rig({this.agentPlatform = false, String? location, AILogger? logger}) {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'test-api-key-marker',
        appId: '1:123:web:abc',
        projectId: 'demo-test',
      ),
      name: 'ai-model-name-${_appCounter++}',
    );
    final http.Client client = MockClient((http.Request request) async {
      requests.add(request);
      final String path = request.url.path;
      final String body = path.endsWith(':countTokens')
          ? '{"totalTokens":3}'
          : path.endsWith(':streamGenerateContent')
          ? 'data: $_generateBody\n\n'
          : _generateBody;
      return http.Response(
        body,
        200,
        headers: <String, String>{
          'content-type': path.endsWith(':streamGenerateContent')
              ? 'text/event-stream'
              : 'application/json',
        },
      );
    });
    final Uri origin = Uri.parse('http://127.0.0.1:1');
    ai = agentPlatform
        ? FirebaseAI.agentPlatform(
            app: app,
            location: location ?? 'global',
            httpClient: client,
            logger: logger,
            serverOrigin: origin,
          )
        : FirebaseAI.googleAI(
            app: app,
            httpClient: client,
            logger: logger,
            serverOrigin: origin,
          );
  }

  final bool agentPlatform;
  late final FirebaseApp app;
  late final FirebaseAI ai;
  final List<http.Request> requests = <http.Request>[];

  Future<void> close() async {
    await ai.close();
    await app.delete();
  }
}

final Matcher _refusesModel = throwsA(
  isA<ArgumentError>().having((ArgumentError e) => e.name, 'name', 'model'),
);

void main() {
  for (final bool agentPlatform in <bool>[false, true]) {
    final String backend = agentPlatform ? 'Agent Platform' : 'Developer API';

    group('name table, $backend', () {
      late _Rig rig;
      setUp(() => rig = _Rig(agentPlatform: agentPlatform));
      tearDown(() => rig.close());

      final List<String> plain = <String>[
        'gemini-2.5-flash',
        'gemini_x.1-y',
        'a',
        'A',
        '0',
        'models',
        'a' * 128,
      ];
      for (final String name in plain) {
        test(
          '"${name.length > 20 ? '${name.length} characters' : name}" is a plain name',
          () {
            expect(rig.ai.generativeModel(model: name).model, name);
          },
        );
      }

      test('models/<name> holds the plain name', () {
        expect(
          rig.ai.generativeModel(model: 'models/gemini-x').model,
          'gemini-x',
        );
        expect(rig.ai.generativeModel(model: 'models/models').model, 'models');
        expect(
          rig.ai.generativeModel(model: 'models/${'a' * 128}').model,
          'a' * 128,
        );
      });

      final List<String> refused = <String>[
        '',
        ' ',
        'a' * 129,
        'models/${'a' * 129}',
        '-x',
        '.x',
        '_x',
        'x y',
        ' x',
        'x ',
        'x\n',
        'x\ty',
        'a:b',
        ':x',
        'x:generateContent',
        'models/',
        'models/models/x',
        'models/x/y',
        'models/x:generateContent',
        if (!agentPlatform) 'publishers/google/models/x',
        if (!agentPlatform) 'endpoints/123',
        'projects/p/locations/l/publishers/google/models/x',
        'tunedModels/x',
        'MODELS/x',
        'x/',
        '/x',
        '/models/x',
        'x?y',
        'x#y',
        'x%2Fy',
        '../x',
        'x/../y',
        'ü',
        'x\u0000y',
      ];
      for (final String name in refused) {
        test('${_describe(name)} is refused', () {
          expect(() => rig.ai.generativeModel(model: name), _refusesModel);
        });
      }

      test('a refused name never reaches the network', () {
        expect(() => rig.ai.generativeModel(model: 'a/b'), _refusesModel);
        expect(rig.requests, isEmpty);
      });
    });
  }

  group('URL per backend', () {
    test('Developer API: generate, stream and count', () async {
      final _Rig rig = _Rig();
      addTearDown(rig.close);
      final GenerativeModel model = rig.ai.generativeModel(model: 'gemini-x');
      await model.generateContent(<Content>[Content.text('hi')]);
      await model.generateContentStream(<Content>[Content.text('hi')]).toList();
      await model.countTokens(<Content>[Content.text('hi')]);
      expect(rig.requests.map((http.Request r) => r.url.path), <String>[
        '/v1beta/projects/demo-test/models/gemini-x:generateContent',
        '/v1beta/projects/demo-test/models/gemini-x:streamGenerateContent',
        '/v1beta/projects/demo-test/models/gemini-x:countTokens',
      ]);
      expect(rig.requests.map((http.Request r) => r.url.query), <String>[
        '',
        'alt=sse',
        '',
      ]);
      for (final http.Request request in rig.requests) {
        expect(request.url.host, '127.0.0.1');
        expect(request.url.port, 1);
        expect(request.method, 'POST');
      }
    });

    test('Developer API: models/<name> does not double the prefix', () async {
      final _Rig rig = _Rig();
      addTearDown(rig.close);
      final GenerativeModel model = rig.ai.generativeModel(
        model: 'models/gemini-x',
      );
      await model.generateContent(<Content>[Content.text('hi')]);
      await model.countTokens(<Content>[Content.text('hi')]);
      await model.startChat().sendMessage(Content.text('hi'));
      for (final http.Request request in rig.requests) {
        expect(request.url.path, isNot(contains('models/models')));
        expect(
          request.url.path,
          startsWith('/v1beta/projects/demo-test/models/gemini-x:'),
        );
      }
      expect(rig.requests, hasLength(3));
    });

    test('Agent Platform: the default location is global', () async {
      final _Rig rig = _Rig(agentPlatform: true);
      addTearDown(rig.close);
      expect(rig.ai.location, 'global');
      final GenerativeModel model = rig.ai.generativeModel(model: 'gemini-x');
      await model.generateContent(<Content>[Content.text('hi')]);
      await model.generateContentStream(<Content>[Content.text('hi')]).toList();
      await model.countTokens(<Content>[Content.text('hi')]);
      const String base =
          '/v1beta/projects/demo-test/locations/global/publishers/google/models/gemini-x';
      expect(rig.requests.map((http.Request r) => r.url.path), <String>[
        '$base:generateContent',
        '$base:streamGenerateContent',
        '$base:countTokens',
      ]);
      expect(rig.requests[1].url.query, 'alt=sse');
    });

    test('Agent Platform: a named location and models/<name>', () async {
      final _Rig rig = _Rig(agentPlatform: true, location: 'europe-west4');
      addTearDown(rig.close);
      expect(rig.ai.location, 'europe-west4');
      final GenerativeModel model = rig.ai.generativeModel(
        model: 'models/gemini-x',
      );
      expect(model.model, 'gemini-x');
      await model.generateContent(<Content>[Content.text('hi')]);
      expect(
        rig.requests.single.url.path,
        '/v1beta/projects/demo-test/locations/europe-west4/publishers/google/models/gemini-x:generateContent',
      );
    });

    test('the Developer API has no location', () async {
      final _Rig rig = _Rig();
      addTearDown(rig.close);
      expect(rig.ai.location, isNull);
    });
  });

  group('tuned and custom model names', () {
    const String base = '/v1beta/projects/demo-test/locations/us-central1';

    test(
      'Agent Platform: publishers/<p>/models/<m> goes after the location',
      () async {
        final _Rig rig = _Rig(agentPlatform: true, location: 'us-central1');
        addTearDown(rig.close);
        final GenerativeModel model = rig.ai.generativeModel(
          model: 'publishers/acme/models/gemini-tuned_1.0',
        );
        expect(model.model, 'publishers/acme/models/gemini-tuned_1.0');
        await model.generateContent(<Content>[Content.text('hi')]);
        await model.generateContentStream(<Content>[
          Content.text('hi'),
        ]).toList();
        await model.countTokens(<Content>[Content.text('hi')]);
        for (final http.Request request in rig.requests) {
          expect(request.url.host, '127.0.0.1');
          expect(request.url.port, 1);
        }
        expect(rig.requests.map((http.Request r) => r.url.query), <String>[
          '',
          'alt=sse',
          '',
        ]);
        expect(rig.requests.map((http.Request r) => r.url.path), <String>[
          '$base/publishers/acme/models/gemini-tuned_1.0:generateContent',
          '$base/publishers/acme/models/gemini-tuned_1.0:streamGenerateContent',
          '$base/publishers/acme/models/gemini-tuned_1.0:countTokens',
        ]);
      },
    );

    test('Agent Platform: endpoints/<e> goes after the location', () async {
      final _Rig rig = _Rig(agentPlatform: true, location: 'us-central1');
      addTearDown(rig.close);
      final GenerativeModel model = rig.ai.generativeModel(
        model: 'endpoints/1234567890',
      );
      expect(model.model, 'endpoints/1234567890');
      await model.generateContent(<Content>[Content.text('hi')]);
      expect(
        rig.requests.single.url.path,
        '$base/endpoints/1234567890:generateContent',
      );
      expect(rig.requests.single.url.host, '127.0.0.1');
      expect(rig.requests.single.url.query, '');
    });

    test(
      'Agent Platform: publishers/google/models/<m> gives the plain URL',
      () async {
        final _Rig rig = _Rig(agentPlatform: true, location: 'us-central1');
        addTearDown(rig.close);
        await rig.ai
            .generativeModel(model: 'publishers/google/models/gemini-x')
            .generateContent(<Content>[Content.text('hi')]);
        expect(
          rig.requests.single.url.path,
          '$base/publishers/google/models/gemini-x:generateContent',
        );
      },
    );

    // Each of these would reach another project, location or resource if passed through, or
    // change the task.
    final List<String> traversal = <String>[
      'projects/other/locations/us-central1/publishers/google/models/x',
      // The fully qualified form is refused even for this instance's own project and location: a
      // name never picks either.
      'projects/demo-test/locations/global/publishers/google/models/x',
      'projects/demo-test/locations/global/endpoints/1',
      r'publishers\google\models\x',
      r'publishers/google/models/x\..',
      r'endpoints/1\..\..\other',
      'https://evil.example/v1beta/publishers/google/models/x',
      '//evil.example/publishers/google/models/x',
      'publishers/google/models/http:',
      'publishers/google/models/gemini\u2010x',
      'publishers/g\u043e\u043egle/models/x',
      'endpoints/\uff11',
      'publishers/google/models/x\n',
      'endpoints/1\n',
      'endpoints/1\r\n',
      'publishers/google/models/x ',
      ' endpoints/1',
      'endpoints/1 2',
      'publishers/google/models/x\t',
      'locations/us-east1/publishers/google/models/x',
      'publishers/google/models/x/extra',
      'publishers/google/models',
      'publishers/google/x',
      'publishers//models/x',
      'publishers/../models/x',
      'publishers/./models/x',
      'publishers/google/models/..',
      'publishers/google/models/.x',
      'publishers/google/models/x:countTokens',
      'publishers/google/models/x?alt=sse',
      'publishers/google/models/x#y',
      'publishers/google/models/x%2F..',
      'publishers/go ogle/models/x',
      'publishers/${'a' * 129}/models/x',
      'endpoints/',
      'endpoints/1/2',
      'endpoints/..',
      'endpoints/1:predict',
      'endpoints/1/../../../other',
      'tunedModels/x',
      'models/publishers/google/models/x',
      '/publishers/google/models/x',
      'publishers/google/models/x/',
      'Publishers/google/models/x',
      'ENDPOINTS/1',
    ];
    for (final String name in traversal) {
      test(
        'Agent Platform: ${_describe(name)} is refused before any request',
        () {
          final _Rig rig = _Rig(agentPlatform: true);
          addTearDown(rig.close);
          expect(() => rig.ai.generativeModel(model: name), _refusesModel);
          expect(rig.requests, isEmpty);
        },
      );
    }

    test('Developer API: the error names the Agent Platform forms', () {
      final _Rig rig = _Rig();
      addTearDown(rig.close);
      expect(
        () => rig.ai.generativeModel(model: 'publishers/google/models/x'),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.message,
            'message',
            contains('Agent Platform only'),
          ),
        ),
      );
    });
  });

  group('model name prefix warning', () {
    List<(AILogLevel, String)> logFor(
      String name, {
      bool agentPlatform = false,
    }) {
      final List<(AILogLevel, String)> lines = <(AILogLevel, String)>[];
      final _Rig rig = _Rig(
        agentPlatform: agentPlatform,
        logger: (AILogLevel level, String message) =>
            lines.add((level, message)),
      );
      addTearDown(rig.close);
      rig.ai.generativeModel(model: name);
      return lines;
    }

    for (final String name in <String>[
      'gemini-2.5-flash',
      'models/gemini-2.5-flash',
      'gemma-3-27b-it',
    ]) {
      test('no warning for "$name"', () {
        expect(logFor(name), isEmpty);
      });
    }

    test('a warning for a name outside gemini- and gemma-', () {
      expect(logFor('imagen-4'), <(AILogLevel, String)>[
        (
          AILogLevel.warning,
          'Unsupported Gemini model "imagen-4"; see '
              'https://firebase.google.com/docs/ai-logic/models for a list of '
              'supported Gemini model names.',
        ),
      ]);
    });

    test('the prefix is case-sensitive, as on Android and iOS', () {
      expect(logFor('Gemini-2.5-flash'), hasLength(1));
    });

    test('a publishers form is judged by its model id', () {
      expect(
        logFor('publishers/acme/models/gemini-tuned', agentPlatform: true),
        isEmpty,
      );
      expect(
        logFor('publishers/acme/models/custom', agentPlatform: true),
        hasLength(1),
      );
    });

    test('an endpoints form gives no warning', () {
      expect(logFor('endpoints/123', agentPlatform: true), isEmpty);
    });

    test('a refused name gives no warning', () {
      final List<(AILogLevel, String)> lines = <(AILogLevel, String)>[];
      final _Rig rig = _Rig(
        logger: (AILogLevel level, String message) =>
            lines.add((level, message)),
      );
      addTearDown(rig.close);
      expect(() => rig.ai.generativeModel(model: 'a/b'), _refusesModel);
      expect(lines, isEmpty);
    });

    test('the warning never holds the API key, app id or project id', () {
      final List<(AILogLevel, String)> lines = logFor('custom-model');
      expect(lines, hasLength(1));
      final String message = lines.single.$2;
      expect(message, isNot(contains('test-api-key-marker')));
      expect(message, isNot(contains('1:123:web:abc')));
      expect(message, isNot(contains('demo-test')));
    });

    test('a logger that throws does not fail generativeModel', () {
      final _Rig rig = _Rig(
        logger: (AILogLevel level, String message) =>
            throw StateError('broken'),
      );
      addTearDown(rig.close);
      expect(rig.ai.generativeModel(model: 'custom').model, 'custom');
    });
  });
}

String _describe(String name) => name.isEmpty
    ? 'the empty name'
    : name.length > 40
    ? 'a name of ${name.length} characters'
    : '"${name.replaceAll('\n', r'\n').replaceAll('\r', r'\r').replaceAll('\t', r'\t').replaceAll('\u0000', r'\0')}"';
