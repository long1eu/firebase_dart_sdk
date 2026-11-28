/// A plaintext HTTP/2 server that writes raw frames, for the tests that need what
/// `package:grpc`'s server cannot send: a message prefix alone, a prefix split across DATA frames,
/// padded DATA frames, and pings left unanswered.
///
/// It speaks only what a gRPC client needs: the connection preface, SETTINGS and their
/// acknowledgement, PING, and the client's request HEADERS, which it hands to the test as a
/// [RawStream]. It uses `dart:io` only, so other packages' tests can import it.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

const int _data = 0x0;
const int _headers = 0x1;
const int _settings = 0x4;
const int _ping = 0x6;
const int _continuation = 0x9;

const int _flagAck = 0x1;
const int _flagEndStream = 0x1;
const int _flagEndHeaders = 0x4;
const int _flagPadded = 0x8;

/// The 24 bytes a client sends before its first frame.
const int _prefaceLength = 24;

/// A local server; the `onRequest` of [start] is called for every request a client starts.
final class RawH2Server {
  RawH2Server._(this._server, this._onRequest, this._answerPings, this._silent);

  /// Starts a server on the IPv4 loopback address.
  ///
  /// When [answerPings] is false, PING frames are counted and never acknowledged. When [silent],
  /// the server accepts connections and never writes a byte: no SETTINGS, so no HTTP/2 connection
  /// is ever established.
  static Future<RawH2Server> start(
    void Function(RawStream stream) onRequest, {
    bool answerPings = true,
    bool silent = false,
  }) async {
    final ServerSocket socket = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final RawH2Server server = RawH2Server._(
      socket,
      onRequest,
      answerPings,
      silent,
    );
    socket.listen(server._serve);
    return server;
  }

  final ServerSocket _server;
  final void Function(RawStream stream) _onRequest;
  final bool _answerPings;
  final bool _silent;
  final List<Socket> _sockets = <Socket>[];

  /// The port the server listens on.
  int get port => _server.port;

  /// The number of connections accepted.
  int get connections => _sockets.length;

  /// The number of PING frames (not acknowledgements) received.
  int pingsReceived = 0;

  /// Drops every connection and stops listening.
  Future<void> close() async {
    for (final Socket socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }

  void _serve(Socket socket) {
    _sockets.add(socket);
    if (_silent) {
      socket.listen((Uint8List _) {}, onError: (Object _) {});
      return;
    }
    final _Connection connection = _Connection(socket);
    connection.write(_settings, 0, 0, const <int>[]);
    final List<int> pending = <int>[];
    bool prefaceRead = false;
    socket.listen(
      (Uint8List data) {
        pending.addAll(data);
        if (!prefaceRead) {
          if (pending.length < _prefaceLength) {
            return;
          }
          pending.removeRange(0, _prefaceLength);
          prefaceRead = true;
        }
        while (pending.length >= 9) {
          final int length =
              (pending[0] << 16) | (pending[1] << 8) | pending[2];
          if (pending.length < 9 + length) {
            break;
          }
          final int type = pending[3];
          final int flags = pending[4];
          final int streamId =
              ((pending[5] & 0x7f) << 24) |
              (pending[6] << 16) |
              (pending[7] << 8) |
              pending[8];
          final List<int> payload = pending.sublist(9, 9 + length);
          pending.removeRange(0, 9 + length);
          _onFrame(connection, type, flags, streamId, payload);
        }
      },
      onError: (Object _) {
        connection.closed = true;
      },
      onDone: () {
        connection.closed = true;
        socket.destroy();
      },
    );
  }

  void _onFrame(
    _Connection connection,
    int type,
    int flags,
    int streamId,
    List<int> payload,
  ) {
    switch (type) {
      case _settings:
        if (flags & _flagAck == 0) {
          connection.write(_settings, _flagAck, 0, const <int>[]);
        }
      case _ping:
        if (flags & _flagAck == 0) {
          pingsReceived++;
          if (_answerPings) {
            connection.write(_ping, _flagAck, 0, payload);
          }
        }
      case _headers:
      case _continuation:
        if (flags & _flagEndHeaders != 0) {
          _onRequest(RawStream._(connection, streamId));
        }
      default:
        break;
    }
  }
}

/// The socket of one connection, written frame by frame.
final class _Connection {
  _Connection(this._socket);

  final Socket _socket;

  /// Whether the client went away; later writes are dropped.
  bool closed = false;

  void write(int type, int flags, int streamId, List<int> payload) {
    if (closed) {
      return;
    }
    final int length = payload.length;
    _socket.add(<int>[
      (length >> 16) & 0xff,
      (length >> 8) & 0xff,
      length & 0xff,
      type,
      flags,
      (streamId >> 24) & 0x7f,
      (streamId >> 16) & 0xff,
      (streamId >> 8) & 0xff,
      streamId & 0xff,
      ...payload,
    ]);
  }
}

/// The response side of one request.
final class RawStream {
  RawStream._(this._connection, this.id);

  final _Connection _connection;

  /// The HTTP/2 stream id.
  final int id;

  /// Sends the response headers: `:status: 200` and `content-type: application/grpc`.
  void sendHeaders() {
    _connection.write(_headers, _flagEndHeaders, id, <int>[
      // Indexed field 8 of the static table: `:status: 200`.
      0x88,
      // Literal without indexing, name from static entry 31 (`content-type`): 15 + 16.
      0x0f,
      0x10,
      16,
      ...'application/grpc'.codeUnits,
    ]);
  }

  /// Sends a HEADERS frame of exactly [fields], in order, each as a literal (a `:status` field
  /// too), for replies that are not gRPC replies: another status, another content-type, or none.
  /// With [endStream] the stream ends with these headers.
  void sendRawHeaders(List<(String, String)> fields, {bool endStream = false}) {
    _connection.write(
      _headers,
      _flagEndHeaders | (endStream ? _flagEndStream : 0),
      id,
      <int>[
        for (final (String name, String value) in fields)
          ..._literal(name, value),
      ],
    );
  }

  /// Sends [bytes] in one DATA frame, with [padding] bytes of padding (the PADDED flag is set when
  /// it is above 0).
  void sendData(List<int> bytes, {int padding = 0, bool endStream = false}) {
    int flags = endStream ? _flagEndStream : 0;
    final List<int> payload;
    if (padding > 0) {
      flags |= _flagPadded;
      payload = <int>[padding, ...bytes, ...List<int>.filled(padding, 0)];
    } else {
      payload = bytes;
    }
    _connection.write(_data, flags, id, payload);
  }

  /// Ends the stream with the trailer `grpc-status: <status>`.
  void sendTrailers({int status = 0}) {
    _connection.write(_headers, _flagEndHeaders | _flagEndStream, id, <int>[
      ..._literal('grpc-status', '$status'),
    ]);
  }

  static List<int> _literal(String name, String value) => <int>[
    // Literal without indexing, new name; both strings are short and not Huffman coded.
    0x00,
    name.length,
    ...name.codeUnits,
    value.length,
    ...value.codeUnits,
  ];
}

/// The 5-byte gRPC prefix of an uncompressed message of [length] bytes.
List<int> grpcPrefix(int length) => <int>[
  0,
  (length >> 24) & 0xff,
  (length >> 16) & 0xff,
  (length >> 8) & 0xff,
  length & 0xff,
];

/// [body] as one uncompressed gRPC message: its prefix, then the bytes.
List<int> grpcMessage(List<int> body) => <int>[
  ...grpcPrefix(body.length),
  ...body,
];
