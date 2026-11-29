// The first browser test (see the `x-goog-api-client` row of docs/data_connect_parity.md): a REST call from
// Chrome that carries every header of the request passes the CORS preflight of the emulator, which handles CORS as the service does
// (PROBE, REST). Only headers the JS SDK also sends may be on the request: one more can fail the
// preflight. If this test fails, the web emulator leg is recorded as unsupported and removed, and
// the unit browser leg stays.
//
// The request goes through the real REST transport with a recording HTTP client, so the test knows
// which headers the browser was asked to send; a response means the preflight let all of them
// through. Needs the emulator address of test/browser/emulator_host.txt (written by
// tool/test_browser_data_connect.sh) and skips without it. The `emulator` tag puts it in the
// script's second run, which fails on any skip, so a missing address cannot pass unnoticed.
@TestOn('browser')
@Tags(<String>['browser', 'emulator'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'emulator_host.dart';

/// What the transport asked the browser to send, one entry per request.
final class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._inner);

  final http.Client _inner;
  final List<({String method, Uri url, Map<String, String> headers})> requests =
      <({String method, Uri url, Map<String, String> headers})>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add((
      method: request.method,
      url: request.url,
      headers: <String, String>{
        for (final MapEntry<String, String> entry in request.headers.entries)
          entry.key.toLowerCase(): entry.value,
      },
    ));
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

final class _Auth extends AuthTokenProvider {
  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async =>
      GetTokenResult(_token);

  @override
  String? get uid => 'cors-user';

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();

  /// An unsigned token with a user id (the emulator checks no signature).
  static final String _token = () {
    String part(Map<String, Object?> json) =>
        base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
    return '${part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.'
        '${part(<String, Object?>{'sub': 'cors-user', 'user_id': 'cors-user'})}.';
  }();
}

final class _AppCheck extends AppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async =>
      const AppCheckTokenResult('FAKE-APPCHECK-TOKEN-FOR-CORS-TEST');

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

Future<void> main() async {
  await loadEmulatorHost();

  test(
    'a call with every header of the request passes the preflight',
    () async {
      final FirebaseApp app = FirebaseApp.withOptions(
        const FirebaseOptions(
          apiKey: 'fake-api-key',
          appId: '1:1234567890:web:corstest',
          projectId: 'demo-test',
        ),
        name: 'cors-test',
      );
      app
        ..authProvider = _Auth()
        ..appCheckProvider = _AppCheck();
      final _RecordingClient client = _RecordingClient(http.Client());
      final Uri emulator = Uri.parse('http://${emulatorHost!}');
      final DataConnect dataConnect = DataConnect.emulator(
        app,
        connector: const ConnectorConfig(
          location: 'us-central1',
          serviceId: 'test-service',
          connector: 'test-connector',
        ),
        host: emulator.host,
        port: emulator.port,
        callerSdkType: CallerSdkType.generated,
        httpClient: client,
      );
      addTearDown(() async {
        await dataConnect.close();
        client.close();
        await app.delete();
      });

      // The emulator answers a request that passed its preflight; one the browser blocked would
      // fail here with `unavailable` (the transport reports a network failure that way).
      final Map<String, Object?> data = await dataConnect.executeQuery(
        'ListItems',
      );

      expect(data, contains('items'));
      expect(client.requests, hasLength(1));
      final ({String method, Uri url, Map<String, String> headers}) sent =
          client.requests.single;
      expect(sent.method, 'POST');
      expect(
        sent.headers.keys,
        containsAll(<String>[
          'content-type',
          'x-goog-api-client',
          'x-client-version',
          'x-firebase-gmpid',
          'x-firebase-auth-token',
          'x-firebase-appcheck',
        ]),
        reason:
            'the request carried every header of 5.5 rule 3, so the preflight had to allow each',
      );
      expect(sent.headers['content-type'], startsWith('application/json'));
      expect(sent.headers['x-goog-api-client'], contains('dart/gen'));
      expect(sent.url.queryParameters.keys, <String>['key']);
    },
    skip: emulatorSkipReason,
  );
}
