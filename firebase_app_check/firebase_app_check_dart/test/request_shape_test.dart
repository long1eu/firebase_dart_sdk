// App Check specification v3, 5.4.1 and 5.11: the exact request of the debug exchange.
import 'dart:convert';

import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _expectedPath =
    '/v1/projects/$fakeProjectId/apps/$fakeAppId:exchangeDebugToken';

/// A debug rig without a store whose client answers with [steps]; torn down after the test.
AppCheckRig _rig(
  List<ScriptStep> steps, {
  String debugToken = fakeDebugToken,
  Uri? serverOrigin,
}) {
  final AppCheckRig rig = AppCheckRig.debug(
    script: steps,
    useStore: false,
    debugToken: debugToken,
    serverOrigin: serverOrigin,
  );
  addTearDown(rig.tearDown);
  return rig;
}

List<int> _bodyBytesOf(http.BaseRequest request) {
  expect(request, isA<http.Request>());
  return (request as http.Request).bodyBytes;
}

void main() {
  group('URL', () {
    test(
      'the default origin, the path with unencoded colons, and no query',
      () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
        ]);

        await rig.appCheck.getToken();

        final Uri url = rig.client.requests.single.url;
        expect(
          url.toString(),
          'https://firebaseappcheck.googleapis.com$_expectedPath',
        );
        expect(url.toString(), isNot(contains('%3A')));
        expect(url.hasQuery, isFalse);
        expect(url.hasFragment, isFalse);
        expect(url.toString(), isNot(contains(fakeApiKey)));
        expect(url.toString(), isNot(contains(fakeDebugToken)));
      },
    );

    test('a loopback serverOrigin replaces the default origin', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ], serverOrigin: Uri.parse('http://127.0.0.1:9399'));

      await rig.appCheck.getToken();

      expect(
        rig.client.requests.single.url.toString(),
        'http://127.0.0.1:9399$_expectedPath',
      );
    });

    test('a project number in place of the id', () async {
      final AppCheckRig rig = AppCheckRig.debug(
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        useStore: false,
        options: FirebaseOptions(
          apiKey: fakeApiKey,
          appId: fakeAppId,
          projectId: '1234567890',
        ),
      );
      addTearDown(rig.tearDown);

      await rig.appCheck.getToken();

      expect(
        rig.client.requests.single.url.path,
        '/v1/projects/1234567890/apps/$fakeAppId:exchangeDebugToken',
      );
    });
  });

  test('POST', () async {
    final AppCheckRig rig = _rig(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
      ScriptStep.token('fake-limited-use-token'),
    ]);

    await rig.appCheck.getToken();
    await rig.appCheck.getLimitedUseToken();

    expect(rig.client.requests[0].method, 'POST');
    expect(rig.client.requests[1].method, 'POST');
  });

  test('exactly two headers: content-type and x-goog-api-key', () async {
    final AppCheckRig rig = _rig(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
      ScriptStep.token('fake-limited-use-token'),
    ]);

    await rig.appCheck.getToken();
    await rig.appCheck.getLimitedUseToken();

    for (final http.BaseRequest request in rig.client.requests) {
      final Map<String, String> headers = <String, String>{
        for (final MapEntry<String, String> entry in request.headers.entries)
          entry.key.toLowerCase(): entry.value,
      };
      expect(headers.keys.toSet(), <String>{'content-type', 'x-goog-api-key'});
      expect(request.headers, hasLength(2));
      expect(headers['content-type'], 'application/json');
      expect(headers['x-goog-api-key'], fakeApiKey);
    }
  });

  test('the app identity goes to Google, not to another server', () async {
    for (final Uri? origin in <Uri?>[
      null,
      Uri.parse('http://127.0.0.1:9399'),
    ]) {
      final AppCheckRig rig = AppCheckRig.debug(
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        useStore: false,
        serverOrigin: origin,
        options: FirebaseOptions(
          apiKey: fakeApiKey,
          appId: fakeAppId,
          projectId: fakeProjectId,
          iosBundleId: 'com.example.app',
        ),
      );
      addTearDown(rig.tearDown);
      await rig.appCheck.getToken();
      expect(
        rig.client.requests.single.headers['X-Ios-Bundle-Identifier'],
        origin == null ? 'com.example.app' : isNull,
      );
    }
  }, testOn: 'vm');

  group('body', () {
    test('a session request: exactly {"debug_token": <uuid>}', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ]);

      await rig.appCheck.getToken();

      expect(
        _bodyBytesOf(rig.client.requests.single),
        utf8.encode('{"debug_token":"$fakeDebugToken"}'),
      );
    });

    test(
      'a limited-use request: exactly {"debug_token": <uuid>, "limited_use": true}',
      () async {
        final AppCheckRig rig = _rig(<ScriptStep>[
          ScriptStep.token('fake-limited-use-token'),
        ]);

        await rig.appCheck.getLimitedUseToken();

        expect(
          _bodyBytesOf(rig.client.requests.single),
          utf8.encode('{"debug_token":"$fakeDebugToken","limited_use":true}'),
        );
      },
    );

    test('a forced session request has the session body', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ]);

      await rig.appCheck.getToken(forceRefresh: true);

      expect(
        _bodyBytesOf(rig.client.requests.single),
        utf8.encode('{"debug_token":"$fakeDebugToken"}'),
      );
    });

    test('the debug token is sent as given (upper case kept)', () async {
      final String upper = fakeDebugToken.toUpperCase();
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ], debugToken: upper);

      await rig.appCheck.getToken();

      expect(
        _bodyBytesOf(rig.client.requests.single),
        utf8.encode('{"debug_token":"$upper"}'),
      );
    });
  });

  group('redirects', () {
    test('a 302 answer → fetch-network-error, and no second request', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.respond(
          302,
          headers: <String, String>{
            'location': 'https://evil.example.test/steal',
          },
        ),
        ScriptStep.token('fake-token-after-redirect'),
      ]);

      Object? thrown;
      try {
        await rig.appCheck.getToken();
      } on Object catch (error) {
        thrown = error;
      }

      expect(thrown, isA<FirebaseAppCheckException>());
      final FirebaseAppCheckException error =
          thrown! as FirebaseAppCheckException;
      expect(error.code, 'fetch-network-error');
      expect(error.httpStatus, isNull);
      expect(error.cause, isNull);
      expect(rig.client.requests, hasLength(1));
      expect(rig.client.remaining, 1, reason: 'the redirect was not followed');
    });

    test('the request asks the client not to follow redirects', () async {
      final AppCheckRig rig = _rig(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ]);

      await rig.appCheck.getToken();

      expect(rig.client.requests.single.followRedirects, isFalse);
    });
  });

  test('the request can be aborted', () async {
    final AppCheckRig rig = _rig(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
    ]);

    await rig.appCheck.getToken();

    expect(rig.client.requests.single, isA<http.Abortable>());
    expect(rig.client.abortTriggers.single, isNotNull);
  });
}
