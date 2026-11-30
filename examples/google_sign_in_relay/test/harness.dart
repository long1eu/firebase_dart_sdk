// Compiles the function (bin/server.dart, as the Firebase CLI does, for this machine) with the one
// file that names Google replaced by a fake on 127.0.0.1, runs it as a process with an environment
// of its own, and talks to it over raw sockets.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

final String clientId = '233259864964-${'0' * 32}.apps.googleusercontent.com';

/// Planted: no output of any kind may have it. Put together here, so that no scanner takes the
/// source for a leaked one.
final String secret =
    ['GOC', 'SPX-'].join() + 'PLANTED_fake_secret_do_not_x'.substring(0, 28);

final Directory scratch = Directory.systemTemp.createTempSync('gsi_relay_test');

/// Everything any process of this file wrote, for the search for leaks at the end.
final StringBuffer allOutput = StringBuffer();

const String _fakeEndpoint = r'''
import 'dart:async';
import 'dart:io';

final Uri tokenEndpoint = Uri.parse('https://127.0.0.1:${Platform.environment['FAKE_PORT']}/token');

HttpClient newGoogleClient() {
  final client = HttpClient(
    context: SecurityContext()..setTrustedCertificates(Platform.environment['FAKE_CERT']!),
  )..findProxy = (_) => 'DIRECT';
  if (Platform.environment['FAKE_DNS'] != null) {
    client.connectionFactory = (_, _, _) => Completer<ConnectionTask<Socket>>().future;
  }
  return client;
}
''';

/// Compiled in, and what every answer must carry.
final String buildId = 'b${Random.secure().nextInt(1 << 32)}';

/// Compiled in.
final String checkKey =
    'k${Random.secure().nextInt(1 << 32)}${Random.secure().nextInt(1 << 32)}';

typedef Edit = (String file, String from, String to);

/// Copies this package to [to] and function_server beside it, sources only.
void copyPackages(Directory to) {
  for (final (String from, String base) in <(String, String)>[
    ('.', to.path),
    ('../function_server', '${to.path}/../function_server'),
  ]) {
    for (final String part in <String>['bin', 'lib', 'lib/src']) {
      Directory('$base/$part').createSync(recursive: true);
      if (Directory('$from/$part').existsSync()) {
        for (final File f in Directory(
          '$from/$part',
        ).listSync().whereType<File>()) {
          if (f.path.endsWith('.dart')) {
            f.copySync('$base/$part/${f.uri.pathSegments.last}');
          }
        }
      }
    }
    File('$from/pubspec.yaml').copySync('$base/pubspec.yaml');
  }
  Directory('${to.path}/.dart_tool').createSync();
}

/// Compiles the package with [edits] (each must apply exactly once), and answers with the binary.
Future<String> compile(String name, {List<Edit> edits = const []}) async {
  final Directory to = Directory('${scratch.path}/$name/relay');
  copyPackages(to);
  File('pubspec.yaml').copySync('${to.path}/pubspec.yaml');
  File(
    '.dart_tool/package_config.json',
  ).copySync('${to.path}/.dart_tool/package_config.json');
  File(
    '${to.path}/lib/src/google_endpoint.dart',
  ).writeAsStringSync(_fakeEndpoint);
  File('${to.path}/lib/src/build_id.dart').writeAsStringSync(
    "const String buildId = '$buildId';\nconst String checkKey = '$checkKey';\n",
  );
  for (final (String file, String from, String to_) in edits) {
    final File f = File('${to.path}/$file');
    final String text = f.readAsStringSync();
    if (from.allMatches(text).length != 1) {
      throw StateError(
        '$name: ${from.allMatches(text).length} matches in $file of: $from',
      );
    }
    f.writeAsStringSync(text.replaceFirst(from, to_));
  }
  final ProcessResult r = await Process.run(
    Platform.resolvedExecutable,
    <String>['compile', 'exe', 'bin/server.dart', '-o', 'server.bin'],
    workingDirectory: to.path,
  );
  if (r.exitCode != 0) {
    throw StateError('$name does not compile: ${r.stdout}${r.stderr}');
  }
  return '${to.path}/server.bin';
}

Future<int> freePort() async {
  final ServerSocket s = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
  final int port = s.port;
  await s.close();
  return port;
}

/// The function as a process.
final class Program {
  Program._(this.process, this.port) {
    out = process.stdout.listen((List<int> b) => _take(utf8.decode(b)));
    process.stderr.transform(utf8.decoder).listen(_take);
    exit = process.exitCode.then((int code) => ended = code);
  }

  final Process process;
  final int port;
  final StringBuffer output = StringBuffer();
  late final StreamSubscription<List<int>> out;
  late final Future<int> exit;
  int? ended;

  void _take(String text) {
    output.write(text);
    allOutput.write(text);
  }

  /// Starts [binary]; waits for its port when [wait].
  static Future<Program> start(
    String binary, {
    FakeGoogle? google,
    int? port,
    Map<String, String> env = const {},
    bool wait = true,
  }) async {
    final int p = port ?? await freePort();
    final Map<String, String> all = <String, String>{
      'PORT': '$p',
      'GCLOUD_PROJECT': 'demo-x',
      'FUNCTION_TARGET': 'googlesigninrelay',
      'K_SERVICE': 'googlesigninrelay',
      'GOOGLE_OAUTH_CLIENT_ID': clientId,
      'GOOGLE_OAUTH_DESKTOP_SECRET': secret,
      'FAKE_PORT': '${google?.port ?? 1}',
      'FAKE_CERT': '${scratch.path}/cert.pem',
      // Must change nothing: no proxy is used.
      'https_proxy': 'http://127.0.0.1:9',
      ...env,
    }..removeWhere((_, String v) => v == '-');
    // On macOS nothing but this machine can be reached.
    final bool box = Platform.isMacOS;
    final Process process = await Process.start(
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
    );
    final Program program = Program._(process, p);
    for (int i = 0; wait && i < 200 && program.ended == null; i++) {
      try {
        (await Socket.connect('127.0.0.1', p)).destroy();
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
    await pause(20);
  }
}

Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

final Random _random = Random();

/// A new address for each case, so that the cases do not share a limit.
String address() =>
    '10.${_random.nextInt(256)}.${_random.nextInt(256)}.${_random.nextInt(256)}';

/// What a client saw.
final class Seen {
  Seen(List<int> raw, this.end, this.ms, this.firstMs)
    : text = latin1.decode(raw);
  final String text;

  /// 'closed', 'reset', or 'open' when it was still open when the watch ended.
  final String end;
  final int ms;

  /// When the first byte of the answer came.
  final int? firstMs;

  int? get status =>
      int.tryParse(RegExp(r'^HTTP/1\.1 (\d{3}) ').firstMatch(text)?[1] ?? '');
  String get body => text.contains('\r\n\r\n')
      ? text.substring(text.indexOf('\r\n\r\n') + 4)
      : '';
  String? header(String name) {
    for (final String line in text.split('\r\n\r\n').first.split('\r\n')) {
      if (line.toLowerCase().startsWith('$name: ')) {
        return line.substring(name.length + 2);
      }
    }
    return null;
  }

  /// The five constant headers and the build id, and no other.
  bool get ours =>
      header('content-type') == 'application/json; charset=utf-8' &&
      header('cache-control') == 'no-store' &&
      header('pragma') == 'no-cache' &&
      header('x-content-type-options') == 'nosniff' &&
      header('connection') == 'close' &&
      header('x-build') == buildId &&
      text.split('\r\n\r\n').first.split('\r\n').length ==
          8; // status line, these six, length

  @override
  String toString() =>
      '$status $end ${ms}ms (first byte $firstMs) ${text.length > 600 ? text.substring(0, 600) : text}';
}

/// Sends [head], then each of [parts] after its delay (drips when [drip]), and watches.
Future<Seen> ask(
  int port,
  Object head, {
  List<(int, List<int>)> parts = const [],
  bool drip = false,
  int wait = 4000,
  bool halfClose = false,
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
  void send(List<int> bytes) {
    try {
      socket.add(bytes);
    } on Object {
      finish('reset');
    }
  }

  send(head is String ? latin1.encode(head) : head as List<int>);
  unawaited(() async {
    for (final (int ms, List<int> part) in parts) {
      await pause(ms);
      if (end.isCompleted) {
        return;
      }
      send(part);
    }
    if (halfClose) {
      await socket.flush().catchError((_) {});
      unawaited(socket.close().catchError((_) {}));
    }
  }());
  final Timer? dripping = drip
      ? Timer.periodic(
          const Duration(milliseconds: 100),
          (_) => send(<int>[97]),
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
String head({
  String method = 'POST',
  String path = '/',
  Object? length = 8000,
  String? type = 'text/plain; charset=utf-8',
  String? from,
  String host = 'x',
  List<String> more = const [],
}) =>
    '$method $path HTTP/1.1\r\nHost: $host\r\n'
    '${type == null ? '' : 'Content-Type: $type\r\n'}'
    '${from == '' ? '' : 'X-Forwarded-For: ${from ?? address()}\r\n'}'
    '${more.map((String m) => '$m\r\n').join()}'
    '${length == null ? 'Transfer-Encoding: chunked' : 'Content-Length: $length'}\r\n\r\n';

Future<Seen> post(
  int port,
  Object body, {
  String path = '/',
  String? from,
  String type = 'text/plain; charset=utf-8',
  List<String> more = const [],
  int wait = 14000,
}) {
  final List<int> bytes = body is List<int>
      ? body
      : utf8.encode(body is String ? body : jsonEncode(body));
  return ask(port, <int>[
    ...latin1.encode(
      head(
        path: path,
        length: bytes.length,
        from: from,
        more: more,
        type: type,
      ),
    ),
    ...bytes,
  ], wait: wait);
}

int _codes = 0;
String newCode() => '4/0MARK-code-${_codes++}-${_random.nextInt(1 << 32)}';
final String verifier = 'MARK-verifier_${'v' * 43}';

Map<String, Object?> exchange({String? code, String? redirect}) =>
    <String, Object?>{
      'code': code ?? newCode(),
      'codeVerifier': verifier,
      'clientId': clientId,
      'redirectUrl': redirect ?? 'http://127.0.0.1:54321/callback',
    };
Map<String, Object?> refresh([String? token]) => <String, Object?>{
  'refreshToken': token ?? '1//MARK-refresh-${_codes++}',
  'clientId': clientId,
};

const Map<String, Object?> tokens = <String, Object?>{
  'access_token': 'ya29.MARK-access',
  'expires_in': 3599,
  'refresh_token': '1//MARK-refresh',
  'id_token': 'aa.bb.cc',
  'token_type': 'Bearer',
  'scope': 'openid email',
};

String reply(int status, Object body, {String more = ''}) {
  final String text = body is String ? body : jsonEncode(body);
  return 'HTTP/1.1 $status X\r\ncontent-type: application/json\r\n'
      'content-length: ${utf8.encode(text).length}\r\n$more\r\n$text';
}

/// Google's token endpoint on 127.0.0.1, over TLS, one behaviour at a time.
final class FakeGoogle {
  FakeGoogle._(this._server);
  final SecureServerSocket _server;
  int get port => _server.port;

  /// Every request that came whole: head and form.
  final List<String> requests = <String>[];
  int connections = 0;
  int closed = 0;

  /// What happens once a request is here.
  FutureOr<void> Function(Socket socket) answer = ok;

  static void ok(Socket s) {
    s.write(reply(200, tokens));
    unawaited(s.close());
  }

  void always(int status, Object body, {String more = ''}) =>
      answer = (Socket s) {
        s.write(reply(status, body, more: more));
        unawaited(s.close());
      };

  /// The requests with [code] in the form.
  int count(String code) => requests
      .where((String r) => r.contains(Uri.encodeQueryComponent(code)))
      .length;

  static Future<FakeGoogle> start() async {
    final String dir = scratch.path;
    if (!File('$dir/cert.pem').existsSync()) {
      File('$dir/openssl.cnf').writeAsStringSync(
        '[req]\ndistinguished_name=d\nx509_extensions=v\nprompt=no\n[d]\nCN=localhost\n'
        '[v]\nsubjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=critical,CA:TRUE\nkeyUsage=digitalSignature,keyEncipherment,keyCertSign\nextendedKeyUsage=serverAuth\n',
      );
      final ProcessResult r = await Process.run('openssl', <String>[
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '2',
        '-config',
        '$dir/openssl.cnf',
        '-keyout',
        '$dir/key.pem',
        '-out',
        '$dir/cert.pem',
      ]);
      if (r.exitCode != 0) {
        throw StateError('openssl: ${r.stderr}');
      }
    }
    final SecurityContext context = SecurityContext()
      ..useCertificateChain('$dir/cert.pem')
      ..usePrivateKey('$dir/key.pem');
    final FakeGoogle fake = FakeGoogle._(
      await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, context),
    );
    fake._server.listen(fake._serve, onError: (_) {});
    return fake;
  }

  void _serve(Socket socket) {
    connections++;
    socket.done.ignore();
    final List<int> raw = <int>[];
    bool had = false;
    bool gone = false;
    void end() {
      if (!gone) {
        gone = true;
        closed++;
      }
    }

    socket.listen(
      (List<int> data) {
        raw.addAll(data);
        final String text = latin1.decode(raw);
        final int at = text.indexOf('\r\n\r\n');
        final Match? length = RegExp(
          r'content-length: (\d+)',
          caseSensitive: false,
        ).firstMatch(text);
        if (!had &&
            at > 0 &&
            length != null &&
            text.length >= at + 4 + int.parse(length[1]!)) {
          had = true;
          requests.add(text);
          runZonedGuarded(() async => answer(socket), (_, _) {});
        }
      },
      onDone: end,
      onError: (_) => end(),
    );
  }

  Future<void> stop() => _server.close();
}

/// Sends [bytes] and then ends the connection: 'shutdown', 'close', or 'rst'.
Future<String> sendAndEnd(int port, String bytes, String how) async {
  final RawSocket s = await RawSocket.connect('127.0.0.1', port);
  final List<int> seen = <int>[];
  s.listen((RawSocketEvent e) {
    if (e == RawSocketEvent.read) {
      seen.addAll(s.read() ?? const <int>[]);
    }
  }, onError: (_) {});
  s.write(latin1.encode(bytes));
  await pause(50);
  switch (how) {
    case 'shutdown':
      s.shutdown(SocketDirection.send);
      await pause(1500);
    case 'rst':
      s.setRawOption(
        Platform.isMacOS
            ? RawSocketOption(
                0xffff,
                0x80,
                Uint8List.fromList(<int>[1, 0, 0, 0, 0, 0, 0, 0]),
              )
            : RawSocketOption(
                1,
                13,
                Uint8List.fromList(<int>[1, 0, 0, 0, 0, 0, 0, 0]),
              ),
      );
  }
  await s.close();
  return latin1.decode(seen);
}

Future<bool> eventually(bool Function() check, {int ms = 3000}) async {
  for (int i = 0; i < ms ~/ 20; i++) {
    if (check()) {
      return true;
    }
    await pause(20);
  }
  return check();
}
