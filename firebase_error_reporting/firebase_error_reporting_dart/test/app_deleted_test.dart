// A reporter whose firebase_app_dart app is deleted closes itself, as the
// other clients of this repository do (they listen to
// FirebaseApp.onDeleteApp): the relay transport reads the token providers of
// the app on every send, and nothing is posted for an app that is gone with
// the tokens of the providers it still holds.

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  test('deleting the app closes the reporter: an error recorded afterwards '
      'is not sent', () async {
    final FirebaseApp app = newApp()
      ..appCheckProvider = FakeAppCheck(
        const AppCheckTokenResult('app-check-token'),
      )
      ..authProvider = FakeAuth(<String>['id-token', 'id-token'], user: 'u1');
    final Server server = Server();
    final ErrorReporter reporter = ErrorReporter(
      app,
      service: 'notes',
      transport: ErrorReportingTransport.relay(
        Uri.parse('https://example.com/errors'),
      ),
      httpClient: server.client,
      onDiagnostic: (ReporterDiagnostic diagnostic) {},
    );
    addTearDown(reporter.close);
    await reporter.recordError(StateError('before'), appStack);
    await reporter.flush();
    expect(server.requests.single.headers['authorization'], 'Bearer id-token');

    await app.delete();
    // The delete event is delivered asynchronously.
    await Future<void>.delayed(Duration.zero);
    await reporter.recordError(StateError('after'), appStack);
    await reporter.flush();

    expect(
      server.requests,
      hasLength(1),
      reason: 'the reporter does not listen to onDeleteApp',
    );
  });

  test('a reporter made on an app deleted already is closed: nothing is '
      'sent', () async {
    final FirebaseApp app = newApp()
      ..authProvider = FakeAuth(<String>['id-token', 'id-token'], user: 'u1');
    await app.delete();
    final Server server = Server();
    final ErrorReporter reporter = ErrorReporter(
      app,
      service: 'notes',
      transport: ErrorReportingTransport.relay(
        Uri.parse('https://example.com/errors'),
      ),
      httpClient: server.client,
      onDiagnostic: (ReporterDiagnostic diagnostic) {},
    );
    addTearDown(reporter.close);
    await reporter.recordError(StateError('after'), appStack);
    await reporter.flush();
    await Future<void>.delayed(Duration.zero);
    await reporter.recordError(StateError('later'), appStack);
    await reporter.flush();

    expect(server.requests, isEmpty, reason: 'the reporter is not closed');
  });
}
