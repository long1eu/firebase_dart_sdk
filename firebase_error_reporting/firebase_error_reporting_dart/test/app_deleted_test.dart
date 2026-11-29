// The relay transport reads the token providers of the app on every send. An
// app that was deleted is gone: nothing is posted for it with the tokens of
// the providers it still holds.

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/src/transport.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const Map<String, Object?> _body = <String, Object?>{
  'eventTime': '2026-11-28T10:00:00.000Z',
  'serviceContext': <String, Object?>{'service': 'svc'},
  'message': 'StateError: x',
};

void main() {
  test(
    'a send for a deleted app posts no ID token and no App Check token',
    () async {
      final FirebaseApp app = newApp()
        ..appCheckProvider = FakeAppCheck(
          const AppCheckTokenResult('app-check-token'),
        )
        ..authProvider = FakeAuth(<String>['id-token', 'id-token']);
      final Server server = Server();
      final ErrorReportingTransport relay = ErrorReportingTransport.relay(
        Uri.parse('https://example.com/errors'),
      );
      await relay.sendBody(server.client, app, _body);
      expect(
        server.requests.single.headers['authorization'],
        'Bearer id-token',
      );

      await app.delete();
      await Future<void>.delayed(Duration.zero);
      final SendResult result = await relay.sendBody(server.client, app, _body);

      expect(
        server.requests.skip(1).map((Received r) => r.headers.keys),
        everyElement(
          allOf(
            isNot(contains('authorization')),
            isNot(contains('x-firebase-appcheck')),
          ),
        ),
        reason: 'the tokens of the deleted app were posted',
      );
      expect(result, isNot(isA<Delivered>()));
    },
  );
}
