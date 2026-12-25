/// The server of `bin/apple_relay.dart`: the relay's handler on a port, with a limit on every phase of a connection.
library;

import 'dart:async';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

/// How long a connection may wait for a whole request header. `dart:io` ends it between one and two times this.
const Duration defaultIdleTimeout = Duration(seconds: 10);

/// How long the connection of a request that `package:shelf` refuses before the handler sees it (a malformed `Host`
/// or path) may last: `dart:io` would wait for its whole body before that refusal.
const Duration defaultParseDeadline = Duration(seconds: 2);

/// How long a request may take from its header to the start of its answer: more than the body (30
/// seconds) and Apple's keys (10 seconds) take, so that it only ends what is stuck.
const Duration defaultRequestDeadline = Duration(seconds: 60);

/// How long the client has to take the answer, from its start.
const Duration defaultAnswerDeadline = Duration(seconds: 60);

/// The address to listen on: `HOST` when [environment] has it, every interface on Cloud Run (it sets `K_SERVICE` and
/// needs that), otherwise loopback.
Object relayAddress(Map<String, String> environment) {
  final String host = environment['HOST'] ?? '';
  if (host.isNotEmpty) {
    return host;
  }
  return (environment['K_SERVICE'] ?? '').isEmpty
      ? InternetAddress.loopbackIPv4
      : InternetAddress.anyIPv4;
}

/// Serves [handler] on [address]:[port] like `shelf_io.serve`, and ends every connection: [idleTimeout] (up to
/// twice) for the header, [requestDeadline] for the request, and then [answerDeadline] for the answer.
/// [parseDeadline] ends a request that never reaches [handler].
///
/// The answer has a time of its own, so that the deadline of the request never cuts a form page with a code that
/// was started. A page that fits the socket's send buffer (a real answer is a few KiB) is handed to the system
/// whole at once, and [answerDeadline] then cuts nothing.
///
/// Every answer closes its connection, so that each connection carries one request and these limits bound it.
Future<HttpServer> serveRelay(
  Handler handler,
  Object address,
  int port, {
  Duration idleTimeout = defaultIdleTimeout,
  Duration parseDeadline = defaultParseDeadline,
  Duration requestDeadline = defaultRequestDeadline,
  Duration answerDeadline = defaultAnswerDeadline,
}) async {
  final HttpServer server = await HttpServer.bind(address, port)
    ..idleTimeout = idleTimeout;
  // An error outside a request (a connection that could not be accepted) must not end the process. Its type only:
  // nothing of a request is logged.
  runZonedGuarded(() {
    server.listen((HttpRequest request) {
      final HttpResponse out = request.response
        ..persistentConnection = false
        ..deadline = parseDeadline;
      unawaited(
        shelf_io
            .handleRequest(request, (Request r) async {
              out.deadline = requestDeadline;
              final Response response = await handler(r);
              out.deadline = answerDeadline;
              return response;
            })
            .whenComplete(
              // dart:io keeps the timer of a connection that went away, and with it the request, until it fires.
              () => out.deadline = null,
            ),
      );
    });
  }, (Object error, _) => stderr.writeln('apple_relay: ${error.runtimeType}'));
  return server;
}
