// A counting, optionally delaying TCP proxy between a Realtime Database client and the emulator.
//
// It counts, per direction, bytes, WebSocket frames and messages (after the HTTP upgrade), and the HTTP requests
// (client to server) of a plain HTTP connection. With a round-trip time above zero every chunk is released half
// of it later in each direction (the TCP handshake is not delayed). Reads are not throttled.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

class Counters {
  int connections = 0;
  int httpRequests = 0;
  int c2sBytes = 0, s2cBytes = 0;
  int c2sFrames = 0,
      s2cFrames = 0; // every WebSocket frame, control frames included
  int c2sMessages = 0,
      s2cMessages = 0; // data messages (FIN frames of text/binary/continuation)
  int c2sControl = 0, s2cControl = 0; // ping, pong, close

  Map<String, Object?> toJson() => <String, Object?>{
        'connections': connections,
        'http_requests': httpRequests,
        'c2s_bytes': c2sBytes,
        's2c_bytes': s2cBytes,
        'c2s_ws_frames': c2sFrames,
        's2c_ws_frames': s2cFrames,
        'c2s_ws_messages': c2sMessages,
        's2c_ws_messages': s2cMessages,
        'c2s_ws_control': c2sControl,
        's2c_ws_control': s2cControl,
      };
}

enum _Mode { http, ws, raw }

/// Parses one direction of a connection just far enough to count messages.
class _Parser {
  _Parser(this.clientToServer, this.c);
  final bool clientToServer;
  final Counters c;
  _Mode mode = _Mode.http;
  final List<int> _buf =
      <int>[]; // HTTP header bytes, or a WebSocket frame header
  int _skip = 0;

  void feed(Uint8List d) {
    if (clientToServer) {
      c.c2sBytes += d.length;
    } else {
      c.s2cBytes += d.length;
    }
    int i = 0;
    while (i < d.length) {
      if (_skip > 0) {
        final int t = math.min(_skip, d.length - i);
        _skip -= t;
        i += t;
        continue;
      }
      if (mode == _Mode.raw) return;
      _buf.add(d[i++]);
      if (mode == _Mode.http) {
        _onHttpByte();
      } else {
        _onWsByte();
      }
    }
  }

  void _onHttpByte() {
    final int n = _buf.length;
    if (n < 4 ||
        _buf[n - 1] != 10 ||
        _buf[n - 2] != 13 ||
        _buf[n - 3] != 10 ||
        _buf[n - 4] != 13) {
      if (n > 65536) mode = _Mode.raw;
      return;
    }
    final String head = String.fromCharCodes(_buf).toLowerCase();
    _buf.clear();
    if (clientToServer) c.httpRequests++;
    if (clientToServer && head.contains('upgrade: websocket')) {
      c.httpRequests--; // the upgrade is not a request/response exchange
      mode = _Mode.ws;
    } else if (!clientToServer && head.startsWith('http/1.1 101')) {
      mode = _Mode.ws;
    } else {
      final Match? m = RegExp(r'content-length:\s*(\d+)').firstMatch(head);
      if (m != null) {
        _skip = int.parse(m.group(1)!);
      } else if (head.contains('chunked')) {
        mode = _Mode.raw; // bodies of chunked messages are not walked
      }
    }
  }

  void _onWsByte() {
    if (_buf.length < 2) return;
    final int b0 = _buf[0], b1 = _buf[1];
    final bool masked = b1 & 0x80 != 0;
    final int l7 = b1 & 0x7f;
    final int ext = l7 == 126 ? 2 : (l7 == 127 ? 8 : 0);
    final int need = 2 + ext + (masked ? 4 : 0);
    if (_buf.length < need) return;
    int len = l7;
    if (ext > 0) {
      len = 0;
      for (int k = 0; k < ext; k++) {
        len = (len << 8) | _buf[2 + k];
      }
    }
    final int opcode = b0 & 0x0f;
    final bool fin = b0 & 0x80 != 0;
    if (clientToServer) {
      c.c2sFrames++;
    } else {
      c.s2cFrames++;
    }
    if (opcode >= 8) {
      clientToServer ? c.c2sControl++ : c.s2cControl++;
    } else if (fin) {
      clientToServer ? c.c2sMessages++ : c.s2cMessages++;
    }
    _buf.clear();
    _skip = len;
  }
}

class CountingProxy {
  CountingProxy._(this._server, this.targetHost, this.targetPort, this.rtt);

  final ServerSocket _server;
  final String targetHost;
  final int targetPort;
  final Duration rtt;
  Counters counters = Counters();
  final Set<Socket> _sockets = <Socket>{};

  int get port => _server.port;

  static Future<CountingProxy> start(String targetHost, int targetPort,
      {Duration rtt = Duration.zero}) async {
    final ServerSocket s =
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final CountingProxy p = CountingProxy._(s, targetHost, targetPort, rtt);
    s.listen(p._onClient);
    return p;
  }

  /// Returns the counts since the last reset and starts new ones.
  Map<String, Object?> takeCounters() {
    final Map<String, Object?> j = counters.toJson();
    counters = Counters();
    return j;
  }

  Future<void> _onClient(Socket client) async {
    counters.connections++;
    Socket server;
    try {
      server = await Socket.connect(targetHost, targetPort);
    } on Object {
      client.destroy();
      return;
    }
    client.setOption(SocketOption.tcpNoDelay, true);
    server.setOption(SocketOption.tcpNoDelay, true);
    _sockets
      ..add(client)
      ..add(server);
    final Counters c =
        counters; // counts of a connection stay with the epoch it started in
    _pipe(client, server, _Parser(true, c));
    _pipe(server, client, _Parser(false, c));
  }

  void _pipe(Socket from, Socket to, _Parser parser) {
    final Duration oneWay = rtt ~/ 2;
    bool closed = false;
    void closeTo() {
      if (closed) return;
      closed = true;
      Future<void>.delayed(oneWay, () {
        to.destroy();
        _sockets.remove(to);
      });
    }

    from.listen(
      (Uint8List d) {
        parser.feed(d);
        if (oneWay == Duration.zero) {
          try {
            to.add(d);
          } on Object {
            from.destroy();
          }
        } else {
          Timer(oneWay, () {
            try {
              to.add(d);
            } on Object {
              from.destroy();
            }
          });
        }
      },
      onDone: closeTo,
      onError: (Object _) {
        closeTo();
        from.destroy();
      },
      cancelOnError: true,
    );
    to.done.then((_) {}, onError: (Object _) => from.destroy());
  }

  Future<void> close() async {
    await _server.close();
    for (final Socket s in _sockets.toList()) {
      s.destroy();
    }
    _sockets.clear();
  }
}
