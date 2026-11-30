// The functions runtime over real sockets, against clients that withhold their body. bin/server.dart runs with
// its real limits (a refusal comes in 2 seconds); the fixture below has short ones, for the body's.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

// Written to a temporary file and never kept as one here: the builder scans every Dart file of the package, test/
// too, and a second function of the same name replaces the real one's options in the manifest, its public invoker
// among them.
const String fixture = r'''
import 'package:apple_relay/apple_relay.dart';
import 'package:firebase_functions/firebase_functions.dart';

Future<void> main() => runFunctions((Firebase firebase) {
  final relay = relayHandler(
    RelayConfig(servicesId: 'com.example.web', verifyTokens: false),
    bodyTimeout: const Duration(milliseconds: 600),
    refusalGrace: const Duration(milliseconds: 200),
  );
  firebase.https.REGISTER(
    name: 'applerelay',
    (Request request) async => relay(request),
  );
});
''';

Future<(Process, int)> start(String script) async {
  final ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
  final int port = free.port;
  await free.close();
  final Process process = await Process.start(
    Platform.resolvedExecutable,
    <String>['--packages=.dart_tool/package_config.json', script],
    environment: <String, String>{
      'PORT': '$port',
      'APPLE_SERVICES_ID': 'com.example.web',
      'FUNCTION_TARGET': 'applerelay',
      'FUNCTION_SIGNATURE_TYPE': 'http',
      'K_SERVICE': 'applerelay',
      'GCLOUD_PROJECT': 'demo-x',
    },
  );
  process.stdout.drain<void>().ignore();
  process.stderr.drain<void>().ignore();
  for (int i = 0; ; i++) {
    try {
      (await Socket.connect('127.0.0.1', port)).destroy();
      return (process, port);
    } on SocketException {
      if (i > 300) {
        process.kill();
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Everything the server sends until it ends the connection, or null when it is still open after [patience].
Future<String?> send(
  int port,
  String request, {
  Duration patience = const Duration(seconds: 8),
}) async {
  final Socket socket = await Socket.connect('127.0.0.1', port);
  socket.done.ignore();
  socket.write(request);
  final String? answer = await latin1
      .decodeStream(socket)
      .then<String?>((String s) => s)
      .timeout(patience, onTimeout: () => null);
  socket.destroy();
  return answer;
}

String head(
  String line, {
  String type = 'application/x-www-form-urlencoded',
  int length = 8000,
}) =>
    '$line HTTP/1.1\r\nHost: x\r\nContent-Type: $type\r\nContent-Length: $length\r\n\r\n';

/// The file of every declaration of a function (`firebase.<product>.on...`) in the package's sources.
List<String> declarations() => <String>[
  for (final FileSystemEntity file in Directory('.').listSync(recursive: true))
    if (file is File &&
        file.path.endsWith('.dart') &&
        !file.path.startsWith('./.dart_tool/') &&
        !file.path.startsWith('./build/'))
      for (final Match _ in RegExp(
        r'\.\s*on[A-Z]\w*\s*[(<]',
      ).allMatches(file.readAsStringSync()))
        file.path.substring(2),
];

void main() {
  test(
    'the manifest the CLI deploys has the limits and the public invoker',
    () {
      final File manifest = File('functions.yaml');
      final bool kept = manifest.existsSync();
      final ProcessResult build = Process.runSync(
        Platform.resolvedExecutable,
        <String>['run', 'build_runner', 'build'],
      );
      expect(build.exitCode, 0, reason: '${build.stdout}${build.stderr}');
      final String text = manifest.readAsStringSync();
      if (!kept) {
        manifest.deleteSync();
      }
      expect(RegExp('entryPoint:').allMatches(text), hasLength(1));
      // Of the same name, a second declaration anywhere in the package silently takes the place of the first.
      expect(declarations(), <String>['bin/server.dart']);
      expect(text, contains('\n  applerelay:\n'));
      expect(text, contains('- public'));
      expect(text, contains('timeoutSeconds: 60\n'));
      expect(text, contains('concurrency: 80\n'));
      expect(text, contains('maxInstances: 2\n'));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  final Map<int, List<String>> refusals = <int, List<String>>{
    404: <String>[head('POST /nope')],
    405: <String>[head('PUT /apple')],
    400: <String>[
      head('POST /apple', type: 'image/png'),
      head('POST /apple', type: ';;;'),
    ],
    413: <String>[head('POST /apple', length: 9000000)],
  };

  group('bin/server.dart', () {
    late Process process;
    late int port;
    setUpAll(() async => (process, port) = await start('bin/server.dart'));
    tearDownAll(() => process.kill());

    for (final MapEntry<int, List<String>> e in refusals.entries) {
      for (final String request in e.value) {
        test('${request.split('\r\n')[2]}: ${e.key}, body withheld', () async {
          final String? answer = await send(port, request);
          expect(answer, isNotNull, reason: 'the connection is held');
          expect(answer, startsWith('HTTP/1.1 ${e.key} '));
          expect(answer, endsWith('</html>'));
        });
      }
    }
  });

  group('the relay on the runtime, with short limits:', () {
    late Process process;
    late int port;
    final Directory dir = Directory.systemTemp.createTempSync('apple_relay');
    setUpAll(() async {
      final File file = File('${dir.path}/fixture.dart');
      // Not spelled out in the fixture: the test above counts the declarations of the package.
      file.writeAsStringSync(
        fixture.replaceFirst('REGISTER', 'on${'Request'}'),
      );
      (process, port) = await start(file.path);
    });
    tearDownAll(() {
      process.kill();
      dir.deleteSync(recursive: true);
    });

    test('an accepted request whose body is withheld: 408', () async {
      final String? answer = await send(port, head('POST /apple'));
      expect(answer, isNotNull, reason: 'the connection is held');
      expect(answer, startsWith('HTTP/1.1 408 '));
    });

    test('a chunked body that stalls: 408', () async {
      final String? answer = await send(
        port,
        'POST /apple HTTP/1.1\r\nHost: x\r\n'
        'Content-Type: application/x-www-form-urlencoded\r\n'
        'Transfer-Encoding: chunked\r\n\r\n5\r\nabc',
      );
      expect(answer, isNotNull, reason: 'the connection is held');
      expect(answer, startsWith('HTTP/1.1 408 '));
    });

    test('many withheld bodies are all answered, and a form is '
        'still forwarded whole', () async {
      final List<String?> answers = await Future.wait(<Future<String?>>[
        for (int i = 0; i < 50; i++) send(port, head('POST /apple')),
      ]);
      expect(answers, everyElement(startsWith('HTTP/1.1 408 ')));
      final String body =
          'state=54321.${'A' * 43}.${'b' * 43}&error=e&code=c.1';
      final String? page = await send(
        port,
        'POST /apple HTTP/1.1\r\nHost: x\r\nConnection: close\r\n'
        'Content-Type: application/x-www-form-urlencoded\r\n'
        'Content-Length: ${body.length}\r\n\r\n$body',
      );
      expect(page, startsWith('HTTP/1.1 200 '));
      expect(page, contains('name="code" value="c.1"'));
      expect(page, endsWith('</script></body></html>'));
    });

    // Not fixed, and not fixable here (README): the runtime answers these itself, without reading the body. When
    // this fails, the runtime has changed: correct the README.
    for (final String path in <String>['health', 'quitquitquit']) {
      test('the runtime\'s /__/$path still holds a withheld body', () async {
        expect(
          await send(
            port,
            head('POST /__/$path'),
            patience: const Duration(milliseconds: 1500),
          ),
          isNull,
        );
      });
    }
  });
}
