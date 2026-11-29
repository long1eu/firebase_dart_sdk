// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/flow_control_window.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/inbound_limit.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/raw_socket_streams.dart';
import 'package:grpc/grpc.dart';
import 'package:http2/transport.dart';
import 'package:meta/meta.dart';

/// A [ClientTransportConnector] that detects dead connections.
///
/// The Android SDK relies on gRPC's keepalive to tear down a connection that
/// the OS never reported as closed ("half-dead"), so that the Listen and Write
/// streams fail with UNAVAILABLE and get re-established. `package:grpc` has
/// [ClientKeepAliveOptions], but when a ping times out it only calls
/// `ClientTransportConnection.finish()`, which waits for the calls that are in
/// flight, and those are exactly the long-lived streams that are hung. This
/// connector pings the same way (only while there are active calls) and
/// terminates the connection forcefully when no frame arrives in time.
///
/// It also keeps `package:grpc` from reconnecting in a tight loop. When a
/// connection is established and then lost before a call could use it (the
/// peer closes it at once, or sends GOAWAY: a load balancer without a backend,
/// a captive portal, a TLS-terminating middlebox), gRPC keeps the calls that
/// are waiting and connects again immediately, about 40 times per second,
/// without ever failing a call, so the backoff of the streams never applies.
/// This connector fails the connection attempt that follows such a connection
/// instead of connecting: gRPC then fails the waiting calls with UNAVAILABLE,
/// and the streams retry with their exponential backoff, like they do when
/// the connection is refused.
///
/// Known limitation: a connection that gRPC abandons without finishing it (a
/// GOAWAY after which the server keeps the TCP connection open, or stream
/// saturation) stays open until the channel is terminated, also after its
/// last call ended. gRPC does the same with its own connector.
class KeepAliveTransportConnector implements ClientTransportConnector {
  /// Creates a connector to [host]:[port] that pings the server every [pingInterval] while calls are active and drops
  /// the connection when no frame arrives within [pingTimeout] of a ping. A connection that fails to connect within
  /// [connectTimeout] (when set) fails the attempt. [uselessConnectionWindow], [flowControlWindow] and
  /// [maxInboundMessageBytes] are described on their fields.
  KeepAliveTransportConnector({
    required this.host,
    required this.port,
    required this.credentials,
    required this.pingInterval,
    required this.pingTimeout,
    this.connectTimeout,
    this.uselessConnectionWindow = const Duration(seconds: 10),
    this.flowControlWindow = http2DefaultWindowSize,
    this.maxInboundMessageBytes = defaultMaxInboundMessageBytes,
  });

  /// The largest response message a call may receive, in bytes; see [InboundLimitStream].
  final int maxInboundMessageBytes;

  /// Host of the backend to connect to.
  final String host;

  /// Port of the backend to connect to.
  final int port;

  /// Transport security of the connection (TLS or none, for the emulator).
  final ChannelCredentials credentials;

  /// How often to ping while there are active calls.
  final Duration pingInterval;

  /// How long to wait for any frame after a ping before the connection is
  /// terminated.
  final Duration pingTimeout;

  /// How long a connection attempt may take, in total: the TCP connection,
  /// the TLS handshake and the acknowledgement of the HTTP/2 settings share
  /// this one deadline.
  final Duration? connectTimeout;

  /// A new connection is asked for this soon after the previous one was
  /// established, and no call was ever started on the previous one: that
  /// connection was lost before it was of any use.
  final Duration uselessConnectionWindow;

  /// The HTTP/2 receive window of the connection and of each stream, in
  /// bytes; see [FlowControlWindow].
  final int flowControlWindow;

  _Link? _link;
  KeepAliveTransportConnection? _connection;

  /// The links that are not closed yet: the current one, and older ones that
  /// gRPC finished or abandoned and whose calls still run. [destroyAll]
  /// destroys them all.
  final Set<_Link> _open = <_Link>{};

  /// The number of [connect] calls, and the one that made [_link]: [done]
  /// passes on the close of [_link] only while no newer attempt started.
  int _attempts = 0;
  int _linkAttempt = 0;
  final Stopwatch _sinceConnected = Stopwatch();

  /// The number of connections that were opened, and the number of attempts
  /// that were failed without connecting because the previous connection was
  /// useless.
  @visibleForTesting
  int connectionsOpened = 0;

  /// Counts the attempts that were failed without connecting because the previous connection was lost within
  /// [uselessConnectionWindow] before any call used it. Read by tests.
  @visibleForTesting
  int attemptsFailedFast = 0;

  @override
  Future<ClientTransportConnection> connect() async {
    final int attempt = ++_attempts;
    final KeepAliveTransportConnection? previous = _connection;
    _connection = null;
    // gRPC connects again only after it abandoned the previous connection.
    previous?.abandon();
    if (previous != null &&
        !previous.wasUsed &&
        !previous.closedByClient &&
        _sinceConnected.elapsed < uselessConnectionWindow) {
      // gRPC does not close a connection that it abandons after a GOAWAY.
      _link?.destroy();
      attemptsFailedFast++;
      throw SocketException(
        'The previous connection to $host:$port was lost before a call could '
        'use it; not reconnecting right away',
      );
    }

    final Stopwatch sinceStart = Stopwatch()..start();
    Duration? remaining() {
      final Duration? timeout = connectTimeout;
      if (timeout == null) {
        return null;
      }
      final Duration left = timeout - sinceStart.elapsed;
      return left.isNegative ? Duration.zero : left;
    }

    final SecurityContext? context = credentials.securityContext;
    final _Link link = context == null
        ? await _connectPlain(remaining())
        : await _connectSecure(context, remaining);
    _link = link;
    _linkAttempt = attempt;
    _open.add(link);
    unawaited(
      link.done.then<void>(
        (_) => _open.remove(link),
        onError: (Object _) => _open.remove(link),
      ),
    );
    final ClientTransportConnection transport = await _openTransport(
      link,
      remaining(),
    );
    _sinceConnected
      ..reset()
      ..start();
    return _connection = KeepAliveTransportConnection(
      transport,
      pingInterval: pingInterval,
      pingTimeout: pingTimeout,
      maxInboundMessageBytes: maxInboundMessageBytes,
      destroySocket: link.destroy,
      // Ends a pending finish and the timers with the socket, and keeps the
      // connection from reporting to gRPC once its socket is gone. http2 sees
      // the end of the socket's input one microtask before _onSocketDone
      // runs, but reports the connection inactive only after it; that report
      // would start gRPC's idle timer on the channel.
      socketDone: link.done,
    );
  }

  /// The plain link's done means "sink closed": against a half-dead peer, the
  /// read side of its socket can outlive [_open].
  Future<_Link> _connectPlain(Duration? timeout) async {
    final Socket socket = await Socket.connect(host, port, timeout: timeout);
    connectionsOpened++;
    // Don't wait for io buffers to fill up before sending requests.
    socket.setOption(SocketOption.tcpNoDelay, true);
    // Both are defensive; no test can tell them apart from the SDK's own
    // behaviour today. After destroy(), Socket.done completes one turn later
    // once something was written (HTTP/2 writes its preface at once), so
    // completing on destroy only saves that turn (it would matter for a
    // socket nothing was written to, which HTTP/2 never leaves). Socket.done
    // completes with an error when a write fails; the handler keeps that from
    // becoming an uncaught error, which a test cannot provoke portably.
    final Completer<void> closed = Completer<void>();
    void markClosed() {
      if (!closed.isCompleted) {
        closed.complete();
      }
    }

    unawaited(
      socket.done.then<void>(
        (_) => markClosed(),
        onError: (Object _) => markClosed(),
      ),
    );
    return _Link(socket, socket, closed.future, () {
      socket.destroy();
      markClosed();
    });
  }

  /// Connects and runs the TLS handshake within what is left of the connect
  /// timeout. A handshake that does not complete in time fails the attempt
  /// like a refused connection, and its socket is closed (the handshake then
  /// never completes, which holds nothing open). Any other failure closes the
  /// socket too.
  ///
  /// This works on a [RawSocket] because `SecureSocket.secure` takes the
  /// socket over and exposes nothing until the handshake ends, so a stalled
  /// handshake could not be aborted: it would keep one connection open per
  /// attempt, and the isolate alive after the channel is shut down.
  Future<_Link> _connectSecure(
    SecurityContext context,
    Duration? Function() remaining,
  ) async {
    final RawSocket raw = await RawSocket.connect(
      host,
      port,
      timeout: remaining(),
    );
    connectionsOpened++;
    final RawSecureSocket secure;
    try {
      raw.setOption(SocketOption.tcpNoDelay, true);
      secure = await completeWithin(
        RawSecureSocket.secure(
          raw,
          host: credentials.authority ?? host,
          context: context,
          onBadCertificate: (X509Certificate certificate) {
            final BadCertificateHandler? handler = credentials.onBadCertificate;
            return handler != null && handler(certificate, authority);
          },
        ),
        remaining(),
        abort: () => _close(raw),
        discard: (RawSecureSocket _) => _close(raw),
      );
    } on TimeoutException {
      throw SocketException(
        'The TLS handshake with $host:$port did not complete within the '
        'connect timeout ($connectTimeout)',
      );
    } catch (_) {
      // setOption, or the handshake itself (a bad certificate, a reset),
      // failed: nothing else owns the TCP socket yet.
      _close(raw);
      rethrow;
    }
    final RawSocketStreams streams = RawSocketStreams(secure, underlying: raw);
    return _Link(streams, streams, streams.done, streams.destroy);
  }

  static void _close(RawSocket socket) {
    unawaited(socket.close().then<void>((_) {}, onError: (Object _) {}));
  }

  /// Starts HTTP/2 on [link] with the [flowControlWindow]. Another window than
  /// the default of HTTP/2 is only returned once the server acknowledged it,
  /// within [timeout] (see [FlowControlWindow]).
  Future<ClientTransportConnection> _openTransport(
    _Link link,
    Duration? timeout,
  ) async {
    if (flowControlWindow == http2DefaultWindowSize) {
      return ClientTransportConnection.viaStreams(link.incoming, link.outgoing);
    }
    final ClientSettings settings = ClientSettings(
      streamWindowSize: flowControlWindow,
    );
    final FlowControlWindow window = FlowControlWindow(flowControlWindow);
    final ClientTransportConnection transport =
        ClientTransportConnection.viaStreams(
          window.bindIncoming(link.incoming),
          window.bindOutgoing(link.outgoing),
          settings: settings,
        );
    try {
      await window.settingsAcknowledged.timeout(
        timeout ?? const Duration(seconds: 20),
      );
    } catch (e) {
      unawaited(transport.terminate().catchError((Object _) {}));
      link.destroy();
      throw SocketException(
        'The HTTP/2 settings were not acknowledged by $host:$port ($e)',
      );
    }
    return transport;
  }

  /// Completes when the connection of the last [connect] closes, normally.
  ///
  /// gRPC listens to this after each [connect] and abandons its current
  /// connection when it completes. The close of an older connection can
  /// come late (the close bound of [RawSocketStreams] is 5 s), after a newer
  /// connection replaced it or while the next [connect] is still connecting,
  /// so it is only passed on while that connection is the last one and no
  /// newer attempt started. An error of the socket is passed on as a normal
  /// completion: gRPC listens without an error handler.
  @override
  Future<void> get done {
    final _Link link = _link!;
    final int attempt = _linkAttempt;
    final Completer<void> closed = Completer<void>();
    void onClosed() {
      if (identical(_link, link) &&
          _attempts == attempt &&
          !closed.isCompleted) {
        closed.complete();
      }
    }

    link.done.then<void>((_) => onClosed(), onError: (Object _) => onClosed());
    return closed.future;
  }

  /// Destroys the current connection. gRPC calls this when a connection
  /// attempt races its shutdown; older connections that gRPC finished keep
  /// their calls (a graceful shutdown lets them end).
  @override
  void shutdown() {
    _connection?.closedByClient = true;
    _link?.destroy();
  }

  /// Destroys every connection that is not closed yet, the current one and
  /// the older ones that gRPC finished or abandoned and no longer tracks.
  /// For a channel that is terminated: gRPC terminates only its current
  /// connection.
  ///
  /// A connection attempt still in its TCP connection or TLS handshake has
  /// no link yet: it ends with the connect timeout (15 s) and can hold the
  /// isolate that long, as with the stock gRPC channel.
  void destroyAll() {
    _connection?.closedByClient = true;
    // Only the open ones: the current link is in [_open] for as long as it is
    // open. Destroying it after gRPC's terminate closed it (its sink is
    // closed) cuts the HTTP/2 goodbye short, and a gRPC server then waits in
    // its shutdown for a call that already hit its deadline.
    for (final _Link link in _open.toList()) {
      link.destroy();
    }
  }

  /// The `:authority` of the requests: the host, with the port unless it is
  /// 443. An IPv6 literal is put in brackets (RFC 3986 section 3.2.2), so the
  /// emulator at `::1` port 8080 is `[::1]:8080`, not `::1:8080`. Its zone id
  /// (`%en0` in `fe80::1%en0`) names an interface of this machine and means
  /// nothing to the server, so it is left out.
  @override
  String get authority {
    final String? override = credentials.authority;
    if (override != null) {
      return override;
    }
    String name = host;
    if (name.contains(':')) {
      if (name.startsWith('[') && name.endsWith(']')) {
        name = name.substring(1, name.length - 1);
      }
      final int zone = name.indexOf('%');
      if (zone != -1) {
        name = name.substring(0, zone);
      }
      name = '[$name]';
    }
    return port == 443 ? name : '$name:$port';
  }
}

/// The byte stream and sink of a connection, its `done` future, and how to
/// destroy it: a [Socket] for plaintext, [RawSocketStreams] for TLS.
final class _Link {
  _Link(this.incoming, this.outgoing, this.done, this.destroy);

  final Stream<List<int>> incoming;
  final StreamSink<List<int>> outgoing;
  final Future<void> done;
  final void Function() destroy;
}

/// Completes with the result of [work] when it completes within [timeout],
/// and with a [TimeoutException] otherwise, after calling [abort]. A result
/// that [work] produces after that is passed to [discard]; a late failure is
/// dropped. Without a [timeout], returns [work].
@visibleForTesting
Future<T> completeWithin<T>(
  Future<T> work,
  Duration? timeout, {
  required void Function() abort,
  required void Function(T value) discard,
}) {
  if (timeout == null) {
    return work;
  }
  final Completer<T> result = Completer<T>();
  final Timer timer = Timer(timeout, () {
    abort();
    result.completeError(TimeoutException(null, timeout));
  });
  work.then(
    (T value) {
      if (timer.isActive) {
        timer.cancel();
        result.complete(value);
      } else {
        discard(value);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      if (timer.isActive) {
        timer.cancel();
        result.completeError(error, stackTrace);
      }
    },
  );
  return result.future;
}

/// How long [KeepAliveTransportConnection.terminate] waits for the HTTP/2
/// connection to close before it destroys the socket.
///
/// The Android SDK gives the channel one second to shut down gracefully and
/// then shuts it down forcefully (`GrpcCallProvider.shutdown`:
/// `awaitTermination(1, SECONDS)`, then `shutdownNow()`).
const Duration gracefulTerminateTimeout = Duration(seconds: 1);

/// How long a finished [KeepAliveTransportConnection] may take to close once
/// it has no active streams, before its socket is destroyed: the close bound
/// of [RawSocketStreams].
///
/// gRPC finishes a connection when it is idle, when the channel is shut down
/// gracefully (`shutdown()`, which Firestore does not use: it terminates),
/// and when the connection is older than its `connectionTimeout` (50
/// minutes), while the Listen and Write streams may still be running on it.
/// Those streams are not cut: the bound starts once they ended. A peer that
/// stopped reading while an upload was on its way out would otherwise hold
/// an idle connection open forever.
const Duration gracefulFinishTimeout = RawSocketStreams.closeTimeout;

/// Decorates a [ClientTransportConnection] with the keepalive logic of
/// [KeepAliveTransportConnector].
class KeepAliveTransportConnection implements ClientTransportConnection {
  /// Wraps [_inner] and watches its frames and active state. It pings every [pingInterval] while there are active
  /// streams and calls [destroySocket] when no frame arrives within [pingTimeout] of a ping, or when the connection
  /// stays open after it finished. [socketDone] completes when the underlying socket closes. No response message
  /// longer than [maxInboundMessageBytes] reaches gRPC.
  KeepAliveTransportConnection(
    this._inner, {
    required this.pingInterval,
    required this.pingTimeout,
    this.maxInboundMessageBytes = defaultMaxInboundMessageBytes,
    required void Function() destroySocket,
    Future<void>? socketDone,
  }) : _destroySocket = destroySocket {
    _inner.onActiveStateChanged = _onActiveStateChanged;
    _frames = _inner.onFrameReceived.listen((_) => _onFrameReceived());
    socketDone?.then<void>(
      (_) => _onSocketDone(),
      onError: (Object _) {
        _onSocketDone();
      },
    );
  }

  final ClientTransportConnection _inner;

  /// How often to ping while there are active streams.
  final Duration pingInterval;

  /// How long to wait for any frame after a ping before the connection is considered dead.
  final Duration pingTimeout;

  /// The largest response message a call may receive, in bytes; see [InboundLimitStream].
  final int maxInboundMessageBytes;
  final void Function() _destroySocket;

  late final StreamSubscription<void> _frames;
  ActiveStateHandler? _activeStateHandler;
  bool _active = false;
  final Stopwatch _sinceLastFrame = Stopwatch()..start();
  Timer? _pingTimer;
  Timer? _timeoutTimer;

  /// Whether a call was ever started on this connection. gRPC does not start
  /// one on a connection that is already closed (or that got a GOAWAY) when
  /// it is ready to.
  bool wasUsed = false;

  /// Whether the client closed the connection itself.
  bool closedByClient = false;

  /// Whether the client terminated the connection.
  bool _terminated = false;

  /// Whether gRPC finished the connection; see [finish].
  bool _finishing = false;

  /// Whether gRPC abandoned the connection; see [abandon].
  bool _abandoned = false;

  /// Whether the socket of the connection closed.
  bool _socketGone = false;
  Timer? _finishTimer;
  final Completer<void> _finished = Completer<void>();

  void _onActiveStateChanged(bool isActive) {
    if (_terminated) {
      // The calls of a terminated connection end after gRPC shut it down.
      // Reporting that would make gRPC start its idle timer (five minutes)
      // on the shut down channel, which keeps the isolate alive.
      return;
    }
    _active = isActive;
    if (isActive) {
      // Like gRPC, don't reset the time since the last frame so that a
      // connection that was idle for long gets checked quickly.
      _schedulePing();
    } else {
      _cancelTimers();
    }
    if (_finishing && !isActive) {
      _startFinishBound();
    }
    if (_finishing || _abandoned || _socketGone) {
      // gRPC no longer uses this connection and may run a newer one: a report
      // from this one would start gRPC's idle timer (five minutes) on the
      // channel, while the newer one is busy or after the channel was
      // terminated, which keeps the isolate alive.
      return;
    }
    _activeStateHandler?.call(isActive);
  }

  /// Called by the connector when gRPC connects again: gRPC abandoned this
  /// connection, after a GOAWAY, because it was unhealthy or too old (the
  /// refresh), after an idle finish, or because its socket closed. Calls that
  /// still run on it go on.
  void abandon() => _abandoned = true;

  void _onFrameReceived() {
    _sinceLastFrame
      ..reset()
      ..start();
    // Any frame proves that the connection is alive.
    if (_timeoutTimer != null) {
      _timeoutTimer!.cancel();
      _timeoutTimer = null;
      if (_active) {
        _schedulePing();
      }
    }
  }

  void _schedulePing() {
    if (_timeoutTimer != null) {
      return;
    }
    _pingTimer?.cancel();
    final Duration remaining = pingInterval - _sinceLastFrame.elapsed;
    _pingTimer = Timer(remaining.isNegative ? Duration.zero : remaining, () {
      _pingTimer = null;
      // Not `_inner.isOpen`: package:http2 reports a connection that is
      // finishing as not open, and its remaining streams still need pings.
      if (!_active) {
        return;
      }
      if (_sinceLastFrame.elapsed < pingInterval) {
        // Data arrived in the meantime, check again later.
        _schedulePing();
        return;
      }
      // The ping fails when the connection is terminated, nobody waits for it.
      // package:http2 throws synchronously on a finishing connection whose
      // writer already closed ("Cannot add event after closing"): Future.sync
      // turns that into an error of the future, so the timeout below is still
      // armed and nothing escapes this Timer.
      Future<void>.sync(_inner.ping).catchError((Object _) {});
      _timeoutTimer = Timer(pingTimeout, () {
        _timeoutTimer = null;
        _cancelTimers();
        // The pending calls fail with the connection error.
        _terminateInner(null).catchError((Object _) {});
      });
    });
  }

  void _cancelTimers() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
  }

  @override
  set onActiveStateChanged(ActiveStateHandler callback) =>
      _activeStateHandler = callback;

  @override
  bool get isOpen => _inner.isOpen;

  /// Starts a stream whose response messages are limited to [maxInboundMessageBytes] each (see
  /// [InboundLimitStream]).
  @override
  ClientTransportStream makeRequest(
    List<Header> headers, {
    bool endStream = false,
  }) {
    wasUsed = true;
    return InboundLimitStream(
      _inner.makeRequest(headers, endStream: endStream),
      maxInboundMessageBytes: maxInboundMessageBytes,
    );
  }

  @override
  Future<void> ping() => _inner.ping();

  @override
  Future<void> get onInitialPeerSettingsReceived =>
      _inner.onInitialPeerSettingsReceived;

  @override
  Stream<int> get onPingReceived => _inner.onPingReceived;

  @override
  Stream<void> get onFrameReceived => _inner.onFrameReceived;

  /// Finishes the connection: the calls that run on it go on, no new call
  /// starts on it, and it closes when they all ended.
  ///
  /// Once no stream is active, the connection gets [gracefulFinishTimeout] to
  /// close before its socket is destroyed. While streams are active, the
  /// keepalive pings go on, so a dead connection is still terminated.
  @override
  Future<void> finish() {
    closedByClient = true;
    if (!_finishing) {
      _finishing = true;
      if (!_active) {
        _startFinishBound();
      }
      _inner.finish().then<void>(
        (_) => _endFinish(),
        onError: (Object _) => _endFinish(),
      );
    }
    return _finished.future;
  }

  void _startFinishBound() {
    if (_finished.isCompleted) {
      return;
    }
    _finishTimer ??= Timer(gracefulFinishTimeout, () {
      _cancelTimers();
      _destroySocket();
      _endFinish();
    });
  }

  void _endFinish() {
    _finishTimer?.cancel();
    _finishTimer = null;
    if (!_finished.isCompleted) {
      _finished.complete();
    }
  }

  /// The socket is closed: nothing is left to ping or to wait for.
  void _onSocketDone() {
    _socketGone = true;
    _cancelTimers();
    _endFinish();
  }

  @override
  Future<void> terminate([int? errorCode]) {
    closedByClient = true;
    _terminated = true;
    _cancelTimers();
    _endFinish();
    _frames.cancel();
    return _terminateInner(errorCode);
  }

  /// Terminates the HTTP/2 connection, and destroys the socket when that does
  /// not complete in [gracefulTerminateTimeout].
  ///
  /// `package:http2` closes its side and then waits for the socket to be done.
  /// When a request is still on its way out to a peer that stopped reading
  /// (or dropped the connection without the client noticing), that write
  /// never completes, the close never happens, and the socket stays open.
  Future<void> _terminateInner(int? errorCode) {
    // The future of package:http2 is not a Future<void> at runtime. After
    // http2's finish() completed, terminate is a no-op. In between, a
    // finishing connection whose writer already closed but whose socket is
    // not done yet throws synchronously when its GOAWAY cannot be written
    // ("Cannot add event after closing"): only its socket is destroyed then.
    final Future<void> terminated = Future<void>.sync(
      () => _inner.terminate(errorCode),
    ).then<void>((_) {}, onError: (Object _) => _destroySocket());
    return terminated.timeout(
      gracefulTerminateTimeout,
      onTimeout: _destroySocket,
    );
  }
}
