// The function as it is deployed: the manifest the builder writes, and the compiled binary over a real socket.
// Nothing here calls Google: no token has a shape that needs the public keys.
@TestOn('vm')
@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const String secret = 'SECRETMARKER-value';

const Map<String, String> settings = <String, String>{
  'GCLOUD_PROJECT': 'demo-test',
  'FUNCTION_TARGET': 'analyticsrelay',
  'PROJECT_NUMBER': '123',
  'GA_MEASUREMENT_ID': 'G-TEST12345',
  'GA_API_SECRET': secret,
};

late Directory temp;
late String binary;

/// The binary with only [env] in its environment.
Future<(Process, int, StringBuffer)> start(Map<String, String> env) async {
  final ServerSocket free = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = free.port;
  await free.close();
  final Process process = await Process.start(
    binary,
    const <String>[],
    environment: <String, String>{...env, 'PORT': '$port', 'HOME': temp.path},
    includeParentEnvironment: false,
  );
  addTearDown(process.kill);
  final StringBuffer output = StringBuffer();
  process.stdout.transform(utf8.decoder).listen(output.write);
  process.stderr.transform(utf8.decoder).listen(output.write);
  return (process, port, output);
}

Future<bool> listens(int port) async {
  try {
    (await Socket.connect('127.0.0.1', port)).destroy();
    return true;
  } on SocketException {
    return false;
  }
}

Future<void> waitFor(int port, StringBuffer output) async {
  for (int i = 0; i < 200; i++) {
    if (await listens(port)) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('did not start: $output');
}

Future<(int, String?, String)> call(
  int port,
  String path, {
  String method = 'POST',
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.open(
      method,
      '127.0.0.1',
      port,
      path,
    );
    request.headers.contentType = ContentType.json;
    headers.forEach(request.headers.set);
    if (method != 'GET') {
      request.write('{}');
    }
    final HttpClientResponse response = await request.close();
    return (
      response.statusCode,
      response.headers.value('x-build'),
      '${response.headers}${await utf8.decodeStream(response)}',
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('relay_function');
    binary = '${temp.path}/server';
    final ProcessResult result = await Process.run(
      Platform.resolvedExecutable,
      <String>['compile', 'exe', 'bin/server.dart', '-o', binary],
    );
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  });
  tearDownAll(() => temp.delete(recursive: true));

  test('functions.yaml is, as a whole, the one decided', () async {
    final File manifest = File('functions.yaml');
    if (manifest.existsSync()) {
      manifest.deleteSync();
    }
    final ProcessResult result = await Process.run(
      Platform.resolvedExecutable,
      <String>['run', 'build_runner', 'build', '--delete-conflicting-outputs'],
    );
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    expect(
      manifest.readAsStringSync(),
      File('test/functions.golden.yaml').readAsStringSync(),
    );
    expect(
      RegExp('entryPoint:').allMatches(manifest.readAsStringSync()),
      hasLength(1),
    );
  });

  test('one function in the package, and no global options', () {
    // The builder reads every .dart file, test/ included, and the last one of a name wins without a message.
    final List<String> found = <String>[];
    for (final FileSystemEntity file in Directory.current.listSync(
      recursive: true,
    )) {
      final String path = file.path.substring(
        Directory.current.path.length + 1,
      );
      if (file is! File ||
          !path.endsWith('.dart') ||
          path.startsWith('.dart_tool') ||
          path.startsWith('build/')) {
        continue;
      }
      final String code = file.readAsStringSync();
      final RegExp declares = RegExp(
        r'\.on[A-Z]\w*\s*[(<]|setGlobal'
        'Options',
      );
      for (final RegExpMatch match in declares.allMatches(code)) {
        found.add('$path ${match.group(0)}');
      }
    }
    expect(found, <String>[
      'bin/server.dart .on'
          'Request(',
    ]);
  });

  for (final String name in settings.keys.where(
    (String name) => name != 'FUNCTION_TARGET',
  )) {
    test('without $name the process ends and never listens', () async {
      final (Process process, int port, StringBuffer output) = await start(
        <String, String>{...settings}..remove(name),
      );
      bool listened = false;
      int? code;
      final Future<void> ended = process.exitCode.then((int c) => code = c);
      for (int i = 0; code == null && i < 2000; i++) {
        listened = listened || await listens(port);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(code, isNotNull, reason: 'still running: $output');
      await ended;
      expect(code, isNot(0));
      expect(listened, isFalse);
      expect('$output', isNot(contains('SECRETMARKER')));
      if (name != 'GCLOUD_PROJECT') {
        expect(code, 64);
        expect('$output', contains(name));
      }
    });
  }

  test(
    'with the Auth emulator set (unsigned ID tokens) it never listens',
    () async {
      final (Process process, int port, StringBuffer output) = await start(
        <String, String>{
          ...settings,
          'FIREBASE_AUTH_EMULATOR_HOST': '127.0.0.1:1',
        },
      );
      expect(
        await process.exitCode.timeout(const Duration(seconds: 20)),
        64,
        reason: '$output',
      );
      expect(await listens(port), isFalse);
    },
  );

  test('configured, it refuses what has no tokens', () async {
    final (_, int port, StringBuffer output) = await start(<String, String>{
      ...settings,
      'REQUIRE_APP_CHECK': 'false',
      'REQUIRE_USER': 'false',
      'FUNCTIONS_EMULATOR': 'true',
      'FIREBASE_DEBUG_FEATURES': '{"skipTokenVerification":true}',
    });
    await waitFor(port, output);
    final List<(int, String?, String)> answers = <(int, String?, String)>[
      await call(port, '/collect'),
      await call(
        port,
        '/collect?api_secret=$secret',
        headers: <String, String>{'x-firebase-appcheck': secret},
      ),
      await call(port, '/other'),
      await call(port, '/collect', method: 'GET'),
      await call(port, '/collect', method: 'OPTIONS'),
      await call(
        port,
        '/collect',
        headers: <String, String>{'content-type': 'text/plain'},
      ),
    ];
    expect(answers.map(((int, String?, String) a) => a.$1), <int>[
      401,
      401,
      404,
      405,
      405,
      415,
    ]);
    for (final (int, String?, String) answer in answers) {
      expect(answer.$2, 'dev');
      expect(answer.$3, isNot(contains('SECRETMARKER')));
      expect(answer.$3, isNot(contains('access-control')));
    }
    expect('$output', isNot(contains('SECRETMARKER')));
  });

  test('the server knows the timeout of the declaration', () {
    final String source = File('bin/server.dart').readAsStringSync();
    String of(String pattern) {
      final List<RegExpMatch> all = RegExp(pattern).allMatches(source).toList();
      expect(all, hasLength(1), reason: pattern);
      return all.single[1]!;
    }

    expect(
      of(r'serviceTimeout: const Duration\(seconds: (\d+)\)'),
      of(r'timeoutSeconds: (?:const )?TimeoutSeconds\((\d+)\)'),
    );
  });

  test('the deployed versions are those of the relay', () {
    // The limits of the server were found with this package and SDK.
    expect(
      File('pubspec.lock').readAsStringSync(),
      contains('dart: ">=3.11.0 <3.13.8"'),
    );
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('firebase_functions: 0.8.0'),
    );
  });
}
