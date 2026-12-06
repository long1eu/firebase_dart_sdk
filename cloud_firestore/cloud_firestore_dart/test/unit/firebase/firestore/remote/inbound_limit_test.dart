// Copyright 2026 Google LLC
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

// The channel of createGrpcChannel refuses a response message longer than its maxInboundMessageBytes: the call ends
// with RESOURCE_EXHAUSTED, the messages before it are delivered, and the channel serves the next call.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart'
    show InboundLimitExceeded;
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/grpc_channel.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart' show ClientChannelBase;
import 'package:test/test.dart';

/// Answers a request of message lengths with one message of each length, in order.
class _SizesService extends Service {
  _SizesService() {
    $addMethod(
      ServiceMethod<List<int>, Uint8List>(
        'Read',
        _read,
        false,
        true,
        (List<int> bytes) => bytes,
        (Uint8List value) => value,
      ),
    );
  }

  Stream<Uint8List> _read(ServiceCall call, Future<List<int>> request) async* {
    final ByteData sizes = ByteData.sublistView(
      Uint8List.fromList(await request),
    );
    for (int offset = 0; offset < sizes.lengthInBytes; offset += 4) {
      final int size = sizes.getUint32(offset);
      yield Uint8List(size)..fillRange(0, size, 7);
    }
  }

  @override
  String get $name => 'test.Sizes';
}

final ClientMethod<List<int>, Uint8List> _read =
    ClientMethod<List<int>, Uint8List>(
      '/test.Sizes/Read',
      (List<int> value) => value,
      Uint8List.fromList,
    );

/// The request for one message of each of [sizes].
List<int> _request(List<int> sizes) {
  final ByteData data = ByteData(sizes.length * 4);
  for (int i = 0; i < sizes.length; i++) {
    data.setUint32(i * 4, sizes[i]);
  }
  return data.buffer.asUint8List();
}

void main() {
  const int limit = 1000;
  const Duration promptly = Duration(seconds: 10);

  late Server server;

  setUp(() async {
    server = Server.create(services: <Service>[_SizesService()]);
    await server.serve(address: '127.0.0.1', port: 0);
  });

  tearDown(() => server.shutdown());

  ClientChannelBase channel({int? maxInboundMessageBytes}) {
    final ClientChannelBase channel = maxInboundMessageBytes == null
        ? createGrpcChannel(
            host: '127.0.0.1',
            port: server.port!,
            sslEnabled: false,
          )
        : createGrpcChannel(
            host: '127.0.0.1',
            port: server.port!,
            sslEnabled: false,
            maxInboundMessageBytes: maxInboundMessageBytes,
          );
    addTearDown(channel.terminate);
    return channel;
  }

  Future<List<Object>> read(ClientChannelBase channel, List<int> sizes) {
    final List<Object> events = <Object>[];
    return Client(channel)
        .$createStreamingCall(_read, Stream<List<int>>.value(_request(sizes)))
        .handleError(events.add)
        .forEach((Uint8List message) => events.add(message.length))
        .timeout(promptly)
        .then((_) => events);
  }

  Matcher refusal(int announced) => isA<GrpcError>()
      .having((GrpcError e) => e.code, 'code', StatusCode.resourceExhausted)
      .having(
        (GrpcError e) => e.rawResponse,
        'rawResponse',
        InboundLimitExceeded(limit: limit, announced: announced),
      );

  test('the default is the 17 MiB of the Android and JS SDKs', () {
    expect(defaultMaxInboundMessageBytes, 17 * 1024 * 1024);
  });

  test('messages up to the limit are delivered', () async {
    final List<Object> events = await read(
      channel(maxInboundMessageBytes: limit),
      <int>[0, 10, limit],
    );

    expect(events, <Object>[0, 10, limit]);
  });

  test(
    'a message over the limit ends the call with RESOURCE_EXHAUSTED after the ones before it',
    () async {
      final List<Object> events = await read(
        channel(maxInboundMessageBytes: limit),
        <int>[10, limit + 1, 10],
      );

      expect(events, hasLength(2));
      expect(events.first, 10);
      expect(events.last, refusal(limit + 1));
    },
  );

  test('a message far over the limit is refused the same way', () async {
    final List<Object> events = await read(
      channel(maxInboundMessageBytes: limit),
      <int>[1024 * 1024],
    );

    expect(events, <Matcher>[refusal(1024 * 1024)]);
  });

  test('the channel serves the next call after a refusal', () async {
    final ClientChannelBase limited = channel(maxInboundMessageBytes: limit);
    expect(await read(limited, <int>[limit + 1]), <Matcher>[
      refusal(limit + 1),
    ]);

    expect(await read(limited, <int>[limit]), <Object>[limit]);
  });

  test(
    'the default channel receives a message of a 16 MiB document with its envelope',
    () async {
      const int size = 16 * 1024 * 1024 + 1024;
      expect(await read(channel(), <int>[size]), <Object>[size]);
    },
  );

  test('the default channel refuses a message over 17 MiB', () async {
    const int size = 17 * 1024 * 1024 + 1;
    final List<Object> events = await read(channel(), <int>[size]);

    expect(events, hasLength(1));
    expect(
      events.single,
      isA<GrpcError>()
          .having((GrpcError e) => e.code, 'code', StatusCode.resourceExhausted)
          .having(
            (GrpcError e) => e.rawResponse,
            'rawResponse',
            const InboundLimitExceeded(
              limit: defaultMaxInboundMessageBytes,
              announced: size,
            ),
          ),
    );
  });
}
