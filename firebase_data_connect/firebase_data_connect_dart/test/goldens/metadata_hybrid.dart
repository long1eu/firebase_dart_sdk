// The VM side of metadata_test.dart, spawned with `spawnHybridUri` so that the test itself stays
// free of dart:io and package:grpc and runs in a browser too.
//
// The message picks the job:
// - 'golden': sends the text of test/goldens/metadata.json, then closes.
// - 'grpc': serves ConnectorService over plaintext gRPC on 127.0.0.1, sends
//   `{'port': <port>, 'grpcVersion': <version>}`, then `{'path': ..., 'metadata': {...}}` for every
//   call, answering each with empty data.
import 'dart:io';
import 'dart:isolate';

import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:grpc/grpc.dart';

/// The entry point `spawnHybridUri` calls; [channel] is a `StreamChannel<Object?>`.
Future<void> hybridMain(dynamic channel, Object? message) async {
  final void Function(Object? event) send = channel.sink.add;
  switch (message) {
    case 'golden':
      final Uri? library = await Isolate.resolvePackageUri(
        Uri.parse(
          'package:firebase_data_connect_dart/firebase_data_connect_dart.dart',
        ),
      );
      final File golden = File.fromUri(
        library!.resolve('../test/goldens/metadata.json'),
      );
      send(await golden.readAsString());
      await channel.sink.close();
    case 'grpc':
      final Server server = Server.create(
        services: <Service>[_ConnectorService(send)],
      );
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      send(<String, Object?>{'port': server.port, 'grpcVersion': grpcVersion});
    default:
      throw ArgumentError.value(message, 'message', 'unknown job');
  }
}

/// `google.firebase.dataconnect.v1.ConnectorService` with both methods reporting their metadata.
final class _ConnectorService extends Service {
  _ConnectorService(this._send) {
    $addMethod(
      ServiceMethod<List<int>, List<int>>(
        'ExecuteQuery',
        (ServiceCall call, Future<List<int>> request) => _answer(
          call,
          request,
          pb.ExecuteQueryResponse(data: pb.Struct()).writeToBuffer(),
        ),
        false,
        false,
        _bytes,
        _bytes,
      ),
    );
    $addMethod(
      ServiceMethod<List<int>, List<int>>(
        'ExecuteMutation',
        (ServiceCall call, Future<List<int>> request) => _answer(
          call,
          request,
          pb.ExecuteMutationResponse(data: pb.Struct()).writeToBuffer(),
        ),
        false,
        false,
        _bytes,
        _bytes,
      ),
    );
  }

  final void Function(Object? event) _send;

  @override
  String get $name => 'google.firebase.dataconnect.v1.ConnectorService';

  Future<List<int>> _answer(
    ServiceCall call,
    Future<List<int>> request,
    List<int> response,
  ) async {
    await request;
    final Map<String, String> metadata =
        call.clientMetadata ?? <String, String>{};
    _send(<String, Object?>{
      'path': metadata[':path'],
      // Name and value pairs, so that the order survives the trip to the test.
      'metadata': <List<String>>[
        for (final MapEntry<String, String> entry in metadata.entries)
          <String>[entry.key, entry.value],
      ],
    });
    return response;
  }
}

List<int> _bytes(List<int> bytes) => bytes;
