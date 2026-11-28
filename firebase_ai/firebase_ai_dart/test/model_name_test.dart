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
  _Rig({this.agentPlatform = false, String? location}) {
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
            serverOrigin: origin,
          )
        : FirebaseAI.googleAI(
            app: app,
            httpClient: client,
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
        'publishers/google/models/x',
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
}

String _describe(String name) => name.isEmpty
    ? 'the empty name'
    : name.length > 40
    ? 'a name of ${name.length} characters'
    : '"${name.replaceAll('\n', r'\n').replaceAll('\t', r'\t').replaceAll('\u0000', r'\0')}"';
