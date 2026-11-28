// App Check specification v3, 5.2: debugProviderFromEnvironment names the variable and never
// its value.
@TestOn('vm')
library;

import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/io.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _variable = 'FIREBASE_APPCHECK_DEBUG_TOKEN';
const String _valid = 'e7700000-0000-4000-9000-00000000beef';

Matcher _stateError(String message, {String? notContaining}) =>
    isA<StateError>()
        .having((StateError e) => e.message, 'message', message)
        .having(
          (StateError e) =>
              notContaining != null &&
              '$e'.toLowerCase().contains(notContaining.toLowerCase()),
          'holds the value',
          isFalse,
        );

void main() {
  test('unset → StateError naming the variable', () {
    expect(
      () => debugProviderFromEnvironment(environment: <String, String>{}),
      throwsA(_stateError('The environment variable $_variable is not set.')),
    );
  });

  test('unset ignores the process environment when a map is given', () {
    expect(
      () => debugProviderFromEnvironment(
        environment: <String, String>{'OTHER_VARIABLE': _valid},
      ),
      throwsA(_stateError('The environment variable $_variable is not set.')),
    );
  });

  test('empty → StateError naming the variable', () {
    expect(
      () => debugProviderFromEnvironment(
        environment: <String, String>{_variable: ''},
      ),
      throwsA(_stateError('The environment variable $_variable is empty.')),
    );
  });

  final Map<String, String> malformed = <String, String>{
    'a word': 'SENTINEL-not-a-uuid',
    'a version 1 UUID': 'd9428888-122b-11e1-b85c-61cd3cbb3210',
    'a UUID with a trailing new line': '$_valid\n',
    'a UUID with spaces around it': ' $_valid ',
  };
  malformed.forEach((String name, String value) {
    test(
      'malformed ($name) → StateError naming the variable, not the value',
      () {
        expect(
          () => debugProviderFromEnvironment(
            environment: <String, String>{_variable: value},
          ),
          throwsA(
            _stateError(
              'The environment variable $_variable does not hold a version 4 '
              'UUID.',
              notContaining: value.trim(),
            ),
          ),
        );
      },
    );
  });

  test('another variable name is named in the error', () {
    expect(
      () => debugProviderFromEnvironment(
        name: 'MY_APP_CHECK_TOKEN',
        environment: <String, String>{_variable: _valid},
      ),
      throwsA(
        _stateError('The environment variable MY_APP_CHECK_TOKEN is not set.'),
      ),
    );
  });

  test('valid → a provider that exchanges that token', () async {
    final DebugAppCheckProvider provider = debugProviderFromEnvironment(
      environment: <String, String>{_variable: _valid},
    );
    expect('$provider', 'DebugAppCheckProvider(<redacted>)');

    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
    ]);
    final FirebaseApp app = FirebaseApp.withOptions(
      fakeOptions(),
      name: uniqueAppName(),
    );
    final FirebaseAppCheck appCheck = FirebaseAppCheck(
      app,
      provider: provider,
      httpClient: client,
      autoRefresh: false,
    );
    addTearDown(() async {
      await appCheck.close();
      await app.delete();
    });

    final AppCheckToken token = await appCheck.getToken();

    expect(token.token, fakeAppCheckToken);
    expect(client.jsonOf(0), <String, Object?>{'debug_token': _valid});
  });

  test('valid under another name, in upper case', () async {
    final String upper = _valid.toUpperCase();
    final DebugAppCheckProvider provider = debugProviderFromEnvironment(
      name: 'MY_APP_CHECK_TOKEN',
      environment: <String, String>{'MY_APP_CHECK_TOKEN': upper},
    );

    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
    ]);
    final FirebaseApp app = FirebaseApp.withOptions(
      fakeOptions(),
      name: uniqueAppName(),
    );
    final FirebaseAppCheck appCheck = FirebaseAppCheck(
      app,
      provider: provider,
      httpClient: client,
      autoRefresh: false,
    );
    addTearDown(() async {
      await appCheck.close();
      await app.delete();
    });

    await appCheck.getToken();

    expect(client.jsonOf(0), <String, Object?>{'debug_token': upper});
  });
}
