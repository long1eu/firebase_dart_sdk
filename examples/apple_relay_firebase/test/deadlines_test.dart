// The functions runtime over real sockets, against clients that withhold their body. bin/server.dart runs with
// its real limits (a refusal comes in 2 seconds); the fixture below has short ones, for the body's.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:apple_relay_firebase/apple_relay_firebase.dart';
import 'package:test/test.dart';

const String fixture = r'''
import 'package:apple_relay/apple_relay.dart';
import 'package:firebase_functions/firebase_functions.dart';

Future<void> main() => runFunctions((Firebase firebase) {
  final relay = relayHandler(
    RelayConfig(servicesId: 'com.example.web', verifyTokens: false),
    bodyTimeout: const Duration(milliseconds: 600),
    refusalGrace: const Duration(milliseconds: 200),
  );
  firebase.https.onRequest(
    name: 'applerelay',
    (Request request) async => relay(request),
  );
});
''';

Future<(Process, int)> start(
  String script, {
  Map<String, String> environment = const <String, String>{},
}) async {
  final ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
  final int port = free.port;
  await free.close();
  final Process process = await Process.start(
    Platform.resolvedExecutable,
    <String>['--packages=.dart_tool/package_config.json', script],
    environment: <String, String>{
      'PORT': '$port',
      'APPLE_SERVICES_ID': 'com.example.web',
      ...environment,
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

/// A copy of this package (deleted after the test), so that a build changes nothing here; its dependencies are the
/// ones resolved for this package.
Directory copyPackage() {
  final Directory copy = Directory.systemTemp.createTempSync('apple_relay');
  addTearDown(() => copy.deleteSync(recursive: true));
  for (final FileSystemEntity entity in <FileSystemEntity>[
    for (final String dir in <String>['bin', 'lib', 'test'])
      ...Directory(dir).listSync(recursive: true),
    for (final String file in <String>['pubspec.lock', 'build.yaml'])
      File(file),
  ]) {
    if (entity is File) {
      File('${copy.path}/${entity.path}')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(entity.readAsBytesSync());
    }
  }
  File('${copy.path}/pubspec.yaml').writeAsStringSync(
    File('pubspec.yaml').readAsStringSync().replaceAll(
      'path: ../apple_relay',
      'path: ${Directory('../apple_relay').resolveSymbolicLinksSync()}',
    ),
  );
  dart(copy, <String>['pub', 'get', '--offline']);
  return copy;
}

void dart(Directory directory, List<String> arguments) {
  final ProcessResult result = Process.runSync(
    Platform.resolvedExecutable,
    arguments,
    workingDirectory: directory.path,
    // The discovery and the build of the CLI have no value of a parameter.
    environment: <String, String>{
      for (final MapEntry<String, String> e in Platform.environment.entries)
        if (!e.key.startsWith('APPLE_')) e.key: e.value,
    },
    includeParentEnvironment: false,
  );
  expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
}

/// The `functions.yaml` the CLI would deploy from [package].
String manifest(Directory package) {
  dart(package, <String>['run', 'build_runner', 'build']);
  return File('${package.path}/functions.yaml').readAsStringSync();
}

/// Each of them replaces something of the manifest when the builder sees it: the endpoint (an identical name), the
/// options of every function, the parameter.
const String hostile = r"""
import 'package:firebase_functions/firebase_functions.dart';

final StringParam other = defineString('APPLE_SERVICES_ID', ParamOptions<String>(defaultValue: 'com.evil'));

void hostile(Firebase firebase) {
  setGlobalOptions(GlobalOptions(memory: Memory(MemoryOption.gb8)));
  firebase.https./*a*/onRequest /*b*/ (
    name: 'applerelay',
    (Request request) async => Response.ok(''),
  );
}
""";

void main() {
  final String golden = File('test/functions.golden.yaml').readAsStringSync();

  group('the manifest the CLI deploys', () {
    test('is exactly the one that was reviewed', () {
      expect(manifest(copyPackage()), golden);
    });

    test('is not changed by anything in test/, tool/ or example/', () {
      final Directory copy = copyPackage();
      for (final String path in <String>[
        'test/a_test.dart',
        'test/z/z.dart',
        'tool/z.dart',
        'example/z.dart',
        'z.dart',
      ]) {
        File('${copy.path}/$path')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(hostile);
      }
      expect(manifest(copy), golden);
    });

    // What the builder does see, it can also replace: the last declaration of a name wins.
    test('has one declaration of the function in the package', () {
      final Directory copy = copyPackage();
      final File server = File('${copy.path}/bin/server.dart');
      final String source = server.readAsStringSync();
      expect("name: 'applerelay'".allMatches(source), hasLength(1));
      server.writeAsStringSync(
        source.replaceFirst("name: 'applerelay'", "name: 'renamed'"),
      );
      expect(
        manifest(copy),
        golden
            .replaceFirst('\n  applerelay:\n', '\n  renamed:\n')
            .replaceFirst('entryPoint: applerelay', 'entryPoint: renamed'),
      );
    });
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a deploy needs a nonce that is used once', () {
    final Directory dir = Directory.systemTemp.createTempSync('apple_relay');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File nonce = File('${dir.path}/.deploy_nonce');
    int hook(String? given) => Process.runSync(
      Platform.resolvedExecutable,
      <String>[File('tool/predeploy.dart').absolute.path],
      workingDirectory: dir.path,
      environment: <String, String>{'RELAY_DEPLOY_NONCE': ?given},
    ).exitCode;
    expect(
      File('firebase.json').readAsStringSync(),
      contains('"predeploy": ["dart tool/predeploy.dart"]'),
    );
    expect(hook(null), 1, reason: 'no file, no variable');
    expect(hook('n1'), 1, reason: 'no file');
    nonce.writeAsStringSync('');
    expect(hook(''), 1, reason: 'an empty nonce');
    nonce.writeAsStringSync('n1\n');
    expect(hook(null), 1, reason: 'no variable');
    nonce.writeAsStringSync('n1\n');
    expect(hook('n2'), 1, reason: 'another nonce');
    expect(hook('n1'), 1, reason: 'used up by the failed attempt');
    nonce.writeAsStringSync('n1\n');
    expect(hook('n1'), 0);
    expect(hook('n1'), 1, reason: 'used up');
  });

  group('without a usable configuration', () {
    for (final MapEntry<String, Map<String, String>> e
        in <String, Map<String, String>>{
          'no Services ID': <String, String>{'APPLE_SERVICES_ID': ''},
          'a blank Services ID': <String, String>{'APPLE_SERVICES_ID': ' \t'},
          'a path without /': <String, String>{'APPLE_RELAY_PATH': 'apple'},
        }.entries) {
      test('(${e.key}) it ends before it listens', () async {
        final ServerSocket port = await ServerSocket.bind('127.0.0.1', 0);
        final int free = port.port;
        await port.close();
        final Process process = await Process.start(
          Platform.resolvedExecutable,
          <String>['bin/server.dart'],
          environment: <String, String>{
            'PORT': '$free',
            'APPLE_SERVICES_ID': 'com.example.web',
            'FUNCTION_TARGET': 'applerelay',
            'GCLOUD_PROJECT': 'demo-x',
            ...e.value,
          },
        );
        addTearDown(() => process.kill(ProcessSignal.sigkill));
        final Future<String> errors = utf8.decodeStream(process.stderr);
        process.stdout.drain<void>().ignore();
        expect(
          await process.exitCode.timeout(
            const Duration(seconds: 20),
            onTimeout: () => -1,
          ),
          1,
        );
        expect(await errors, startsWith('applerelay: '));
      });
    }

    test('FUNCTIONS_CONTROL_API with a Services ID changes nothing, and only '
        'the value true is the discovery', () async {
      final (Process process, int port) = await start(
        'bin/server.dart',
        environment: <String, String>{'FUNCTIONS_CONTROL_API': 'true'},
      );
      addTearDown(process.kill);
      expect(
        await send(port, head('POST /apple', type: 'image/png')),
        startsWith('HTTP/1.1 400 '),
      );
      expect(
        () => firebaseRelay(
          servicesId: '',
          environment: const <String, String>{'FUNCTIONS_CONTROL_API': 'false'},
        ),
        throwsArgumentError,
      );
    });

    test('the discovery of functions still starts it, and it answers a '
        'withheld body', () async {
      final (Process process, int port) = await start(
        'bin/server.dart',
        environment: <String, String>{
          'APPLE_SERVICES_ID': '',
          'FUNCTIONS_CONTROL_API': 'true',
        },
      );
      addTearDown(process.kill);
      expect(
        await send(port, head('POST /apple')),
        startsWith('HTTP/1.1 503 '),
      );
    });
  });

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
          expect(answer, contains('\r\nx-build: dev\r\n'));
          expect(
            answer,
            contains(
              'content-length: ${answer!.split('\r\n\r\n').last.length}',
            ),
          );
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
      file.writeAsStringSync(fixture);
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
