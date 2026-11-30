// Compiles the two functions as the Firebase CLI does (for this machine), runs them as processes with an
// environment of their own, and talks to them over raw sockets. Nothing but this machine is reached: every
// fetch of the functions goes through a proxy on 127.0.0.1, which refuses it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

/// Planted: in no answer and in no output.
const String secret = 'SECRETMARKER-value';

/// A relay under test. Its `service` is its timeout, in seconds.
typedef Relay = ({
  String name,
  String package,
  String path,
  String function,
  int cap,
  int service,
  String body,
  Map<String, String> env,
});

const List<Relay> relays = <Relay>[
  (
    name: 'errors',
    package: 'error_reporting_relay_firebase',
    path: '/errors',
    function: 'errorreportingrelay',
    cap: 64 * 1024,
    service: 30,
    body:
        '{"message":"boom","serviceContext":{"service":"notes-desktop"},"user":"$secret"}',
    env: <String, String>{'SERVICES': 'notes-desktop'},
  ),
  (
    name: 'analytics',
    package: 'analytics_relay_firebase',
    path: '/collect',
    function: 'analyticsrelay',
    cap: 128 * 1024,
    service: 45,
    body: '{"client_id":"1.2","events":[{"name":"e"}]}',
    env: <String, String>{
      'GA_MEASUREMENT_ID': 'G-TEST12345',
      'GA_API_SECRET': secret,
    },
  ),
];

final Directory scratch = Directory.systemTemp.createTempSync('relay_function');

typedef Edit = (String package, String file, String from, String to);

/// Compiles [relay]: as it is, or with [files] (of its own package) replaced and [edits] made (each must
/// apply exactly once), in copies. The versions are those of its pubspec.lock.
Future<String> compile(
  Relay relay,
  String name, {
  Map<String, String> files = const <String, String>{},
  List<Edit> edits = const <Edit>[],
}) async {
  final Directory home = Directory('../${relay.package}').absolute;
  final String out = '${scratch.path}/$name-${relay.name}';
  final File config = File('${home.path}/.dart_tool/package_config.json');
  if (!config.existsSync()) {
    final ProcessResult got = await Process.run(
      Platform.resolvedExecutable,
      <String>['pub', 'get'],
      workingDirectory: home.path,
    );
    expect(got.exitCode, 0, reason: '${got.stderr}');
  }
  final Map<String, Object?> json =
      jsonDecode(config.readAsStringSync()) as Map<String, Object?>;
  String main = '${home.path}/bin/server.dart';
  for (final Object? entry in json['packages']! as List<Object?>) {
    final Map<String, Object?> p = entry! as Map<String, Object?>;
    final Uri from = config.absolute.uri.resolve('${p['rootUri']}/');
    final String package = p['name']! as String;
    final bool own = package == relay.package;
    final List<Edit> mine = edits.where((Edit e) => e.$1 == package).toList();
    if (mine.isEmpty && !(own && files.isNotEmpty)) {
      p['rootUri'] = '$from';
      continue;
    }
    final String to = '$out.src/$package';
    for (final String part in <String>['bin', 'lib']) {
      final Directory dir = Directory.fromUri(from.resolve(part));
      if (!dir.existsSync()) {
        continue;
      }
      for (final File f
          in dir
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        final File copy = File('$to/$part${f.path.substring(dir.path.length)}');
        copy.parent.createSync(recursive: true);
        copy.writeAsStringSync(f.readAsStringSync());
      }
    }
    if (own) {
      files.forEach((String path, String text) {
        expect(File('$to/$path').existsSync(), isTrue, reason: path);
        File('$to/$path').writeAsStringSync(text);
      });
      main = '$to/bin/server.dart';
    }
    for (final Edit e in mine) {
      final File f = File('$to/${e.$2}');
      final String text = f.readAsStringSync();
      expect(e.$3.allMatches(text).length, 1, reason: '$name: ${e.$3}');
      f.writeAsStringSync(text.replaceFirst(e.$3, e.$4));
    }
    p['rootUri'] = '${Directory(to).absolute.uri}';
  }
  final File packages = File('$out.packages.json')
    ..writeAsStringSync(jsonEncode(json));
  final ProcessResult r = await Process.run(
    Platform.resolvedExecutable,
    <String>['compile', 'exe', '--packages=${packages.path}', main, '-o', out],
  );
  expect(r.exitCode, 0, reason: '$name: ${r.stdout}${r.stderr}');
  return out;
}

/// What every fetch of the functions is sent through: it answers 502 after [delay], and counts.
final class RefusingProxy {
  RefusingProxy._(this._server) {
    _server.listen((Socket s) {
      calls++;
      s.listen((_) {}, onError: (_) {});
      s.done.ignore();
      Timer(delay, () {
        s.write('HTTP/1.1 502 no\r\ncontent-length: 0\r\n\r\n');
        s.close().ignore();
      });
    });
  }

  final ServerSocket _server;
  int calls = 0;
  Duration delay = const Duration(milliseconds: 600);

  int get port => _server.port;

  static Future<RefusingProxy> start() async =>
      RefusingProxy._(await ServerSocket.bind('127.0.0.1', 0));

  Future<void> close() => _server.close();
}

/// Google on 127.0.0.1: answers [status] after [delay], or never.
final class FakeGoogle {
  FakeGoogle._(this._server) {
    _server.listen((Socket s) {
      final StringBuffer got = StringBuffer();
      bool counted = false;
      bool over = false;
      void left() {
        if (!over) {
          over = true;
          gone++;
        }
      }

      s.done.ignore();
      s.listen(
        (List<int> b) {
          got.write(latin1.decode(b));
          final List<String> parts = '$got'.split('\r\n\r\n');
          final Match? length = RegExp(
            r'content-length: (\d+)',
          ).firstMatch(parts.first.toLowerCase());
          if (counted ||
              parts.length < 2 ||
              parts[1].length < int.parse(length?[1] ?? '0')) {
            return;
          }
          counted = true;
          bodies.add(parts[1]);
          headers.add(<String, String>{
            for (final String l in parts.first.split('\r\n').skip(1))
              l.split(': ').first.toLowerCase(): l
                  .split(': ')
                  .skip(1)
                  .join(': '),
          });
          if (delay != null) {
            Timer(delay!, () {
              over = true;
              s.write(
                'HTTP/1.1 $status x\r\ncontent-length: 0\r\nconnection: close\r\n\r\n',
              );
              s.close().ignore();
            });
          }
        },
        onError: (_) => left(),
        onDone: left,
      );
    });
  }

  final ServerSocket _server;

  /// What arrived, whole.
  final List<String> bodies = <String>[];
  final List<Map<String, String>> headers = <Map<String, String>>[];

  /// Connections that were broken off before they were answered.
  int gone = 0;
  Duration? delay = Duration.zero;
  int status = 200;

  int get port => _server.port;

  static Future<FakeGoogle> start() async =>
      FakeGoogle._(await ServerSocket.bind('127.0.0.1', 0));

  Future<void> close() => _server.close();
}

Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// A function that runs.
final class Program {
  Program._(this.process, this.port);

  final Process process;
  final int port;
  final StringBuffer output = StringBuffer();
  int? ended;

  static Future<Program> start(
    Relay relay,
    String binary, {
    int proxy = 9,
    Map<String, String> more = const <String, String>{},
  }) async {
    final ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
    final int port = free.port;
    await free.close();
    final Process process = await Process.start(
      binary,
      const <String>[],
      environment: <String, String>{
        'PORT': '$port',
        'HOME': scratch.path,
        'GCLOUD_PROJECT': 'demo-test',
        'K_SERVICE': relay.function,
        'FUNCTION_TARGET': relay.function,
        'PROJECT_NUMBER': '123',
        'http_proxy': 'http://127.0.0.1:$proxy',
        'https_proxy': 'http://127.0.0.1:$proxy',
        'no_proxy': '127.0.0.1',
        ...relay.env,
        ...more,
      },
      includeParentEnvironment: false,
    );
    final Program p = Program._(process, port);
    process.stdout.transform(utf8.decoder).listen(p.output.write);
    process.stderr.transform(utf8.decoder).listen(p.output.write);
    unawaited(process.exitCode.then((int c) => p.ended = c));
    for (int i = 0; i < 400; i++) {
      try {
        (await Socket.connect('127.0.0.1', port)).destroy();
        return p;
      } on SocketException {
        await pause(25);
      }
    }
    fail('did not start: ${p.output}');
  }

  /// In MiB.
  Future<int> get rss async =>
      int.parse(
        '${(await Process.run('ps', <String>['-o', 'rss=', '-p', '${process.pid}'])).stdout}'
            .trim(),
      ) ~/
      1024;

  /// Ends it, and looks for the planted secret.
  Future<void> stop() async {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
    await pause(20);
    expect('$output', isNot(contains('SECRETMARKER')));
  }
}

/// `firstMs`: when the first byte came.
typedef Seen = ({int? status, String text, String end, int ms, int firstMs});

/// The head of a request. A [length] of null is chunked.
String head(
  String path, {
  String method = 'POST',
  int? length = 50,
  String type = 'application/json',
  String? app,
  String? user,
  String more = '',
}) =>
    '$method $path HTTP/1.1\r\nHost: x\r\nContent-Type: $type\r\n'
    '${app == null ? '' : 'X-Firebase-AppCheck: $app\r\n'}'
    '${user == null ? '' : 'Authorization: Bearer $user\r\n'}$more'
    '${length == null ? 'Transfer-Encoding: chunked' : 'Content-Length: $length'}\r\n\r\n';

/// Sends [text], and [then] a moment later; with [drip] a byte every 100 ms after that; with [leave] it closes
/// or resets the connection instead of waiting for the answer. `end` is closed, reset, or open after [wait].
Future<Seen> ask(
  int port,
  String text, {
  String then = '',
  int after = 50,
  bool drip = false,
  String? leave,
  int wait = 4000,
}) async {
  final RawSocket s = await RawSocket.connect('127.0.0.1', port);
  final Stopwatch clock = Stopwatch()..start();
  final BytesBuilder got = BytesBuilder();
  int? first;
  final Completer<String> end = Completer<String>();
  final List<int> out = latin1.encode(text).toList();
  void finish(String how) {
    if (!end.isCompleted) {
      end.complete(how);
    }
  }

  void push() {
    if (out.isNotEmpty && !end.isCompleted) {
      out.removeRange(0, s.write(out));
      s.writeEventsEnabled = out.isNotEmpty;
    }
  }

  s.listen(
    (RawSocketEvent e) {
      if (e == RawSocketEvent.write) {
        push();
        return;
      }
      got.add(s.read() ?? Uint8List(0));
      if (got.isNotEmpty) {
        first ??= clock.elapsedMilliseconds;
      }
      if (e == RawSocketEvent.readClosed || e == RawSocketEvent.closed) {
        finish('closed');
      }
    },
    onError: (_) => finish('reset'),
    onDone: () => finish('closed'),
  );
  push();
  if (then.isNotEmpty || leave != null) {
    await pause(after);
    out.addAll(latin1.encode(then));
    push();
  }
  if (leave == 'rst') {
    final Uint8List linger = Uint8List(8)..[0] = 1;
    try {
      s.setRawOption(
        Platform.isMacOS
            ? RawSocketOption(0xffff, 0x80, linger)
            : RawSocketOption(1, 13, linger),
      );
    } on SocketException {
      // Answered and closed already.
    }
  }
  if (leave == 'shutdown') {
    s.shutdown(SocketDirection.send);
  } else if (leave != null) {
    await s.close();
    return (status: null, text: '', end: 'left', ms: 0, firstMs: 0);
  }
  final Timer? dripping = drip
      ? Timer.periodic(const Duration(milliseconds: 100), (_) {
          out.add(97);
          push();
        })
      : null;
  final String how = await end.future.timeout(
    Duration(milliseconds: wait),
    onTimeout: () => 'open',
  );
  dripping?.cancel();
  unawaited(s.close());
  final String all = latin1.decode(got.takeBytes());
  expect(all, isNot(contains('SECRETMARKER')));
  final Match? m = RegExp(r'^HTTP/1\.1 (\d{3}) ').firstMatch(all);
  return (
    status: m == null ? null : int.parse(m[1]!),
    text: all,
    end: how,
    ms: clock.elapsedMilliseconds,
    firstMs: first ?? clock.elapsedMilliseconds,
  );
}

/// The headers of an answer.
Map<String, String> headersOf(Seen s) => <String, String>{
  for (final String l in s.text.split('\r\n\r\n').first.split('\r\n').skip(1))
    l.split(': ').first.toLowerCase(): l.split(': ').skip(1).join(': '),
};
