// A client whose firebase_app_dart app is deleted closes itself, as the other
// clients of this repository do (they listen to FirebaseApp.onDeleteApp): it
// must not go on for an app that is gone, with the token provider that app
// still holds.

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_storage_dart/firebase_storage_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fakes.dart';

class _Token extends AuthTokenProvider {
  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async =>
      IdTokenResult('id-token');

  @override
  String? get uid => 'user';

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

void main() {
  test('deleting the app closes the client: a later request is refused as '
      'closed and nothing is sent', () async {
    final List<http.Request> requests = <http.Request>[];
    final FirebaseApp app = newApp()..authProvider = _Token();
    final FirebaseStorage storage = FirebaseStorage(
      app,
      httpClient: MockClient((http.Request request) async {
        requests.add(request);
        return http.Response('{"name":"o"}', 200);
      }),
    );
    addTearDown(storage.close);
    await storage.ref('o').getMetadata();
    expect(requests.single.headers['authorization'], 'Firebase id-token');

    await app.delete();
    // The delete event is delivered asynchronously.
    await Future<void>.delayed(Duration.zero);

    expect(
      storage.requester.isClosed,
      isTrue,
      reason: 'the client does not listen to onDeleteApp',
    );
    await expectLater(
      storage.ref('o').getMetadata(),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'This FirebaseStorage was closed.',
        ),
      ),
    );
    expect(requests, hasLength(1));
  });
}
