// Compiles the function (bin/server.dart, as the Firebase CLI does, for this machine) with Apple's keys taken from a
// fake on 127.0.0.1, runs it as a process, and talks to it over raw sockets.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

final Directory scratch = Directory.systemTemp.createTempSync('apple_fn_test');

/// Compiled in, and what every answer must carry.
final String buildId = 'b${Random.secure().nextInt(1 << 32)}';

/// A file under the top directory of the copy, what is replaced there (exactly once), and by what.
typedef Edit = (String file, String from, String to);

const String fn = 'examples/apple_relay_firebase';

/// Shorter times, for the cases that wait for one.
const List<Edit> shortTimes = <Edit>[
  (
    '$fn/bin/server.dart',
    'bodyTime: const Duration(seconds: 30)',
    'bodyTime: const Duration(seconds: 1)',
  ),
  (
    '$fn/bin/server.dart',
    'watchdog: const Duration(seconds: 52)',
    'watchdog: const Duration(seconds: 4)',
  ),
  (
    '$fn/bin/server.dart',
    'answerTime: const Duration(seconds: 5)',
    'answerTime: const Duration(seconds: 2)',
  ),
];

/// Compiles a copy of the function and of what it depends on, with [edits].
Future<String> compile(String name, {List<Edit> edits = const []}) async {
  final String top = '${scratch.path}/$name';
  for (final String package in <String>[
    fn,
    'examples/apple_relay',
    'examples/function_server',
    'secure_flow/secure_flow',
  ]) {
    if (!Directory('../../$package').existsSync()) {
      continue; // before the function has its own server
    }
    for (final String part in <String>['bin', 'lib']) {
      final Directory from = Directory('../../$package/$part');
      if (!from.existsSync()) {
        continue;
      }
      for (final File f in from.listSync(recursive: true).whereType<File>()) {
        if (f.path.endsWith('.dart')) {
          File('$top/${f.path.substring('../../'.length)}')
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(f.readAsStringSync());
        }
      }
    }
    File('../../$package/pubspec.yaml').copySync('$top/$package/pubspec.yaml');
  }
  File('$top/$fn/.dart_tool/package_config.json')
    ..parent.createSync()
    ..writeAsStringSync(
      File('.dart_tool/package_config.json').readAsStringSync(),
    );
  for (final (String file, String from, String to) in <Edit>[
    ('$fn/lib/build_id.dart', "'dev'", "'$buildId'"),
    (
      'examples/apple_relay/lib/src/relay.dart',
      "Uri.parse('https://appleid.apple.com/auth/keys')",
      r"Uri.parse('http://127.0.0.1:${io.Platform.environment['FAKE_PORT']}/keys')",
    ),
    (
      'examples/apple_relay/lib/src/relay.dart',
      "import 'dart:async';",
      "import 'dart:async';\nimport 'dart:io' as io;",
    ),
    ...edits,
  ]) {
    final File f = File('$top/$file');
    final String text = f.readAsStringSync();
    if (from.allMatches(text).length != 1) {
      throw StateError(
        '$name: ${from.allMatches(text).length} matches in $file of: $from',
      );
    }
    f.writeAsStringSync(text.replaceFirst(from, to));
  }
  final ProcessResult r = await Process.run(
    Platform.resolvedExecutable,
    <String>['compile', 'exe', 'bin/server.dart', '-o', 'server.bin'],
    workingDirectory: '$top/$fn',
  );
  if (r.exitCode != 0) {
    throw StateError('$name does not compile: ${r.stdout}${r.stderr}');
  }
  return '$top/$fn/server.bin';
}

Future<int> freePort() async {
  final ServerSocket s = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
  final int port = s.port;
  await s.close();
  return port;
}

/// The function as a process. On macOS it can reach nothing but this machine.
final class Program {
  Program._(this.process, this.port) {
    process.stdout.transform(utf8.decoder).listen(output.write);
    process.stderr.transform(utf8.decoder).listen(output.write);
    exit = process.exitCode.then((int code) => ended = code);
  }

  final Process process;
  final int port;
  final StringBuffer output = StringBuffer();
  late final Future<int> exit;
  int? ended;

  /// Starts [binary] and waits for its port or its end.
  static Future<Program> start(
    String binary, {
    int fakePort = 1,
    Map<String, String> env = const <String, String>{},
  }) async {
    final int port = await freePort();
    final Map<String, String> all = <String, String>{
      'PORT': '$port',
      'GCLOUD_PROJECT': 'demo-x',
      'FUNCTION_TARGET': 'applerelay',
      'K_SERVICE': 'applerelay',
      'APPLE_SERVICES_ID': 'com.example.web',
      'FAKE_PORT': '$fakePort',
      ...env,
    };
    final bool box = Platform.isMacOS;
    final Program program = Program._(
      await Process.start(
        box ? '/usr/bin/sandbox-exec' : binary,
        box
            ? <String>[
                '-p',
                '(version 1)(allow default)(deny network*)(allow network-bind)'
                    '(allow network-inbound (local ip "localhost:*"))'
                    '(allow network-outbound (remote ip "localhost:*"))',
                binary,
              ]
            : <String>[],
        environment: all,
        includeParentEnvironment: false,
      ),
      port,
    );
    for (int i = 0; i < 200 && program.ended == null; i++) {
      try {
        (await Socket.connect('127.0.0.1', port)).destroy();
        break;
      } on SocketException {
        await pause(50);
      }
    }
    return program;
  }

  Future<void> stop() async {
    process.kill(ProcessSignal.sigkill);
    await exit;
  }
}

Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// What a client saw. [end]: 'closed', 'reset', or 'open' when it still was when the watch ended.
final class Seen {
  Seen(List<int> raw, this.end, this.ms, this.firstMs)
    : text = latin1.decode(raw);
  final String text;
  final String end;
  final int ms;
  final int? firstMs;

  int? get status =>
      int.tryParse(RegExp(r'^HTTP/1\.1 (\d{3}) ').firstMatch(text)?[1] ?? '');
  String get body => text.contains('\r\n\r\n')
      ? text.substring(text.indexOf('\r\n\r\n') + 4)
      : '';
  Map<String, String> get headers => <String, String>{
    for (final String line
        in text.split('\r\n\r\n').first.split('\r\n').skip(1))
      line.split(': ').first.toLowerCase(): line.split(': ').skip(1).join(': '),
  };

  @override
  String toString() =>
      '$status $end ${ms}ms (first byte $firstMs) ${text.length > 600 ? text.substring(0, 600) : text}';
}

/// Sends [bytes], then each of [parts] after its delay, and watches for [wait] milliseconds.
Future<Seen> ask(
  int port,
  Object bytes, {
  List<(int, List<int>)> parts = const <(int, List<int>)>[],
  bool drip = false,
  int wait = 6000,
}) async {
  final Socket socket = await Socket.connect('127.0.0.1', port);
  socket.done.ignore();
  final Stopwatch clock = Stopwatch()..start();
  final List<int> raw = <int>[];
  int? first;
  final Completer<String> end = Completer<String>();
  void finish(String how) {
    if (!end.isCompleted) {
      end.complete(how);
    }
  }

  socket.listen(
    (List<int> d) {
      first ??= clock.elapsedMilliseconds;
      raw.addAll(d);
    },
    onDone: () => finish('closed'),
    onError: (_) => finish('reset'),
  );
  socket.add(bytes is String ? latin1.encode(bytes) : bytes as List<int>);
  unawaited(() async {
    for (final (int ms, List<int> part) in parts) {
      await pause(ms);
      if (!end.isCompleted) {
        socket.add(part);
      }
    }
  }());
  final Timer? dripping = drip
      ? Timer.periodic(
          const Duration(milliseconds: 100),
          (_) => socket.add(<int>[97]),
        )
      : null;
  final String how = await end.future.timeout(
    Duration(milliseconds: wait),
    onTimeout: () => 'open',
  );
  dripping?.cancel();
  socket.destroy();
  return Seen(raw, how, clock.elapsedMilliseconds, first);
}

/// The head of a request; [length] null is chunked.
String head(
  String line, {
  Object? length = 8000,
  String? type = 'application/x-www-form-urlencoded',
  String host = 'x',
  List<String> more = const <String>[],
}) =>
    '$line HTTP/1.1\r\nHost: $host\r\n'
    '${type == null ? '' : 'Content-Type: $type\r\n'}'
    '${more.map((String m) => '$m\r\n').join()}'
    '${length == null ? 'Transfer-Encoding: chunked' : 'Content-Length: $length'}\r\n\r\n';

Future<Seen> post(int port, String form, {int wait = 8000}) =>
    ask(port, '${head('POST /apple', length: form.length)}$form', wait: wait);

final String state = '54321.${'A' * 43}.${'b' * 43}';
