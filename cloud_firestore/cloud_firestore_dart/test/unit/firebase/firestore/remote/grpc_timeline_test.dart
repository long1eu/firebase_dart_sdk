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

// With package:grpc's isTimelineLoggingEnabled set, the stock channel records the metadata (the
// Auth and App Check tokens), the requests and the responses of each call on the Dart timeline.
// Firestore's channel must record none of them. Modelled on the timeline test of the Data Connect
// transport (firebase_core/_firebase_transport_grpc_dart/test/channel_test.dart).

@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../../../util/find_up.dart';

void main() {
  test(
    'with isTimelineLoggingEnabled, no timeline event of a Firestore call records its tokens, '
    'requests or responses; the stock channel records all three (control)',
    () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'firestore_grpc_timeline_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final File probe = File('${temp.path}/probe.dart')
        ..writeAsStringSync(_timelineProbe);
      final String timeline = '${temp.path}/timeline.json';
      final String packages = findUp('.dart_tool/package_config.json').path;
      const List<String> controlMarkers = <String>[
        'FAKE-TIMELINE-CONTROL-METADATA',
        'FAKE-TIMELINE-CONTROL-REQUEST',
        'FAKE-TIMELINE-CONTROL-RESPONSE',
      ];
      const List<String> secretMarkers = <String>[
        'FAKE-TIMELINE-AUTH-MARKER',
        'FAKE-TIMELINE-APPCHECK-MARKER',
        'FAKE-TIMELINE-REQUEST-MARKER',
        'FAKE-TIMELINE-RESPONSE-MARKER',
      ];

      final ProcessResult result =
          await Process.run(Platform.resolvedExecutable, <String>[
            '--packages=$packages',
            '--timeline_streams=Dart',
            '--timeline_recorder=file:$timeline',
            probe.path,
            ...controlMarkers,
            ...secretMarkers,
          ]).timeout(const Duration(minutes: 2));

      expect(
        result.exitCode,
        0,
        reason: 'probe failed:\n${result.stdout}\n${result.stderr}',
      );
      expect(
        result.stdout,
        contains('probe-ok'),
        reason: 'probe output:\n${result.stdout}\n${result.stderr}',
      );
      final String events = File(timeline).readAsStringSync();
      for (final String marker in controlMarkers) {
        expect(
          events,
          contains(marker),
          reason:
              'control: the stock channel records its metadata, requests and responses; without '
              '$marker this test cannot see a token or a message on the timeline',
        );
      }
      for (final String marker in secretMarkers) {
        expect(events, isNot(contains(marker)));
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

/// Run in a child VM with the timeline recorded to a file. Arguments: the control metadata,
/// request and response markers, then the Auth token, the App Check token, the request marker and
/// the response marker (all fake).
///
/// Serves `google.firestore.v1.Firestore/RunQuery`, answering a request whose parent is a request
/// marker with a document named after the matching response marker. Makes one call through a
/// stock `ClientChannel` with the control markers, then one through Firestore's `GrpcTransport` on
/// `createGrpcChannel`, whose tokens come from Firestore's own providers. Prints `probe-ok` when
/// both answered and the server received both tokens.
const String _timelineProbe = r'''
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/auth/app_check_token_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/credentials_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/firestore_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/grpc_channel.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/grpc_transport.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:firebase_app_dart/internal.dart';
import 'package:grpc/grpc.dart' hide ResponseStream;

class FakeCredentials implements CredentialsProvider {
  FakeCredentials(this._token);

  final String _token;

  @override
  Future<String?> get token async => _token;

  @override
  void invalidateToken() {}

  @override
  Stream<User> get onChange => Stream<User>.value(User('alice'));
}

class FakeAppCheck implements AppCheckTokenProvider {
  FakeAppCheck(this._token);

  final String _token;

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async =>
      AppCheckTokenResult(_token);

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

class FirestoreService extends Service {
  FirestoreService(this.responses) {
    $addMethod(ServiceMethod<proto.RunQueryRequest, proto.RunQueryResponse>(
      'RunQuery',
      _runQuery,
      false,
      true,
      proto.RunQueryRequest.fromBuffer,
      (proto.RunQueryResponse value) => value.writeToBuffer(),
    ));
  }

  /// The response marker of each request marker.
  final Map<String, String> responses;

  /// The metadata of each call, in order.
  final List<Map<String, String>> metadata = <Map<String, String>>[];

  @override
  String get $name => 'google.firestore.v1.Firestore';

  Stream<proto.RunQueryResponse> _runQuery(
    ServiceCall call,
    Future<proto.RunQueryRequest> request,
  ) async* {
    metadata.add(Map<String, String>.of(call.clientMetadata ?? <String, String>{}));
    final proto.RunQueryRequest value = await request;
    yield proto.RunQueryResponse(
      document: proto.Document(name: responses[value.parent] ?? 'unknown'),
    );
  }
}

Future<void> main(List<String> args) async {
  final String controlMetadata = args[0];
  final String controlRequest = args[1];
  final String controlResponse = args[2];
  final String authToken = args[3];
  final String appCheckToken = args[4];
  final String request = args[5];
  final String response = args[6];

  isTimelineLoggingEnabled = true;
  final FirestoreService service = FirestoreService(<String, String>{
    controlRequest: controlResponse,
    request: response,
  });
  final Server server = Server.create(services: <Service>[service]);
  await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
  final int port = server.port!;

  final ClientChannel control = ClientChannel(
    '127.0.0.1',
    port: port,
    options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
  );
  final List<proto.RunQueryResponse> controlResponses = await Client(control)
      .$createStreamingCall(
        ClientMethod<proto.RunQueryRequest, proto.RunQueryResponse>(
          FirestoreRpc.runQuery.path,
          (proto.RunQueryRequest value) => value.writeToBuffer(),
          proto.RunQueryResponse.fromBuffer,
        ),
        Stream<proto.RunQueryRequest>.value(proto.RunQueryRequest(parent: controlRequest)),
        options: CallOptions(metadata: <String, String>{'x-control': controlMetadata}),
      )
      .toList();
  await control.shutdown();

  final GrpcTransport transport = GrpcTransport(
    createGrpcChannel(host: '127.0.0.1', port: port, sslEnabled: false),
    ChannelOptionsProvider(
      databaseId: DatabaseId.forProject('timeline-probe'),
      credentialsProvider: FakeCredentials(authToken),
      appCheckProvider: FirebaseAppCheckTokenProvider(FakeAppCheck(appCheckToken)),
    ),
  );
  final List<proto.RunQueryResponse> responses = await transport
      .startCall(
        FirestoreRpc.runQuery,
        Stream<proto.RunQueryRequest>.value(proto.RunQueryRequest(parent: request)),
      )
      .toList();
  await transport.shutdown();
  await server.shutdown();

  final Map<String, String> received = service.metadata.last;
  final bool ok = controlResponses.length == 1 &&
      controlResponses.single.document.name == controlResponse &&
      responses.length == 1 &&
      responses.single.document.name == response &&
      received['authorization'] == 'Bearer $authToken' &&
      received['x-firebase-appcheck'] == appCheckToken;
  stdout.writeln(ok ? 'probe-ok' : 'probe-failed: $controlResponses $responses $received');
}
''';
