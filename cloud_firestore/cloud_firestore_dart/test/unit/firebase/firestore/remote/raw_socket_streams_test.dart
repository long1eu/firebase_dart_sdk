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

// gRPC over TLS through KeepAliveTransportConnector, which runs HTTP/2 on RawSocketStreams (the
// RawSecureSocket adapter) instead of a SecureSocket.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/keep_alive_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/raw_socket_streams.dart';
import 'package:grpc/grpc.dart';
import 'package:test/test.dart';

import '../../../../util/child_probe.dart';
import '../../../../util/self_signed_certificate.dart';

final ClientMethod<List<int>, List<int>> _echo =
    ClientMethod<List<int>, List<int>>(
      '/test.Echo/Echo',
      (List<int> value) => value,
      (List<int> value) => value,
    );

/// Echoes each request, reversed.
class _EchoService extends Service {
  _EchoService() {
    $addMethod(
      ServiceMethod<List<int>, List<int>>(
        'Echo',
        (ServiceCall call, Stream<List<int>> requests) =>
            requests.map((List<int> value) => value.reversed.toList()),
        true,
        true,
        (List<int> value) => value,
        (List<int> value) => value,
      ),
    );
  }

  @override
  String get $name => 'test.Echo';
}

List<int> _payload(int length, int seed) => Uint8List.fromList(
  List<int>.generate(length, (int i) => (i * 31 + seed) & 0xff),
);

void main() {
  late SelfSignedCertificate certificate;
  late Server server;

  setUpAll(() async {
    if (SelfSignedCertificate.unavailableReason != null) {
      return;
    }
    certificate = SelfSignedCertificate.create(
      'localhost',
      ips: <String>['127.0.0.1'],
    );
    server = Server.create(services: <Service>[_EchoService()]);
    await server.serve(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      security: ServerTlsCredentials(
        certificate: certificate.certificate,
        privateKey: certificate.privateKey,
      ),
    );
  });

  tearDownAll(() async {
    if (SelfSignedCertificate.unavailableReason != null) {
      return;
    }
    await server.shutdown();
    certificate.delete();
  });

  for (final int window in <int>[65535, 1 << 20]) {
    group(
      'with an HTTP/2 window of $window bytes',
      () {
        late KeepAliveTransportConnector connector;
        late ClientTransportConnectorChannel channel;

        setUp(() {
          connector = KeepAliveTransportConnector(
            host: '127.0.0.1',
            port: server.port!,
            credentials: ChannelCredentials.secure(
              certificates: certificate.certificate,
              authority: 'localhost',
            ),
            pingInterval: const Duration(seconds: 30),
            pingTimeout: const Duration(seconds: 20),
            connectTimeout: const Duration(seconds: 10),
            flowControlWindow: window,
          );
          channel = ClientTransportConnectorChannel(
            connector,
            options: const ChannelOptions(
              credentials: ChannelCredentials.insecure(),
            ),
          );
        });

        tearDown(() => channel.terminate());

        test(
          'small and multi-megabyte messages go both ways, on concurrent calls',
          () async {
            final List<List<int>> requests = <List<int>>[
              _payload(1, 1),
              _payload(4 << 20, 2),
              _payload(70000, 3),
            ];
            final List<Future<List<List<int>>>> calls =
                <Future<List<List<int>>>>[
                  for (int i = 0; i < 3; i++)
                    Client(channel)
                        .$createStreamingCall(
                          _echo,
                          Stream<List<int>>.fromIterable(requests),
                        )
                        .toList(),
                ];
            for (final List<List<int>> responses in await Future.wait(calls)) {
              expect(responses, hasLength(requests.length));
              for (int i = 0; i < requests.length; i++) {
                expect(responses[i], requests[i].reversed.toList());
              }
            }
            expect(connector.connectionsOpened, 1);
          },
          timeout: const Timeout(Duration(minutes: 1)),
        );

        test(
          'a new connection is made after the channel lost the previous one',
          () async {
            final List<int> first = await Client(
              channel,
            ).$createUnaryCall(_echo, <int>[1, 2]);
            expect(first, <int>[2, 1]);
            connector.shutdown();
            await connector.done.timeout(const Duration(seconds: 5));

            final List<int> second = await Client(
              channel,
            ).$createUnaryCall(_echo, <int>[3, 4]);
            expect(second, <int>[4, 3]);
            expect(connector.connectionsOpened, 2);
          },
        );
      },
      skip: SelfSignedCertificate.unavailableReason,
    );
  }

  test(
    'a close after destroy (http2 closing its side after the keepalive teardown) leaves no timer '
    'that keeps the isolate alive',
    () async {
      final SecureServerSocket tlsServer = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChainBytes(certificate.certificate)
          ..usePrivateKeyBytes(certificate.privateKey),
      );
      final List<SecureSocket> accepted = <SecureSocket>[];
      tlsServer.listen(
        (SecureSocket socket) {
          accepted.add(socket);
          socket.listen((_) {}, onError: (Object _) {});
        },
        // The probe destroys its side right after the handshake; the server may still be
        // finishing it.
        onError: (Object _) {},
      );
      addTearDown(() async {
        for (final SecureSocket socket in accepted) {
          socket.destroy();
        }
        await tlsServer.close();
      });

      final ChildProbeResult result = await runChildProbe(
        _destroyThenCloseProbe,
        <String>['${tlsServer.port}', certificate.certificatePath],
        marker: 'probe-destroyed',
      );

      expect(
        result.exitCode,
        0,
        reason: 'the probe did not exit (null) or failed:\n${result.output}',
      );
      expect(
        result.afterMarker,
        lessThan(RawSocketStreams.closeTimeout - const Duration(seconds: 2)),
        reason:
            'a close timer armed after destroy keeps the isolate alive for closeTimeout',
      );
    },
    skip: SelfSignedCertificate.unavailableReason,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  group(
    'RawSocketStreams on a TLS connection',
    () {
      late SecureServerSocket tlsServer;
      late RawSocket raw;
      late RawSocketStreams streams;
      late SecureSocket peer;

      setUp(() async {
        final SecurityContext serverContext = SecurityContext()
          ..useCertificateChainBytes(certificate.certificate)
          ..usePrivateKeyBytes(certificate.privateKey);
        tlsServer = await SecureServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
          serverContext,
        );
        final Future<SecureSocket> accepted = tlsServer.first;
        raw = await RawSocket.connect(
          InternetAddress.loopbackIPv4,
          tlsServer.port,
        );
        final RawSecureSocket secure = await RawSecureSocket.secure(
          raw,
          host: 'localhost',
          context: SecurityContext(withTrustedRoots: false)
            ..setTrustedCertificatesBytes(certificate.certificate),
        );
        streams = RawSocketStreams(secure, underlying: raw);
        peer = await accepted;
      });

      tearDown(() async {
        streams.destroy();
        peer.destroy();
        await tlsServer.close();
      });

      /// Completes when the peer's stream ends, with or without an error. Listening reads (and
      /// drops) what the peer receives.
      Future<void> peerSeesEnd() {
        final Completer<void> ended = Completer<void>();
        peer.listen(
          (_) {},
          onError: (Object _) {
            if (!ended.isCompleted) {
              ended.complete();
            }
          },
          onDone: () {
            if (!ended.isCompleted) {
              ended.complete();
            }
          },
        );
        return ended.future;
      }

      Future<List<int>> collect(Stream<List<int>> stream) =>
          stream.fold<List<int>>(
            <int>[],
            (List<int> all, List<int> chunk) => all..addAll(chunk),
          );

      test(
        'destroy closes the TCP connection while encrypted bytes still wait to be sent',
        () async {
          // The peer does not read: the upload stalls in the TLS and TCP buffers.
          streams.add(_payload(64 << 20, 1));
          await Future<void>.delayed(const Duration(milliseconds: 200));

          streams.destroy();
          await streams.done.timeout(const Duration(seconds: 5));

          // While the peer still does not read, the TCP socket must be closed. (A peer that
          // reads would drain the TLS buffer and let a graceful close finish, hiding the bug.)
          final Stopwatch stopwatch = Stopwatch()..start();
          while (_isOpen(raw) &&
              stopwatch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(_isOpen(raw), isFalse, reason: 'the TCP socket is still open');
          await peerSeesEnd().timeout(const Duration(seconds: 5));
        },
      );

      test(
        'a paused listener stops the reads, so the peer cannot send everything',
        () async {
          final List<int> received = <int>[];
          final StreamSubscription<List<int>> subscription = streams.listen(
            received.addAll,
          );
          subscription.pause();
          final List<int> data = _payload(64 << 20, 2);
          peer.add(data);
          bool flushed = false;
          final Future<void> flush = peer.flush().then((_) => flushed = true);

          await Future<void>.delayed(const Duration(seconds: 1));
          expect(
            flushed,
            isFalse,
            reason: 'the reads went on while the listener was paused',
          );

          subscription.resume();
          await flush.timeout(const Duration(seconds: 20));
          while (received.length < data.length) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(received, data);
          await subscription.cancel();
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test(
        'addStream pauses its source while the peer does not read',
        () async {
          bool paused = false;
          final StreamController<List<int>> source =
              StreamController<List<int>>(onPause: () => paused = true);
          final List<int> data = <int>[];
          for (int i = 0; i < 64; i++) {
            final List<int> chunk = _payload(256 << 10, i);
            data.addAll(chunk);
            source.add(chunk);
          }
          unawaited(source.close());
          final Future<void> added = streams.addStream(source.stream);

          final Stopwatch stopwatch = Stopwatch()..start();
          while (!paused && stopwatch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(paused, isTrue);

          final Future<void> drained = streams.drain<void>();
          final Future<List<int>> received = collect(peer);
          await added.timeout(const Duration(seconds: 20));
          final Future<void> closed = streams.close();
          expect(await received.timeout(const Duration(seconds: 20)), data);
          await peer.close();
          await drained.timeout(const Duration(seconds: 5));
          await closed.timeout(const Duration(seconds: 5));
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test(
        'after the peer is destroyed, writes end the adapter, and done completes normally',
        () async {
          bool ended = false;
          streams.listen(
            (_) {},
            onError: (Object _) => ended = true,
            onDone: () => ended = true,
          );
          peer.destroy();

          final Stopwatch stopwatch = Stopwatch()..start();
          while (!(await _isDone(streams)) &&
              stopwatch.elapsed < const Duration(seconds: 10)) {
            try {
              streams.add(_payload(64 << 10, 3));
            } on StateError {
              // Closed between the check and the write.
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await expectLater(streams.done, completes);
          expect(ended, isTrue);
        },
      );

      test(
        'after the peer closes its side, the adapter can still send, then close',
        () async {
          final Future<List<int>> received = collect(peer);
          final Future<List<int>> fromPeer = collect(streams);
          await peer.close();
          expect(await fromPeer.timeout(const Duration(seconds: 5)), isEmpty);

          final List<int> data = _payload(3 << 20, 4);
          streams.add(data);
          await streams.close().timeout(const Duration(seconds: 20));

          expect(await received.timeout(const Duration(seconds: 20)), data);
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test(
        'cancelling the listener and closing the sink closes the connection',
        () async {
          final Future<void> peerEnded = peerSeesEnd();
          final StreamSubscription<List<int>> subscription = streams.listen(
            (_) {},
          );
          // Close first: the connection must close when the listener goes away afterwards.
          final Future<void> closed = streams.close();
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await subscription.cancel();
          await closed.timeout(const Duration(seconds: 5));
          await peerEnded.timeout(const Duration(seconds: 5));
        },
      );

      test('close is bounded: against a peer that ended its side and does not read, the TCP socket '
          'is closed and done completes', () async {
        // This test guards the close() path. The timer that the end of the peer's stream
        // starts is not pinned alone by any test: closing the input then cancels its listener,
        // and _onCancel starts the same timer. The stalled-addStream and cancel tests fail
        // only when both calls are removed.
        final Future<List<int>> fromPeer = collect(streams);
        // The bound counts from the end of the peer's stream, the first of the two ends.
        final Stopwatch stopwatch = Stopwatch()..start();
        await peer.close();
        expect(await fromPeer.timeout(const Duration(seconds: 5)), isEmpty);
        // The peer reads nothing more: this upload never drains.
        streams.add(_payload(64 << 20, 7));
        await Future<void>.delayed(const Duration(milliseconds: 200));

        unawaited(streams.close());
        // done arrives within the bound (plus slack for a loaded machine).
        await streams.done.timeout(
          RawSocketStreams.closeTimeout + const Duration(seconds: 2),
        );
        expect(
          stopwatch.elapsed,
          greaterThanOrEqualTo(
            RawSocketStreams.closeTimeout - const Duration(milliseconds: 5),
          ),
        );
        expect(
          _isOpen(raw),
          isFalse,
          reason: 'done arrived with the TCP socket still open',
        );
      }, timeout: const Timeout(Duration(minutes: 1)));

      test(
        'the end of the peer stream bounds the close while addStream is stalled, without close',
        () async {
          // HTTP/2 pipes its frames through addStream and calls close only when that
          // completes; with the upload stalled it never does.
          unawaited(streams.drain<void>());
          final StreamController<List<int>> source =
              StreamController<List<int>>();
          for (int i = 0; i < 256; i++) {
            source.add(_payload(256 << 10, i));
          }
          unawaited(source.close());
          final Future<void> added = streams.addStream(source.stream);
          await Future<void>.delayed(const Duration(milliseconds: 200));

          final Stopwatch stopwatch = Stopwatch()..start();
          await peer.close();
          await streams.done.timeout(
            RawSocketStreams.closeTimeout + const Duration(seconds: 2),
          );
          expect(
            stopwatch.elapsed,
            greaterThanOrEqualTo(
              RawSocketStreams.closeTimeout - const Duration(milliseconds: 5),
            ),
          );
          expect(
            _isOpen(raw),
            isFalse,
            reason: 'done arrived with the TCP socket still open',
          );
          await added.timeout(const Duration(seconds: 1));
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test(
        'cancelling the listener bounds the close while addStream is stalled, without close',
        () async {
          // HTTP/2 cancels its input on a protocol error (FrameReader, FlowControlWindow).
          final StreamSubscription<List<int>> subscription = streams.listen(
            (_) {},
          );
          final StreamController<List<int>> source =
              StreamController<List<int>>();
          for (int i = 0; i < 256; i++) {
            source.add(_payload(256 << 10, i));
          }
          unawaited(source.close());
          unawaited(streams.addStream(source.stream));
          await Future<void>.delayed(const Duration(milliseconds: 200));

          final Stopwatch stopwatch = Stopwatch()..start();
          await subscription.cancel();
          await streams.done.timeout(
            RawSocketStreams.closeTimeout + const Duration(seconds: 2),
          );
          expect(
            stopwatch.elapsed,
            greaterThanOrEqualTo(
              RawSocketStreams.closeTimeout - const Duration(milliseconds: 5),
            ),
          );
          expect(
            _isOpen(raw),
            isFalse,
            reason: 'done arrived with the TCP socket still open',
          );
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test('addError destroys the connection', () async {
        final Future<void> peerEnded = peerSeesEnd();
        streams.addError(StateError('no way to send an error'));
        await streams.done.timeout(const Duration(seconds: 5));
        await peerEnded.timeout(const Duration(seconds: 5));
        expect(() => streams.add(<int>[1]), throwsStateError);
      });

      test('add and close are refused while addStream runs', () async {
        unawaited(streams.drain<void>());
        final StreamController<List<int>> source =
            StreamController<List<int>>();
        final Future<void> added = streams.addStream(source.stream);
        expect(() => streams.add(<int>[1]), throwsStateError);
        expect(() => streams.close(), throwsStateError);
        expect(
          () => streams.addStream(const Stream<List<int>>.empty()),
          throwsStateError,
        );
        await source.close();
        await added;
        unawaited(streams.close());
        expect(
          () => streams.addStream(const Stream<List<int>>.empty()),
          throwsStateError,
        );
      });
    },
    skip: SelfSignedCertificate.unavailableReason,
  );
}

Future<bool> _isDone(RawSocketStreams streams) => streams.done
    .then((_) => true)
    .timeout(Duration.zero, onTimeout: () => false);

/// Whether [socket] was not closed yet: a closed socket has no remote port.
bool _isOpen(RawSocket socket) {
  try {
    socket.remotePort;
    return true;
  } on SocketException {
    return false;
  }
}

/// Run in a child VM. Arguments: the port of a TLS server and the path of its certificate. Opens
/// a RawSocketStreams on a TLS connection, destroys it, then closes it, prints `probe-destroyed`
/// and returns from main: the VM exits at once unless something (a timer) keeps it alive.
const String _destroyThenCloseProbe = r'''
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/raw_socket_streams.dart';

Future<void> main(List<String> args) async {
  final RawSocket raw = await RawSocket.connect(InternetAddress.loopbackIPv4, int.parse(args[0]));
  final RawSecureSocket secure = await RawSecureSocket.secure(
    raw,
    host: 'localhost',
    context: SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificatesBytes(File(args[1]).readAsBytesSync()),
  );
  final RawSocketStreams streams = RawSocketStreams(secure, underlying: raw);
  streams.listen((_) {}, onError: (Object _) {});
  streams.destroy();
  await streams.close();
  stdout.writeln('probe-destroyed');
}
''';
