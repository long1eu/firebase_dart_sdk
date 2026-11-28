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

// The :authority of an IPv6 host and the timeout of the TLS handshake of KeepAliveTransportConnector
// (Data Connect review G-N1 and G-N2, which named Firestore's copy too).

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:test/test.dart';

KeepAliveTransportConnector _connector(
  String host,
  int port, {
  ChannelCredentials credentials = const ChannelCredentials.insecure(),
  Duration? connectTimeout,
}) {
  return KeepAliveTransportConnector(
    host: host,
    port: port,
    credentials: credentials,
    pingInterval: const Duration(seconds: 30),
    pingTimeout: const Duration(seconds: 20),
    connectTimeout: connectTimeout,
  );
}

void main() {
  group('authority', () {
    test('an IPv6 literal is put in brackets', () {
      expect(_connector('::1', 8080).authority, '[::1]:8080');
      expect(_connector('2001:db8::7', 9399).authority, '[2001:db8::7]:9399');
    });

    test('port 443 is left out, also for an IPv6 literal', () {
      expect(_connector('::1', 443).authority, '[::1]');
      expect(
        _connector('firestore.googleapis.com', 443).authority,
        'firestore.googleapis.com',
      );
    });

    test('a host name, an IPv4 address and a bracketed host are kept', () {
      expect(_connector('localhost', 8080).authority, 'localhost:8080');
      expect(_connector('127.0.0.1', 8080).authority, '127.0.0.1:8080');
      expect(_connector('[::1]', 8080).authority, '[::1]:8080');
    });

    test('the authority of the credentials wins', () {
      expect(
        _connector(
          '::1',
          8080,
          credentials: const ChannelCredentials.insecure(
            authority: 'example.test',
          ),
        ).authority,
        'example.test',
      );
    });
  });

  group('TLS handshake', () {
    test(
      'a server that accepts the connection and never answers the handshake fails the attempt '
      'after the connect timeout',
      () async {
        final ServerSocket server = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final List<Socket> accepted = <Socket>[];
        server.listen((Socket socket) {
          accepted.add(socket);
          socket.listen((_) {}, onError: (Object _) {});
        });
        addTearDown(() async {
          for (final Socket socket in accepted) {
            socket.destroy();
          }
          await server.close();
        });
        const Duration connectTimeout = Duration(milliseconds: 300);
        final KeepAliveTransportConnector connector = _connector(
          '127.0.0.1',
          server.port,
          credentials: const ChannelCredentials.secure(),
          connectTimeout: connectTimeout,
        );

        final Stopwatch stopwatch = Stopwatch()..start();
        await expectLater(
          connector.connect().timeout(const Duration(seconds: 10)),
          throwsA(
            isA<SocketException>().having(
              (SocketException e) => e.message,
              'message',
              contains('TLS handshake'),
            ),
          ),
        );
        expect(stopwatch.elapsed, greaterThanOrEqualTo(connectTimeout));
        expect(accepted, hasLength(1));

        // The abandoned handshake fails once the peer closes the connection; that failure must
        // not escape as an uncaught error (which would fail this test).
        accepted.single.destroy();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      },
    );
  });
}
