// App Check specification v3, 5.4.1: the options of the app with a debug provider. Present but
// malformed is an ArgumentError in the constructor; missing or empty is a StateError at the
// first exchange; a custom provider needs none of them.
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

/// An app with [options] under a unique name, deleted after the test.
FirebaseApp _app(FirebaseOptions options) {
  final FirebaseApp app = FirebaseApp.withOptions(
    options,
    name: uniqueAppName(),
  );
  addTearDown(app.delete);
  return app;
}

/// A debug-provider instance over [client] for an app with [options], closed after the test.
FirebaseAppCheck _debugInstance(
  FirebaseOptions options,
  ScriptedClient client,
) {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    _app(options),
    provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
    httpClient: client,
    autoRefresh: false,
  );
  addTearDown(appCheck.close);
  return appCheck;
}

FirebaseOptions _options({String? apiKey, String? appId, String? projectId}) =>
    FirebaseOptions(
      apiKey: apiKey ?? fakeApiKey,
      appId: appId ?? fakeAppId,
      projectId: projectId ?? fakeProjectId,
    );

/// Every text of [error] a caller could print.
String _textOf(ArgumentError error) =>
    '$error\n${error.message}\n${error.name}\n${error.invalidValue}';

void main() {
  group('present and well formed', () {
    final Map<String, FirebaseOptions> accepted = <String, FirebaseOptions>{
      'projectId as an id': _options(projectId: 'demo-app-check'),
      'projectId as a number': _options(projectId: '1234567890'),
      'projectId with ".", "_" and ":"': _options(projectId: 'a.b_c:d-e'),
      'projectId of 128 characters': _options(projectId: 'p' * 128),
      'appId of a web app': _options(
        appId: '1:1234567890:web:0123456789abcdef',
      ),
      'appId of 128 characters': _options(appId: '1:${'a' * 126}'),
      'apiKey': _options(apiKey: fakeApiKey),
      'apiKey with "_" and "-"': _options(apiKey: 'A${'_-' * 19}'),
    };
    accepted.forEach((String name, FirebaseOptions options) {
      test('$name → no error, and the exchange is sent', () async {
        final ScriptedClient client = ScriptedClient(<ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
        ]);
        final FirebaseAppCheck appCheck = _debugInstance(options, client);

        final AppCheckToken token = await appCheck.getToken();

        expect(token.token, fakeAppCheckToken);
        expect(client.requests, hasLength(1));
      });
    });
  });

  group(
    'present but malformed → ArgumentError naming the option, not the value',
    () {
      // Each value holds SENTINEL, so a copy of it in the error is found.
      final Map<String, (String, FirebaseOptions, String)> malformed =
          <String, (String, FirebaseOptions, String)>{
            'projectId starting with "-"': (
              'FirebaseOptions.projectId',
              _options(projectId: '-SENTINEL-project'),
              '-SENTINEL-project',
            ),
            'projectId with a space': (
              'FirebaseOptions.projectId',
              _options(projectId: 'SENTINEL project'),
              'SENTINEL project',
            ),
            'projectId with a slash': (
              'FirebaseOptions.projectId',
              _options(projectId: 'SENTINEL/../project'),
              'SENTINEL/../project',
            ),
            'projectId of 129 characters': (
              'FirebaseOptions.projectId',
              _options(projectId: 'SENTINEL'.padRight(129, 'p')),
              'SENTINEL'.padRight(129, 'p'),
            ),
            'appId without ":"': (
              'FirebaseOptions.appId',
              _options(appId: 'SENTINEL-app-id'),
              'SENTINEL-app-id',
            ),
            'appId starting with ":"': (
              'FirebaseOptions.appId',
              _options(appId: ':SENTINEL:web:1'),
              ':SENTINEL:web:1',
            ),
            'appId with a space': (
              'FirebaseOptions.appId',
              _options(appId: '1:SENTINEL web:1'),
              '1:SENTINEL web:1',
            ),
            'appId of 129 characters': (
              'FirebaseOptions.appId',
              _options(appId: '1:SENTINEL'.padRight(129, 'a')),
              '1:SENTINEL'.padRight(129, 'a'),
            ),
            'apiKey not starting with "A"': (
              'FirebaseOptions.apiKey',
              _options(apiKey: 'BSENTINEL'.padRight(39, 'k')),
              'BSENTINEL'.padRight(39, 'k'),
            ),
            'apiKey one character short': (
              'FirebaseOptions.apiKey',
              _options(apiKey: 'ASENTINEL'.padRight(38, 'k')),
              'ASENTINEL'.padRight(38, 'k'),
            ),
            'apiKey one character long': (
              'FirebaseOptions.apiKey',
              _options(apiKey: 'ASENTINEL'.padRight(40, 'k')),
              'ASENTINEL'.padRight(40, 'k'),
            ),
            'apiKey with a "."': (
              'FirebaseOptions.apiKey',
              _options(apiKey: 'ASENTINEL.'.padRight(39, 'k')),
              'ASENTINEL.'.padRight(39, 'k'),
            ),
            'apiKey with a new line': (
              'FirebaseOptions.apiKey',
              _options(apiKey: 'ASENTINEL\n'.padRight(39, 'k')),
              'ASENTINEL\n'.padRight(39, 'k'),
            ),
          };
      malformed.forEach((String name, (String, FirebaseOptions, String) row) {
        final (String option, FirebaseOptions options, String value) = row;
        test(name, () {
          final FirebaseApp app = _app(options);
          final ScriptedClient client = ScriptedClient();

          Object? thrown;
          try {
            FirebaseAppCheck(
              app,
              provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
              httpClient: client,
            );
          } on Object catch (error) {
            thrown = error;
          }

          expect(thrown, isA<ArgumentError>());
          final ArgumentError error = thrown! as ArgumentError;
          expect(error.name, option);
          expect(_textOf(error), contains(option));
          expect(_textOf(error), isNot(contains(value)));
          expect(_textOf(error).toUpperCase(), isNot(contains('SENTINEL')));
          expect(client.requests, isEmpty);
          expect(
            app.appCheckProvider,
            isNull,
            reason: 'nothing left on the app',
          );
        });
      });
    },
  );

  group('missing or empty', () {
    final Map<String, (String, FirebaseOptions)>
    missing = <String, (String, FirebaseOptions)>{
      'apiKey empty': (
        'apiKey',
        FirebaseOptions(apiKey: '', appId: fakeAppId, projectId: fakeProjectId),
      ),
      // No row for an empty appId: FirebaseOptions asserts against it and FirebaseApp.withOptions
      // throws an ArgumentError for it, so no app with one reaches App Check.
      'projectId missing': (
        'projectId',
        FirebaseOptions(apiKey: fakeApiKey, appId: fakeAppId),
      ),
      'projectId empty': (
        'projectId',
        FirebaseOptions(apiKey: fakeApiKey, appId: fakeAppId, projectId: ''),
      ),
    };
    missing.forEach((String name, (String, FirebaseOptions) row) {
      final (String option, FirebaseOptions options) = row;
      final String text =
          'FirebaseOptions.$option is missing; the App Check debug provider '
          'needs it.';

      test('$name → no error in the constructor', () {
        expect(
          () => _debugInstance(options, ScriptedClient()),
          returnsNormally,
        );
      });

      test('$name → StateError from the first getToken, no request', () async {
        final ScriptedClient client = ScriptedClient(<ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
        ]);
        final FirebaseAppCheck appCheck = _debugInstance(options, client);

        await expectLater(
          appCheck.getToken(),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              text,
            ),
          ),
        );
        await expectLater(
          appCheck.getToken(forceRefresh: true),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          appCheck.getLimitedUseToken(),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              text,
            ),
          ),
        );
        expect(client.requests, isEmpty);
      });

      test(
        '$name → a failure result with that StateError on the seam',
        () async {
          final ScriptedClient client = ScriptedClient(<ScriptStep>[
            ScriptStep.token(fakeAppCheckToken),
          ]);
          final FirebaseAppCheck appCheck = _debugInstance(options, client);
          final AppCheckTokenProvider seam = appCheck.tokenProvider;

          final AppCheckTokenResult session = await seam.getToken(
            forceRefresh: false,
          );
          final AppCheckTokenResult limited =
              await (seam as LimitedUseAppCheckTokenProvider)
                  .getLimitedUseToken();

          for (final AppCheckTokenResult result in <AppCheckTokenResult>[
            session,
            limited,
          ]) {
            expect(result.token, AppCheckTokenResult.placeholderToken);
            expect(
              result.error,
              isA<StateError>().having(
                (StateError e) => e.message,
                'message',
                text,
              ),
            );
          }
          expect(client.requests, isEmpty);
        },
      );

      test('$name → no gate is touched', () async {
        final RecordingLogger logger = RecordingLogger();
        final ScriptedClient client = ScriptedClient();
        final FirebaseAppCheck appCheck = FirebaseAppCheck(
          _app(options),
          provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
          httpClient: client,
          autoRefresh: false,
          logger: logger.log,
        );
        addTearDown(appCheck.close);

        for (int i = 0; i < 3; i++) {
          // Still the StateError, never `throttled`.
          await expectLater(appCheck.getToken(), throwsA(isA<StateError>()));
          await expectLater(
            appCheck.getLimitedUseToken(),
            throwsA(isA<StateError>()),
          );
        }
        expect(client.requests, isEmpty);
        // Only the debug-provider notice: no "request failed" or "paused" line.
        expect(logger.messages, <String>[
          'App Check debug provider in use for app ${appCheck.app.name}. A '
              'debug token is a secret: do not ship it in a distributed build.',
        ]);
      });
    });
  });

  group('a custom provider', () {
    Future<AppCheckToken> getToken({
      required bool limitedUse,
      required bool forceRefresh,
    }) async => AppCheckToken(
      token: 'fake-custom-token',
      expireTime: fakeWallStart.add(const Duration(hours: 1)),
    );

    // An empty appId is refused by FirebaseApp itself; every other option is empty here.
    test('with empty options → no error', () async {
      final FakeClocks clocks = FakeClocks();
      final FirebaseApp app = _app(
        const FirebaseOptions(apiKey: '', appId: fakeAppId, projectId: ''),
      );
      final FirebaseAppCheck appCheck = FirebaseAppCheck(
        app,
        provider: CustomAppCheckProvider(getToken: getToken),
        autoRefresh: false,
        clock: clocks.wallNow,
        elapsed: clocks.elapsedNow,
      );
      addTearDown(appCheck.close);

      final AppCheckToken token = await appCheck.getToken();
      final AppCheckToken limited = await appCheck.getLimitedUseToken();

      expect(token.token, 'fake-custom-token');
      expect(limited.token, 'fake-custom-token');
    });

    test('with malformed options → no error', () async {
      final FakeClocks clocks = FakeClocks();
      final FirebaseApp app = _app(
        const FirebaseOptions(
          apiKey: 'not a key',
          appId: 'no-colon',
          projectId: '-bad project',
        ),
      );
      final FirebaseAppCheck appCheck = FirebaseAppCheck(
        app,
        provider: CustomAppCheckProvider(getToken: getToken),
        autoRefresh: false,
        clock: clocks.wallNow,
        elapsed: clocks.elapsedNow,
      );
      addTearDown(appCheck.close);

      final AppCheckToken token = await appCheck.getToken();

      expect(token.token, 'fake-custom-token');
    });
  });
}
