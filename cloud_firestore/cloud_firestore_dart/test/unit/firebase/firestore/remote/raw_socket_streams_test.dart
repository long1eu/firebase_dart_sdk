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

  group('RawSocketStreams', () {
    late ServerSocket plain;
    late Completer<Socket> accepted;

    setUp(() async {
      plain = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      accepted = Completer<Socket>();
      plain.listen(accepted.complete);
    });

    tearDown(() async {
      if (accepted.isCompleted) {
        (await accepted.future).destroy();
      }
      await plain.close();
    });

    test(
      'close sends what is pending, then the peer sees the end of the stream',
      () async {
        final RawSocket raw = await RawSocket.connect(
          InternetAddress.loopbackIPv4,
          plain.port,
        );
        final RawSocketStreams streams = RawSocketStreams(raw);
        final Socket peer = await accepted.future;
        final Future<List<int>> received = peer.fold<List<int>>(
          <int>[],
          (List<int> all, List<int> chunk) => all..addAll(chunk),
        );

        // HTTP/2 always listens; the end of the peer's stream is only seen by a listener.
        final Future<void> drained = streams.drain<void>();
        final List<int> data = _payload(8 << 20, 5);
        await streams.addStream(Stream<List<int>>.value(data));
        unawaited(streams.close());

        expect(await received.timeout(const Duration(seconds: 20)), data);
        // Reading side: the peer closes too, so both sides are done.
        await peer.close();
        await drained.timeout(const Duration(seconds: 5));
        await streams.done.timeout(const Duration(seconds: 5));
      },
    );

    test('reads what the peer sends, and ends when the peer closes', () async {
      final RawSocket raw = await RawSocket.connect(
        InternetAddress.loopbackIPv4,
        plain.port,
      );
      final RawSocketStreams streams = RawSocketStreams(raw);
      final Socket peer = await accepted.future;
      final Future<List<int>> received = streams.fold<List<int>>(
        <int>[],
        (List<int> all, List<int> chunk) => all..addAll(chunk),
      );

      final List<int> data = _payload(3 << 20, 6);
      peer.add(data);
      await peer.close();

      expect(await received.timeout(const Duration(seconds: 20)), data);
    });

    test(
      'destroy closes the connection and completes done; add then throws',
      () async {
        final RawSocket raw = await RawSocket.connect(
          InternetAddress.loopbackIPv4,
          plain.port,
        );
        final RawSocketStreams streams = RawSocketStreams(raw);
        final Socket peer = await accepted.future;
        final Future<void> peerDone = peer.drain<void>();

        streams.destroy();

        await streams.done.timeout(const Duration(seconds: 5));
        await peerDone.timeout(const Duration(seconds: 5));
        expect(() => streams.add(<int>[1]), throwsStateError);
      },
    );
  });
}
