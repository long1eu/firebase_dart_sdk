// The error of the HTTP layer becomes the message of the UNAVAILABLE error of a REST call or a WebChannel stream.
// The requests carry the Auth and App Check tokens (WebChannel in the form body of the handshake, REST in headers),
// and the HTTP layer may quote what it could not send: `Headers.append` throws a TypeError that repeats the value in
// some browsers when a provider returns a token with a character that is not valid in a header.

import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/rest_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/web_channel.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:test/test.dart';

import 'fake_http_client.dart';

const String _database = 'projects/demo-test/databases/(default)';
const String _jwt =
    'eyJhbGciOiJSUzI1NiIsImtpZCI6IjEifQ.eyJzdWIiOiJhbGljZSIsImV4cCI6MX0.c2lnbmF0dXJlLXNpZ25hdHVyZS1zaWduYXR1cmU';
const String _debugToken = '3F2A9C1E-7B4D-4E8A-9C2F-1D5E6A7B8C9D';

/// What a browser may throw for a header value it refuses.
StateError _headerError() => StateError(
  "Failed to execute 'append' on 'Headers': Invalid value 'Bearer $_jwt' "
  '(x-firebase-appcheck: $_debugToken)',
);

void main() {
  test('RestClient: the tokens in a request error are not passed on', () async {
    final FakeHttpClient http = FakeHttpClient();
    final RestClient client = RestClient(http, 'http://example.com');
    final Future<List<Object?>> response = client.invoke(
      'RunQuery',
      <String, Object?>{'parent': '$_database/documents/coll'},
      <String, String>{'Authorization': 'Bearer $_jwt'},
    );
    (await http.next()).fail(_headerError());

    await expectLater(
      response,
      throwsA(
        isA<GrpcError>()
            .having((GrpcError e) => e.code, 'code', StatusCode.unavailable)
            .having(
              (GrpcError e) => e.message,
              'message',
              'Request failed with error: Bad state: Failed to execute '
                  "'append' on 'Headers': Invalid value 'Bearer <redacted>' "
                  '(x-firebase-appcheck: <redacted>)',
            ),
      ),
    );
  });

  test('RestClient: an ordinary request error keeps its text', () async {
    final FakeHttpClient http = FakeHttpClient();
    final RestClient client = RestClient(http, 'http://example.com');
    final Future<List<Object?>> response = client.invoke(
      'RunQuery',
      <String, Object?>{'parent': '$_database/documents/coll'},
      const <String, String>{},
    );
    (await http.next()).fail(StateError('TypeError: Failed to fetch'));

    await expectLater(
      response,
      throwsA(
        isA<GrpcError>().having(
          (GrpcError e) => e.message,
          'message',
          'Request failed with error: Bad state: TypeError: Failed to fetch',
        ),
      ),
    );
  });

  test(
    'WebChannelStream: the tokens in a request error are not passed on',
    () async {
      final FakeHttpClient http = FakeHttpClient();
      final WebChannelStream stream = WebChannelStream(
        http,
        'http://127.0.0.1:8080/google.firestore.v1.Firestore/Listen/channel',
        _database,
        <String, String>{'Authorization': 'Bearer $_jwt'},
        random: Random(1),
      );
      final List<Object> errors = <Object>[];
      final Completer<void> done = Completer<void>();
      stream.messages.listen(
        (_) {},
        onError: errors.add,
        onDone: done.complete,
      );
      stream.send('{"database":"$_database"}');
      final FakeRequest handshake = await http.next();
      // The request does carry the token: in the form body, not the URL.
      expect(handshake.body, contains(Uri.encodeQueryComponent(_jwt)));
      expect(handshake.url.toString(), isNot(contains('eyJ')));
      handshake.fail(_headerError());
      await done.future;

      final GrpcError error = errors.single as GrpcError;
      expect(error.code, StatusCode.unavailable);
      expect(
        error.message,
        'The stream request failed: Bad state: Failed to execute '
        "'append' on 'Headers': Invalid value 'Bearer <redacted>' "
        '(x-firebase-appcheck: <redacted>)',
      );
    },
  );
}
