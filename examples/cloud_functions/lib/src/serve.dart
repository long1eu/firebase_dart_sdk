import 'dart:async';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

/// Serves [handler] on [address]:[port] like `shelf_io.serve`, with two protections a relay needs:
///
/// * every connection is destroyed [connectionDeadline] after it was accepted. A client that sends the headers
///   and never the body would otherwise hold the connection forever when the handler answers without reading it:
///   `dart:io` then reads the whole body before it writes the answer. (`relayGuard` listens to every body it is
///   given, so its refusals do not wait for it; the deadline is for everything else.)
/// * idle keep-alive connections close after [idleTimeout].
///
/// A relay's requests are short, so the deadline only ends connections that stall. On Cloud Run also set the
/// request timeout of the service (`--timeout`) to about 30 seconds, and choose `--concurrency` and
/// `--max-instances` so that a flood cannot scale the service without bound.
Future<HttpServer> serveGuarded(
  Handler handler,
  Object address,
  int port, {
  Duration connectionDeadline = const Duration(seconds: 20),
  Duration idleTimeout = const Duration(seconds: 10),
}) async {
  final _DeadlineServerSocket socket = _DeadlineServerSocket(
    await ServerSocket.bind(address, port),
    connectionDeadline,
  );
  final HttpServer server = HttpServer.listenOn(socket)
    ..idleTimeout = idleTimeout;
  shelf_io.serveRequests(server, handler);
  return _GuardedHttpServer(server, socket);
}

/// The server [serveGuarded] returns: closing it also closes the socket, which `HttpServer.close` leaves open
/// for a socket given to `HttpServer.listenOn`, keeping the port bound and the process running. A forced close
/// destroys every connection, so it also cancels their deadlines; after a graceful one they still end stalled
/// connections.
final class _GuardedHttpServer extends StreamView<HttpRequest>
    implements HttpServer {
  _GuardedHttpServer(this._server, this._socket) : super(_server);

  final HttpServer _server;
  final _DeadlineServerSocket _socket;

  @override
  Future<void> close({bool force = false}) async {
    try {
      await _server.close(force: force);
    } finally {
      if (force) {
        _socket.cancelDeadlines();
      }
      await _socket.close();
    }
  }

  @override
  InternetAddress get address => _server.address;

  @override
  int get port => _server.port;

  @override
  bool get autoCompress => _server.autoCompress;

  @override
  set autoCompress(bool value) => _server.autoCompress = value;

  @override
  HttpHeaders get defaultResponseHeaders => _server.defaultResponseHeaders;

  @override
  Duration? get idleTimeout => _server.idleTimeout;

  @override
  set idleTimeout(Duration? value) => _server.idleTimeout = value;

  @override
  String? get serverHeader => _server.serverHeader;

  @override
  set serverHeader(String? value) => _server.serverHeader = value;

  @override
  set sessionTimeout(int timeout) => _server.sessionTimeout = timeout;

  @override
  HttpConnectionsInfo connectionsInfo() => _server.connectionsInfo();
}

/// A server socket whose connections are destroyed [_deadline] after they were accepted.
final class _DeadlineServerSocket extends Stream<Socket>
    implements ServerSocket {
  _DeadlineServerSocket(this._inner, this._deadline);

  final ServerSocket _inner;
  final Duration _deadline;
  final Set<Timer> _timers = <Timer>{};

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket socket)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _inner
      .map((Socket socket) {
        late final Timer timer;
        timer = Timer(_deadline, () {
          _timers.remove(timer);
          socket.destroy();
        });
        _timers.add(timer);
        socket.done.whenComplete(() {
          timer.cancel();
          _timers.remove(timer);
        }).ignore();
        return socket;
      })
      .listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  /// Cancels the deadlines of the connections, once they were all destroyed.
  void cancelDeadlines() {
    for (final Timer timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }

  @override
  InternetAddress get address => _inner.address;

  @override
  int get port => _inner.port;

  @override
  Future<ServerSocket> close() async {
    await _inner.close();
    return this;
  }
}
