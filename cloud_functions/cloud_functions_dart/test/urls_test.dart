// Functions specification v3, §5.2 URL rules 1-5 and §5.11 rule 2: how a callable's URL is built
// and which regions, names, project ids, custom domains, callable URLs and emulator hosts are
// refused. Runs on the VM and in the browser; no request is sent.
import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

/// An instance of [app] (a [testApp] by default) whose client is a [FakeServer] with no answer:
/// these tests never call.
FirebaseFunctions _functions({
  FirebaseApp? app,
  String region = 'us-central1',
  Uri? customDomain,
  String? emulatorHost,
}) {
  final FakeServer server = FakeServer();
  final FirebaseFunctions functions = FirebaseFunctions.test(
    app ?? testApp(),
    region: region,
    customDomain: customDomain,
    emulatorHost: emulatorHost,
    httpClient: server,
    onWarning: (String _) {},
  );
  addTearDown(() {
    expect(server.requests, isEmpty, reason: 'a URL test never sends');
    return functions.close();
  });
  return functions;
}

Uri _urlOf(FirebaseFunctions functions, String name) =>
    functions.httpsCallable(name).url;

Matcher _argumentErrorWith(String text) => isA<ArgumentError>().having(
  (ArgumentError error) => error.toString(),
  'toString',
  contains(text),
);

/// Hybrid code (run on the VM by `spawnHybridCode`): prints
/// the URL of a callable of `FirebaseFunctions.emulatorFromEnvironment` (or null) from child
/// processes with several environments and sends back what each printed.
const String _environmentProbe = r'''
import 'dart:io';

import 'package:stream_channel/stream_channel.dart';

const String script =
    "import 'package:cloud_functions_dart/cloud_functions_dart.dart';\n"
    "import 'package:firebase_app_dart/firebase_app_dart.dart';\n"
    'Future<void> main() async {\n'
    '  final FirebaseFunctions? functions = FirebaseFunctions.emulatorFromEnvironment(\n'
    "    FirebaseApp.withOptions(const FirebaseOptions(apiKey: 'k', appId: '1:1:web:1', projectId: 'p')),\n"
    '  );\n'
    "  print(functions?.httpsCallable('f').url);\n"
    '  await functions?.close();\n'
    '}\n';

const String variable = 'FIREBASE_FUNCTIONS_EMULATOR_HOST';

Future<void> hybridMain(StreamChannel<Object?> channel) async {
  final Directory dir = await Directory.systemTemp.createTemp('functions_env_');
  final File main = File('${dir.path}/main.dart')..writeAsStringSync(script);
  // The package config of this package, or of the pub workspace it is in (at the root only).
  Directory config = Directory.current.absolute;
  while (!File('${config.path}/.dart_tool/package_config.json').existsSync() &&
      config.parent.path != config.path) {
    config = config.parent;
  }
  final String packages = '${config.path}/.dart_tool/package_config.json';
  Future<String> run(Map<String, String> environment) async {
    final Map<String, String> base = Map<String, String>.of(Platform.environment)
      ..remove(variable);
    final ProcessResult result = await Process.run(
      Platform.resolvedExecutable,
      <String>['--packages=$packages', main.path],
      environment: <String, String>{...base, ...environment},
      includeParentEnvironment: false,
    );
    if (result.exitCode != 0) {
      return 'exit ${result.exitCode}: ${result.stderr}';
    }
    return (result.stdout as String).trim();
  }

  final Map<String, Object?> seen = <String, Object?>{
    'set': await run(<String, String>{variable: '127.0.0.1:9999'}),
    'trimmed': await run(<String, String>{variable: '  localhost:5001\t'}),
    'empty': await run(<String, String>{variable: ''}),
    'other variable only': await run(<String, String>{
      'FIREBASE_STORAGE_EMULATOR_HOST': '127.0.0.1:9199',
    }),
  };
  await dir.delete(recursive: true);
  channel.sink.add(seen);
}
''';

void main() {
  group('§5.2 URL rule 1: by name', () {
    test('production', () {
      expect(
        _urlOf(_functions(), 'f'),
        Uri.parse('https://us-central1-demo-functions.cloudfunctions.net/f'),
      );
      expect(
        _urlOf(_functions(region: 'europe-west1'), 'addMessage'),
        Uri.parse(
          'https://europe-west1-demo-functions.cloudfunctions.net/addMessage',
        ),
      );
    });

    test('the default region is us-central1', () {
      expect(_functions().region, 'us-central1');
    });

    test('custom domain without a path', () {
      final FirebaseFunctions functions = _functions(
        customDomain: Uri.parse('https://functions.example.test'),
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse('https://functions.example.test/f'),
      );
    });

    test('custom domain with a lone trailing slash', () {
      final FirebaseFunctions functions = _functions(
        customDomain: Uri.parse('https://functions.example.test/'),
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse('https://functions.example.test/f'),
      );
    });

    test('custom domain with a path', () {
      final FirebaseFunctions functions = _functions(
        customDomain: Uri.parse('https://example.test/api'),
      );
      expect(_urlOf(functions, 'f'), Uri.parse('https://example.test/api/f'));
      expect(functions.customDomain, Uri.parse('https://example.test/api'));
    });

    test(
      'custom domain with a path and trailing slashes: every one is removed (C10)',
      () {
        final FirebaseFunctions functions = _functions(
          customDomain: Uri.parse('https://example.test/api///'),
        );
        expect(_urlOf(functions, 'f'), Uri.parse('https://example.test/api/f'));
        expect(functions.customDomain, Uri.parse('https://example.test/api'));
      },
    );

    test('custom domain: empty path segments are dropped', () {
      final FirebaseFunctions functions = _functions(
        customDomain: Uri.parse('https://example.test//api//v1/'),
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse('https://example.test/api/v1/f'),
      );
    });

    test('custom domain: the port is kept', () {
      final FirebaseFunctions functions = _functions(
        customDomain: Uri.parse('https://example.test:8443/api/'),
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse('https://example.test:8443/api/f'),
      );
    });

    test('custom domain over http to a loopback host', () {
      for (final (String domain, String expected) in <(String, String)>[
        ('http://127.0.0.1:5000', 'http://127.0.0.1:5000/f'),
        ('http://localhost:5000/api/', 'http://localhost:5000/api/f'),
        ('http://[::1]:5000', 'http://[::1]:5000/f'),
      ]) {
        final FirebaseFunctions functions = _functions(
          customDomain: Uri.parse(domain),
        );
        expect(_urlOf(functions, 'f'), Uri.parse(expected), reason: domain);
      }
    });

    test('emulator', () {
      final FirebaseFunctions functions = _functions(
        emulatorHost: '127.0.0.1:5001',
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse('http://127.0.0.1:5001/demo-functions/us-central1/f'),
      );
    });

    test('emulator on an IPv6 host', () {
      final FirebaseFunctions functions = _functions(
        emulatorHost: '[::1]:5001',
        region: 'europe-west1',
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse('http://[::1]:5001/demo-functions/europe-west1/f'),
      );
    });

    test('emulator on a Cloud Workstations host uses https', () {
      final FirebaseFunctions functions = _functions(
        emulatorHost: '5001-ws.cluster-x.cloudworkstations.dev:443',
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse(
          'https://5001-ws.cluster-x.cloudworkstations.dev/demo-functions/us-central1/f',
        ),
      );
    });

    test('emulator wins over the custom domain', () {
      final FirebaseFunctions functions = _functions(
        customDomain: Uri.parse('https://example.test/api'),
        emulatorHost: 'localhost:5001',
      );
      expect(
        _urlOf(functions, 'f'),
        Uri.parse('http://localhost:5001/demo-functions/us-central1/f'),
      );
    });

    test('§5.11 rule 2: the name reaches the URL encoded', () {
      final Uri url = _urlOf(_functions(), 'héllo');
      expect(url.path, '/h%C3%A9llo');
      expect(url.pathSegments, <String>['héllo']);
    });

    test('a missing or empty projectId is a StateError at httpsCallable', () {
      for (final String? projectId in <String?>[null, '']) {
        final FirebaseFunctions production = _functions(
          app: testApp(projectId: projectId),
        );
        expect(
          () => production.httpsCallable('f'),
          throwsStateError,
          reason: 'production, projectId $projectId',
        );
        final FirebaseFunctions emulator = _functions(
          app: testApp(projectId: projectId),
          emulatorHost: '127.0.0.1:5001',
        );
        expect(
          () => emulator.httpsCallable('f'),
          throwsStateError,
          reason: 'emulator, projectId $projectId',
        );
      }
    });

    test(
      'without a projectId a custom domain and httpsCallableFromUrl still work',
      () {
        final FirebaseFunctions domain = _functions(
          app: testApp(projectId: null),
          customDomain: Uri.parse('https://example.test'),
        );
        expect(_urlOf(domain, 'f'), Uri.parse('https://example.test/f'));
        final FirebaseFunctions plain = _functions(
          app: testApp(projectId: null),
        );
        expect(
          plain.httpsCallableFromUrl(Uri.parse('https://example.test/g')).url,
          Uri.parse('https://example.test/g'),
        );
      },
    );
  });

  group('§5.2 URL rule 1: projectId', () {
    test(
      'a projectId with ":" is refused only for production, naming the alternatives',
      () {
        final FirebaseApp scoped = testApp(projectId: 'example.com:p');
        final FirebaseFunctions production = _functions(app: scoped);
        expect(
          () => production.httpsCallable('f'),
          throwsA(
            allOf(
              _argumentErrorWith('customDomain'),
              _argumentErrorWith('httpsCallableFromUrl'),
            ),
          ),
        );

        final FirebaseFunctions domain = _functions(
          app: scoped,
          customDomain: Uri.parse('https://example.test'),
        );
        expect(_urlOf(domain, 'f'), Uri.parse('https://example.test/f'));

        final FirebaseFunctions emulator = _functions(
          app: scoped,
          emulatorHost: '127.0.0.1:5001',
        );
        final Uri url = _urlOf(emulator, 'f');
        expect(url.scheme, 'http');
        expect(url.host, '127.0.0.1');
        expect(url.port, 5001);
        expect(url.pathSegments, <String>['example.com:p', 'us-central1', 'f']);

        expect(
          production
              .httpsCallableFromUrl(Uri.parse('https://example.test/g'))
              .url,
          Uri.parse('https://example.test/g'),
        );
      },
    );

    test("'\$region-\$projectId' of 64 characters is refused", () {
      // 'demo-functions' has 14 characters: a region of 49 makes a label of 64.
      final String region = 'a' * 49;
      expect('$region-$demoProjectId'.length, 64);
      final FirebaseFunctions functions = _functions(region: region);
      expect(
        () => functions.httpsCallable('f'),
        throwsA(
          allOf(
            _argumentErrorWith('customDomain'),
            _argumentErrorWith('httpsCallableFromUrl'),
          ),
        ),
      );
    });

    test("'\$region-\$projectId' of 63 characters is accepted", () {
      final String region = 'a' * 48;
      expect('$region-$demoProjectId'.length, 63);
      expect(
        _urlOf(_functions(region: region), 'f'),
        Uri.parse('https://$region-$demoProjectId.cloudfunctions.net/f'),
      );
    });

    test('a long region still works with a custom domain or the emulator', () {
      final String region = 'a' * 49;
      expect(
        _urlOf(
          _functions(
            region: region,
            customDomain: Uri.parse('https://example.test'),
          ),
          'f',
        ),
        Uri.parse('https://example.test/f'),
      );
      expect(
        _urlOf(_functions(region: region, emulatorHost: '127.0.0.1:5001'), 'f'),
        Uri.parse('http://127.0.0.1:5001/demo-functions/$region/f'),
      );
    });

    test("a projectId of '.' or '..' is refused for the emulator", () {
      for (final String projectId in <String>['.', '..']) {
        final FirebaseFunctions functions = _functions(
          app: testApp(projectId: projectId),
          emulatorHost: '127.0.0.1:5001',
        );
        expect(
          () => functions.httpsCallable('f'),
          throwsArgumentError,
          reason: projectId,
        );
      }
    });
  });

  group('§5.2 URL rule 4: region table', () {
    test('us-central1 ok', () {
      expect(_functions(region: 'us-central1').region, 'us-central1');
      expect(_functions(region: 'a' * 63).region, 'a' * 63);
      expect(_functions(region: 'asia-northeast1').region, 'asia-northeast1');
    });

    for (final (String label, String region) in <(String, String)>[
      ('US', 'US'),
      ('a/b', 'a/b'),
      ('https://x', 'https://x'),
      ('empty', ''),
      ('64 chars', 'a' * 64),
      ('leading -', '-us'),
      ('trailing -', 'us-'),
      ('underscore', 'us_central1'),
      ('dot', 'us.central1'),
      ('space', 'us central1'),
    ]) {
      test('region $label refused', () {
        expect(
          () => FirebaseFunctions.test(
            testApp(),
            region: region,
            httpClient: FakeServer(),
          ),
          throwsArgumentError,
        );
      });
    }

    test('a region with ":" or "/" gets the "use customDomain" message', () {
      for (final String region in <String>['https://x', 'a/b', 'host:5001']) {
        expect(
          () => FirebaseFunctions.test(
            testApp(),
            region: region,
            httpClient: FakeServer(),
          ),
          throwsA(_argumentErrorWith('customDomain')),
          reason: region,
        );
      }
    });
  });

  group('§5.2: name table', () {
    test('63 characters ok', () {
      final String name = 'f' * 63;
      expect(
        _urlOf(_functions(), name),
        Uri.parse(
          'https://us-central1-demo-functions.cloudfunctions.net/$name',
        ),
      );
    });

    test('names with -, _, ., capitals and digits ok', () {
      for (final String name in <String>['a', 'my-fn_2', 'A.b', '...']) {
        expect(_urlOf(_functions(), name).pathSegments, <String>[
          name,
        ], reason: name);
      }
    });

    for (final (String label, String name) in <(String, String)>[
      ('.', '.'),
      ('..', '..'),
      ('64 characters', 'f' * 64),
      ('empty', ''),
      ('/', 'a/b'),
      ('?', 'a?b'),
      ('#', 'a#b'),
      ('%', 'a%2Fb'),
      (':', 'a:b'),
      ('a space', 'a b'),
      ('a tab', 'a\tb'),
      ('a line feed', 'a\nb'),
      ('NUL', 'a\u0000b'),
      ('DEL', 'a\u007fb'),
      ('a C1 control', 'a\u0085b'),
      ('a no-break space', 'a b'),
    ]) {
      test('name $label refused', () {
        final FirebaseFunctions functions = _functions();
        expect(() => functions.httpsCallable(name), throwsArgumentError);
      });
    }
  });

  group('§5.2 URL rule 2: customDomain', () {
    for (final (String label, String domain) in <(String, String)>[
      ('http to a non-loopback host', 'http://functions.example.test'),
      ('http to 0.0.0.0', 'http://0.0.0.0:5000'),
      ('http to a.localhost', 'http://a.localhost:5000'),
      (
        'http to an IPv4 loopback with a leading zero',
        'http://127.0.0.09:5000',
      ),
      ('http to an IPv4-mapped loopback', 'http://[::ffff:127.0.0.1]:5000'),
      ('a query', 'https://example.test/api?x=1'),
      ('an empty query', 'https://example.test/api?'),
      ('a fragment', 'https://example.test/api#x'),
      ('user info', 'https://user:password@example.test/api'),
      ('a relative URL', '/api'),
      ('no host', 'https:///api'),
      ('ftp', 'ftp://example.test'),
      ('wss', 'wss://example.test:443'),
    ]) {
      test('customDomain with $label refused', () {
        expect(
          () => FirebaseFunctions.test(
            testApp(),
            customDomain: Uri.parse(domain),
            httpClient: FakeServer(),
          ),
          throwsArgumentError,
        );
      });
    }

    test('the message never repeats the URL', () {
      expect(
        () => FirebaseFunctions.test(
          testApp(),
          customDomain: Uri.parse('https://user:hunter2@example.test/?k=v'),
          httpClient: FakeServer(),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError error) => error.toString(),
            'toString',
            allOf(
              isNot(contains('hunter2')),
              isNot(contains('example.test')),
              isNot(contains('k=v')),
            ),
          ),
        ),
      );
    });
  });

  group('§5.2 URL rule 3: httpsCallableFromUrl', () {
    test('FromUrl untouched by the emulator', () {
      final FirebaseFunctions functions = _functions(
        emulatorHost: '127.0.0.1:5001',
      );
      for (final String url in <String>[
        'https://us-central1-demo-functions.cloudfunctions.net/f',
        'https://example.test/api//g/',
        'https://f-abc123-uc.a.run.app',
      ]) {
        expect(
          functions.httpsCallableFromUrl(Uri.parse(url)).url,
          Uri.parse(url),
          reason: url,
        );
      }
    });

    test('FromUrl untouched by the custom domain', () {
      final FirebaseFunctions functions = _functions(
        customDomain: Uri.parse('https://example.test/api'),
      );
      expect(
        functions
            .httpsCallableFromUrl(Uri.parse('https://other.example.test/g'))
            .url,
        Uri.parse('https://other.example.test/g'),
      );
    });

    test('FromUrl refuses query', () {
      final FirebaseFunctions functions = _functions();
      for (final String url in <String>[
        'https://example.test/g?key=x',
        'https://example.test/g?',
      ]) {
        expect(
          () => functions.httpsCallableFromUrl(Uri.parse(url)),
          throwsArgumentError,
          reason: url,
        );
      }
    });

    for (final (String label, String url) in <(String, String)>[
      ('a fragment', 'https://example.test/g#x'),
      ('user info', 'https://user:pw@example.test/g'),
      ('a relative URL', '/g'),
      ('ftp', 'ftp://example.test/g'),
      ('ws', 'ws://127.0.0.1:5001/g'),
      ('http to a non-loopback host', 'http://example.test/g'),
    ]) {
      test('FromUrl with $label refused', () {
        final FirebaseFunctions functions = _functions();
        expect(
          () => functions.httpsCallableFromUrl(Uri.parse(url)),
          throwsArgumentError,
        );
      });
    }

    test('FromUrl over http to a loopback host allowed', () {
      final FirebaseFunctions functions = _functions();
      for (final String url in <String>[
        'http://127.0.0.1:5001/p/r/f',
        'http://localhost:8080/f',
        'http://[::1]:5001/f',
      ]) {
        expect(
          functions.httpsCallableFromUrl(Uri.parse(url)).url,
          Uri.parse(url),
          reason: url,
        );
      }
    });

    test('FromUrl http to the emulator authority allowed', () {
      final FirebaseFunctions functions = _functions(
        emulatorHost: 'emulator.internal:5001',
      );
      final Uri url = Uri.parse('http://emulator.internal:5001/p/r/f');
      expect(functions.httpsCallableFromUrl(url).url, url);
      expect(
        functions
            .httpsCallableFromUrl(Uri.parse('http://EMULATOR.internal:5001/g'))
            .url,
        Uri.parse('http://EMULATOR.internal:5001/g'),
      );
    });

    test('http to another host refused', () {
      final FirebaseFunctions functions = _functions(
        emulatorHost: 'emulator.internal:5001',
      );
      for (final String url in <String>[
        'http://other.internal:5001/f',
        'http://emulator.internal:5002/f',
        'http://emulator.internal/f',
      ]) {
        expect(
          () => functions.httpsCallableFromUrl(Uri.parse(url)),
          throwsArgumentError,
          reason: url,
        );
      }
    });

    test('the message never repeats the URL', () {
      final FirebaseFunctions functions = _functions();
      expect(
        () => functions.httpsCallableFromUrl(
          Uri.parse('https://example.test/g?key=hunter2'),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError error) => error.toString(),
            'toString',
            allOf(isNot(contains('hunter2')), isNot(contains('example.test'))),
          ),
        ),
      );
    });
  });

  group('§5.2: emulatorHost (rule E)', () {
    test('emulator host refused by rule E (foo.cloudfunctions.net:443)', () {
      expect(
        () => FirebaseFunctions.test(
          testApp(),
          emulatorHost: 'foo.cloudfunctions.net:443',
          httpClient: FakeServer(),
        ),
        throwsA(
          _argumentErrorWith(
            'emulator host: a production host is not an emulator',
          ),
        ),
      );
    });

    for (final (String label, String host) in <(String, String)>[
      ('a scheme', 'http://127.0.0.1:5001'),
      ('a path', '127.0.0.1:5001/x'),
      ('no port', '127.0.0.1'),
      ('port 0', '127.0.0.1:0'),
      ('port 65536', '127.0.0.1:65536'),
      ('user info', 'user:pw@127.0.0.1:5001'),
      ('an IPv6 host without brackets', '::1:5001'),
      ('a bracketed host that is not IPv6', '[example.test]:5001'),
      ('a Google API host', 'firestore.googleapis.com:443'),
      ('a run.app host', 'f-abc-uc.a.run.app:443'),
      ('an empty label', 'a..b:5001'),
    ]) {
      test('emulator host with $label refused', () {
        expect(
          () => FirebaseFunctions.test(
            testApp(),
            emulatorHost: host,
            httpClient: FakeServer(),
          ),
          throwsArgumentError,
        );
      });
    }

    test(
      'emulatorFromEnvironment reads FIREBASE_FUNCTIONS_EMULATOR_HOST',
      () async {
        // Child VM processes with the variable set, padded, empty and unset; the hybrid runs on
        // the VM, so this file needs no dart:io.
        final Stream<Object?> answers = spawnHybridCode(
          _environmentProbe,
        ).stream;
        final Map<String, Object?> seen =
            (await answers.first)! as Map<String, Object?>;
        expect(seen, <String, Object?>{
          'set': 'http://127.0.0.1:9999/p/us-central1/f',
          'trimmed': 'http://localhost:5001/p/us-central1/f',
          'empty': 'null',
          'other variable only': 'null',
        });
      },
      testOn: 'vm',
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
