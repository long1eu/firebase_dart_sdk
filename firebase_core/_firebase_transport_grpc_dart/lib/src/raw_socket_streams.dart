// Copied from cloud_firestore/cloud_firestore_dart/lib/src/firebase/firestore/remote/datastore/
// raw_socket_streams.dart at 42aa44f2. Changed: only the ignore below. Firestore no longer keeps a
// copy: its channel is built on this package.
//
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

// Some members stay undocumented, as in the Firestore file this was copied from.
// ignore_for_file: public_member_api_docs

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// The bytes read from and written to a [RawSocket] (a [RawSecureSocket]
/// after its handshake), as the stream and the sink that HTTP/2 runs on.
///
/// `SecureSocket.secure` would give a [Socket], but it takes the socket over
/// before the handshake and exposes nothing until the handshake ends, so a
/// handshake that stalls cannot be aborted. The connector runs
/// [RawSecureSocket.secure] instead, keeps the [RawSocket] to close it when
/// the handshake times out, and wraps the secured socket in this class.
///
/// Pass that [RawSocket] as `underlying`: [destroy] closes it as well, because
/// closing a [RawSecureSocket] does not close its TCP connection while
/// encrypted bytes wait to be sent (a peer that stopped reading), which would
/// keep the connection open, and the isolate alive, indefinitely.
///
/// Like a [Socket]: reading pauses while the listener is paused; [addStream]
/// pauses its source while written bytes wait for the socket; [close] sends
/// what is pending and then shuts down the sending side; the socket is closed
/// once both sides are done (the peer's end of the stream is only seen while
/// the stream is listened to, as HTTP/2 always does), and [close] completes
/// with [done]. Unlike a [Socket], [done] never completes with
/// an error (an error goes to the listener, and the socket is destroyed).
///
/// The graceful end is bounded by [closeTimeout], counted from the first of
/// [close], the end of the peer's stream and the cancel of the listener:
/// after that the socket is destroyed. A peer that does not read would
/// otherwise hold the connection open forever, and HTTP/2 never calls
/// [close] while an upload is stalled (its pipe waits for [addStream], whose
/// source stays paused).
final class RawSocketStreams extends Stream<List<int>>
    implements StreamSink<List<int>> {
  RawSocketStreams(this._socket, {RawSocket? underlying})
    : _underlying = underlying {
    _incoming = StreamController<List<int>>(
      onListen: _enableReads,
      onPause: _disableReads,
      onResume: _enableReads,
      onCancel: _onCancel,
    );
    _socket.readEventsEnabled = false;
    _events = _socket.listen(_onEvent, onError: _onError, onDone: _onClosed);
  }

  final RawSocket _socket;
  final RawSocket? _underlying;

  /// How long the end of the connection may take, from the first of [close],
  /// the end of the peer's stream and the cancel of the listener, before the
  /// socket is destroyed: sending what is pending needs a peer that reads,
  /// and both sides have to end.
  static const Duration closeTimeout = Duration(seconds: 5);
  Timer? _closeTimer;
  late final StreamSubscription<RawSocketEvent> _events;
  late final StreamController<List<int>> _incoming;
  final Completer<void> _done = Completer<void>();

  final List<List<int>> _pending = <List<int>>[];
  int _offset = 0;
  StreamSubscription<List<int>>? _source;
  Completer<void>? _sourceDone;
  bool _closing = false;
  bool _sendShutdown = false;
  bool _readsCancelled = false;
  bool _closingGracefully = false;

  bool get _isClosed => _done.isCompleted;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _incoming.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  void add(List<int> data) {
    if (_source != null) {
      throw StateError('addStream is running');
    }
    _write(data);
  }

  void _write(List<int> data) {
    if (_closing || _isClosed) {
      throw StateError('The socket is closed');
    }
    if (data.isEmpty) {
      return;
    }
    _pending.add(data);
    _flush();
  }

  /// Destroys the socket: a sink of a socket has no way to send an error.
  @override
  void addError(Object error, [StackTrace? stackTrace]) => destroy();

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    if (_source != null) {
      throw StateError('addStream is already running');
    }
    if (_closing || _isClosed) {
      throw StateError('The socket is closed');
    }
    final Completer<void> completer = _sourceDone = Completer<void>();
    _source = stream.listen(
      (List<int> data) {
        if (_closing || _isClosed) {
          return;
        }
        _write(data);
        if (_pending.isNotEmpty) {
          _source?.pause();
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _endSource();
        addError(error, stackTrace);
      },
      onDone: _endSource,
      cancelOnError: true,
    );
    return completer.future;
  }

  @override
  Future<void> close() {
    if (_source != null) {
      throw StateError('addStream is running');
    }
    if (!_closing) {
      _closing = true;
      _startCloseTimer();
      if (_pending.isEmpty) {
        _shutdownSend();
      }
    }
    return done;
  }

  /// Completes when the socket is closed, normally in every case.
  @override
  Future<void> get done => _done.future;

  /// Closes the socket at once, dropping what was not sent yet, and the
  /// `underlying` socket with it.
  void destroy() {
    if (_isClosed) {
      return;
    }
    _closeQuietly(_socket);
    final RawSocket? underlying = _underlying;
    if (underlying != null) {
      _closeQuietly(underlying);
    }
    _onClosed();
  }

  static void _closeQuietly(RawSocket socket) {
    unawaited(socket.close().then<void>((_) {}, onError: (Object _) {}));
  }

  void _onEvent(RawSocketEvent event) {
    if (event == RawSocketEvent.read) {
      final Uint8List? data = _socket.read();
      if (data != null && !_incoming.isClosed) {
        _incoming.add(data);
      }
    } else if (event == RawSocketEvent.write) {
      _flush();
    } else if (event == RawSocketEvent.readClosed) {
      _closeIncoming();
      // Closing the input also cancels its listener, and _onCancel starts the
      // same timer: this call only makes the order explicit.
      _startCloseTimer();
      _closeWhenBothSidesDone();
    } else if (event == RawSocketEvent.closed) {
      _onClosed();
    }
  }

  void _startCloseTimer() {
    if (!_isClosed) {
      _closeTimer ??= Timer(closeTimeout, destroy);
    }
  }

  void _onError(Object error, StackTrace stackTrace) {
    if (!_incoming.isClosed) {
      _incoming.addError(error, stackTrace);
    }
    destroy();
  }

  void _enableReads() {
    if (!_isClosed && !_readsCancelled) {
      _socket.readEventsEnabled = true;
    }
  }

  void _disableReads() {
    if (!_isClosed) {
      _socket.readEventsEnabled = false;
    }
  }

  void _onCancel() {
    _readsCancelled = true;
    // HTTP/2 cancels its input only when the connection fails (a protocol
    // error); it then closes its output too, unless a write is stalled.
    _startCloseTimer();
    _disableReads();
    _closeWhenBothSidesDone();
  }

  void _flush() {
    if (_isClosed) {
      return;
    }
    try {
      while (_pending.isNotEmpty) {
        final List<int> chunk = _pending.first;
        _offset += _socket.write(chunk, _offset);
        if (_offset < chunk.length) {
          _socket.writeEventsEnabled = true;
          return;
        }
        _pending.removeAt(0);
        _offset = 0;
      }
    } on SocketException catch (e, stackTrace) {
      _onError(e, stackTrace);
      return;
    }
    final StreamSubscription<List<int>>? source = _source;
    if (source != null && source.isPaused) {
      source.resume();
    }
    if (_closing) {
      _shutdownSend();
    }
  }

  void _shutdownSend() {
    if (_sendShutdown || _isClosed) {
      return;
    }
    _sendShutdown = true;
    try {
      _socket.shutdown(SocketDirection.send);
    } on SocketException {
      destroy();
      return;
    }
    _closeWhenBothSidesDone();
  }

  /// Closes the socket once both sides are done. [RawSecureSocket.close]
  /// hands the encrypted bytes it still holds to the kernel before it closes
  /// the TCP connection, and [done] completes after that. That does not
  /// guarantee delivery: the close shuts the receiving side first, so a
  /// packet the peer sends afterwards (a PING ACK, a WINDOW_UPDATE, a
  /// GOAWAY) makes the kernel reset the connection and drop what is still
  /// queued, which is harmless for the end of an HTTP/2 connection. Against a
  /// peer that does not read, the bytes are never handed over; the close timer
  /// (started by [close], the end of the peer's stream or the cancel of the
  /// listener) then destroys the socket.
  void _closeWhenBothSidesDone() {
    if (_closingGracefully ||
        !_sendShutdown ||
        !(_readsCancelled || _incoming.isClosed)) {
      return;
    }
    _closingGracefully = true;
    unawaited(
      _socket.close().then<void>(
        (_) => _onClosed(),
        onError: (Object _) => destroy(),
      ),
    );
  }

  void _closeIncoming() {
    if (!_incoming.isClosed) {
      unawaited(_incoming.close());
    }
  }

  void _endSource() {
    _source = null;
    final Completer<void>? completer = _sourceDone;
    _sourceDone = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _onClosed() {
    if (_isClosed) {
      return;
    }
    _pending.clear();
    _closeTimer?.cancel();
    unawaited(_events.cancel());
    _closeIncoming();
    final StreamSubscription<List<int>>? source = _source;
    if (source != null) {
      unawaited(source.cancel());
    }
    _endSource();
    _done.complete();
  }
}
