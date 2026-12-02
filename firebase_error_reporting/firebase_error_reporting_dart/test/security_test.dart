import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/src/transport.dart'
    show BuiltInTransport;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const String _key = 'AIzaVerySecretKey123';
const String _token = 'ya29.very-secret-token';

void main() {
  test(
    'the API key never reaches a diagnostic, even when the client error quotes the URL',
    () {
      fakeAsync((FakeAsync async) {
        final List<String> logs = <String>[];
        final http.Client client = MockClient((http.Request request) async {
          throw http.ClientException(
            'could not reach ${request.url}',
            request.url,
          );
        });
        final ErrorReporter reporter = ErrorReporter.test(
          newApp(),
          service: 's',
          transport: ErrorReportingTransport.directWithApiKey(_key),
          httpClient: client,
          onDiagnostic: (ReporterDiagnostic d) => logs.add(d.message),
        );
        reporter.recordError(StateError('x'), appStack);
        async.elapse(const Duration(minutes: 10));
        expect(logs, isNotEmpty);
        for (final String line in logs) {
          expect(line, isNot(contains(_key)));
        }
      });
    },
  );

  test('an access token never reaches a diagnostic', () {
    fakeAsync((FakeAsync async) {
      final List<String> logs = <String>[];
      final Server server = Server(<int>[403])
        ..responseBody = '{"error":"denied"}';
      final ErrorReporter reporter = ErrorReporter.test(
        newApp(),
        service: 's',
        transport: ErrorReportingTransport.directWithCredentials(
          FakeAuth(<String>[_token]),
        ),
        httpClient: server.client,
        onDiagnostic: (ReporterDiagnostic d) => logs.add(d.message),
      );
      reporter.recordError(StateError('x'), appStack);
      async.elapse(const Duration(seconds: 3));
      expect(server.requests.single.headers['authorization'], 'Bearer $_token');
      expect(logs.join('\n'), isNot(contains(_token)));
    });
  });

  test(
    'the relay refuses clear text, so tokens and events never leave unencrypted',
    () {
      expect(
        () => ErrorReportingTransport.relay(
          Uri.parse('http://errors.example.com/collect'),
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'the user is sent only after setUser, never taken from the signed-in user',
    () {
      fakeAsync((FakeAsync async) {
        final Server server = Server();
        final app = newApp()..authProvider = FakeAuth(<String>['id-token']);
        final ErrorReporter reporter = ErrorReporter.test(
          app,
          service: 's',
          transport: ErrorReportingTransport.relay(
            Uri.parse('https://example.com/errors'),
          ),
          httpClient: server.client,
          onDiagnostic: (_) {},
        );
        reporter.recordError(StateError('x'), appStack);
        async.elapse(const Duration(seconds: 3));
        final Map<String, Object?> context =
            server.requests.single.body['context']! as Map<String, Object?>;
        expect(context.containsKey('user'), isFalse);
      });
    },
  );

  test(
    "the app identity goes with the app's own key only, and is not shown",
    () async {
      final FirebaseApp app = FirebaseApp.withOptions(
        const FirebaseOptions(
          apiKey: 'app-key',
          appId: '1:123:dart:abc',
          projectId: 'demo-test',
          iosBundleId: 'a.b',
        ),
        name: 'error-reporting-identity',
      );
      addTearDown(app.delete);
      Future<(Received, SendResult)> send(
        ErrorReportingTransport transport,
      ) async {
        final Server server = Server(<int>[403])
          ..responseBody = 'Requests from A.B (a.b) are blocked.';
        final SendResult result = await (transport as BuiltInTransport)
            .sendBody(server.client, app, <String, Object?>{});
        return (server.requests.single, result);
      }

      final (Received own, SendResult refused) = await send(
        ErrorReportingTransport.directWithApiKey('app-key'),
      );
      expect(own.headers['X-Ios-Bundle-Identifier'], 'a.b');
      expect((refused as Dropped).body.toLowerCase(), isNot(contains('a.b')));
      for (final ErrorReportingTransport other in <ErrorReportingTransport>[
        ErrorReportingTransport.directWithApiKey('other-key'),
        ErrorReportingTransport.directWithCredentials(
          FakeAuth(<String?>['token-0123456789']),
        ),
        ErrorReportingTransport.relay(Uri.parse('https://relay.example.com/')),
      ]) {
        expect(
          (await send(other)).$1.headers,
          isNot(contains('X-Ios-Bundle-Identifier')),
        );
      }
    },
    testOn: 'vm',
  );
}
