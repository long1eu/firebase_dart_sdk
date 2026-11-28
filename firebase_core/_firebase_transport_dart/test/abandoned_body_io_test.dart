// A body the transport stops reading (cut at a cap, cancelled, aborted) must not keep its
// connection. The transport cancels its subscription to the body; with `http.Client()` on the VM
// (IOClient), dart:io then closes the connection instead of reading the rest. A client that kept
// reading would hold the socket and the bandwidth of a server sending without end.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

const int _mib = 1024 * 1024;

/// What the server may still write once the call has returned: the socket buffers of both ends.
const int _allowedAfterReturn = 16 * _mib;

/// How long the server is watched after the call returned.
const Duration _watch = Duration(seconds: 1);

/// A server that answers every request with a chunked body without end (up to [_limit]) of random
/// bytes, so compression cannot shrink it.
///
/// It writes HTTP by hand on a raw socket: `Socket.flush` waits until the bytes are handed to the
/// kernel, so [written] follows what the client takes off the wire. (`dart:io`'s `HttpResponse`
/// cannot measure this: once the client is gone it drops writes without an error, so its count
/// keeps rising.)
final class _EndlessServer {
  _EndlessServer._(this._server, this.status, this.compress);

  static const int _limit = 4096 * _mib;

  final ServerSocket _server;
  final int status;
  final bool compress;

  /// Body bytes (before compression) the server handed to the kernel.
  int written = 0;

  /// Completes when the server could no longer write: the client closed the connection.
  final Completer<void> broken = Completer<void>();

  static Future<_EndlessServer> start({
    int status = 200,
    bool compress = false,
  }) async {
    final ServerSocket server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final _EndlessServer endless = _EndlessServer._(server, status, compress);
    server.listen(endless._answer);
    return endless;
  }

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}/endless');

  Future<void> _answer(Socket socket) async {
    final Completer<void> head = Completer<void>();
    final List<int> request = <int>[];
    socket.listen(
      (Uint8List data) {
        request.addAll(data);
        if (!head.isCompleted && latin1.decode(request).contains('\r\n\r\n')) {
          head.complete();
        }
      },
      onError: (Object _) {},
      onDone: () {},
    );
    unawaited(socket.done.then((Object? _) {}, onError: (Object _) {}));
    await head.future;
    final Random random = Random(7);
    final Uint8List chunk = Uint8List.fromList(
      List<int>.generate(64 * 1024, (int _) => random.nextInt(256)),
    );
    final RawZLibFilter deflate = RawZLibFilter.deflateFilter(gzip: true);
    try {
      socket.add(
        latin1.encode(
          'HTTP/1.1 $status Status\r\n'
          'content-type: application/octet-stream\r\n'
          '${compress ? 'content-encoding: gzip\r\n' : ''}'
          'transfer-encoding: chunked\r\n\r\n',
        ),
      );
      while (written < _limit) {
        final List<int> payload = compress ? _deflated(deflate, chunk) : chunk;
        socket
          ..add(latin1.encode('${payload.length.toRadixString(16)}\r\n'))
          ..add(payload)
          ..add(latin1.encode('\r\n'));
        await socket.flush();
        written += chunk.length;
      }
    } on Object {
      if (!broken.isCompleted) {
        broken.complete();
      }
    }
  }

  /// [chunk] through [deflate], flushed so the client can decode it at once.
  static List<int> _deflated(RawZLibFilter deflate, Uint8List chunk) {
    deflate.process(chunk, 0, chunk.length);
    final BytesBuilder out = BytesBuilder(copy: false);
    for (
      List<int>? part = deflate.processed();
      part != null;
      part = deflate.processed()
    ) {
      out.add(part);
    }
    return out.takeBytes();
  }

  /// Resolves once the server has written at least [bytes]; fails after 10 s.
  Future<void> reached(int bytes) async {
    final Stopwatch waited = Stopwatch()..start();
    while (written < bytes) {
      if (waited.elapsed > const Duration(seconds: 10)) {
        throw StateError(
          'the server wrote ${written ~/ _mib} MiB, not $bytes bytes, in 10 s',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<void> close() => _server.close();
}

http.BaseRequest Function(Future<void> abort) _get(
  Uri url, {
  bool persistent = true,
}) {
  return (Future<void> abort) =>
      http.AbortableRequest('GET', url, abortTrigger: abort)
        ..persistentConnection = persistent;
}

/// What the server did once the call returned.
typedef _AfterReturn = ({int written, bool closed});

/// Watches [server] for [_watch] after the call returned (less when the connection closes first).
Future<_AfterReturn> _watchAfterReturn(_EndlessServer server) async {
  final int atReturn = server.written;
  await Future.any(<Future<void>>[
    server.broken.future,
    Future<void>.delayed(_watch),
  ]);
  // The bytes already in flight when the connection closed.
  await Future<void>.delayed(const Duration(milliseconds: 100));
  return (
    written: server.written - atReturn,
    closed: server.broken.isCompleted,
  );
}

/// Checks that, once the call returned, the server wrote little more and saw its connection close.
Future<void> _expectReleased(_EndlessServer server) async {
  final _AfterReturn after = await _watchAfterReturn(server);
  expect(
    after.written,
    lessThan(_allowedAfterReturn),
    reason:
        'the server wrote ${after.written ~/ _mib} MiB after the call returned',
  );
  expect(
    after.closed,
    isTrue,
    reason:
        'the connection was open ${_watch.inSeconds} s after the call returned',
  );
}

/// A client that ignores the abort and whose body keeps reading after its listener cancels: what
/// the tests would see if the client drained an abandoned body.
final class _DrainingClient extends http.BaseClient {
  _DrainingClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final http.StreamedResponse response = await _inner.send(
      http.Request(request.method, request.url),
    );
    final StreamController<List<int>> body = StreamController<List<int>>();
    response.stream.listen(
      (List<int> chunk) {
        if (body.hasListener) {
          body.add(chunk);
        }
      },
      onError: (Object _) {},
      onDone: body.close,
    );
    return http.StreamedResponse(body.stream, response.statusCode);
  }

  @override
  void close() => _inner.close();
}

void main() {
  late http.Client client;
  late _EndlessServer server;

  setUp(() {
    client = http.Client();
  });

  tearDown(() async {
    client.close();
    await server.close();
  });

  group('sendCapped', () {
    for (final bool persistent in <bool>[true, false]) {
      test('a 2xx body past its cap releases the connection '
          '(persistentConnection $persistent)', () async {
        server = await _EndlessServer.start();
        await expectLater(
          sendCapped(
            client,
            _get(server.url, persistent: persistent),
            successCap: 64 * 1024,
            errorCap: 1024,
            deadline: const Duration(seconds: 10),
          ),
          throwsA(isA<CapExceededException>()),
        );
        await _expectReleased(server);
      });
    }

    test('a gzip 2xx body past its cap releases the connection', () async {
      server = await _EndlessServer.start(compress: true);
      await expectLater(
        sendCapped(
          client,
          _get(server.url),
          successCap: 64 * 1024,
          errorCap: 1024,
          deadline: const Duration(seconds: 10),
        ),
        throwsA(isA<CapExceededException>()),
      );
      await _expectReleased(server);
    });

    test('a non-2xx body cut at its cap releases the connection', () async {
      server = await _EndlessServer.start(status: 500);
      final CappedResponse response = await sendCapped(
        client,
        _get(server.url),
        successCap: 1024,
        errorCap: 64 * 1024,
        deadline: const Duration(seconds: 10),
      );
      expect(response.truncated, isTrue);
      await _expectReleased(server);
    });

    test('a cancel after the headers releases the connection', () async {
      server = await _EndlessServer.start();
      final Completer<void> cancel = Completer<void>();
      // 32 MiB is far past the socket buffers, so the client has parsed the headers and is reading
      // the body when the cancel comes.
      unawaited(server.reached(32 * _mib).then((_) => cancel.complete()));
      await expectLater(
        sendCapped(
          client,
          _get(server.url),
          successCap: 1024 * _mib,
          errorCap: 1024,
          deadline: const Duration(seconds: 10),
          cancel: cancel.future,
        ),
        throwsA(
          isA<TransportException>().having(
            (TransportException e) => e.failure,
            'failure',
            TransportFailure.cancelled,
          ),
        ),
      );
      await _expectReleased(server);
    });
  });

  group('sendStreaming', () {
    test('cancelling the body subscription releases the connection', () async {
      server = await _EndlessServer.start();
      final http.StreamedResponse response = await sendStreaming(
        client,
        _get(server.url),
        headersDeadline: const Duration(seconds: 10),
      );
      final Completer<void> enough = Completer<void>();
      int read = 0;
      final StreamSubscription<List<int>> subscription = response.stream.listen(
        (List<int> chunk) {
          read += chunk.length;
          if (read >= _mib && !enough.isCompleted) {
            enough.complete();
          }
        },
      );
      await enough.future;
      await subscription.cancel();
      await _expectReleased(server);
    });

    test('a cancel before the body is listened to releases the '
        'connection', () async {
      server = await _EndlessServer.start();
      final Completer<void> cancel = Completer<void>();
      final http.StreamedResponse response = await sendStreaming(
        client,
        _get(server.url),
        headersDeadline: const Duration(seconds: 10),
        cancel: cancel.future,
      );
      cancel.complete();
      // Let the cancel end the body before anyone listens to it.
      await Future<void>.delayed(Duration.zero);
      await expectLater(
        response.stream.drain<void>(),
        throwsA(isA<TransportException>()),
      );
      await _expectReleased(server);
    });

    test('readCapped cutting the body releases the connection', () async {
      server = await _EndlessServer.start();
      final http.StreamedResponse response = await sendStreaming(
        client,
        _get(server.url),
        headersDeadline: const Duration(seconds: 10),
      );
      final CappedResponse read = await readCapped(
        response,
        cap: 64 * 1024,
        deadline: const Duration(seconds: 10),
      );
      expect(read.truncated, isTrue);
      await _expectReleased(server);
    });
  });

  test('negative control: a client that keeps reading is reported', () async {
    server = await _EndlessServer.start();
    final http.Client draining = _DrainingClient(client);
    await expectLater(
      sendCapped(
        draining,
        _get(server.url),
        successCap: 64 * 1024,
        errorCap: 1024,
        deadline: const Duration(seconds: 10),
      ),
      throwsA(isA<CapExceededException>()),
    );
    final _AfterReturn after = await _watchAfterReturn(server);
    expect(after.written, greaterThan(_allowedAfterReturn));
    expect(after.closed, isFalse);
  });

  group('readCapped on the client response', () {
    test('cutting the body releases the connection', () async {
      server = await _EndlessServer.start();
      final http.StreamedResponse response = await client.send(
        http.Request('GET', server.url),
      );
      final CappedResponse read = await readCapped(
        response,
        cap: 64 * 1024,
        deadline: const Duration(seconds: 10),
      );
      expect(read.truncated, isTrue);
      await _expectReleased(server);
    });
  });
}
