// App Check specification v3, 5.2: DebugAppCheckProvider.fromProcessEnvironment names the
// variable and never its value.
@TestOn('vm')
library;

import 'dart:io';

import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/provider.dart'
    show debugProviderFromMap;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _variable = 'FIREBASE_APPCHECK_DEBUG_TOKEN';
const String _valid = 'e7700000-0000-4000-9000-00000000beef';

Matcher _formatError(String message, {String? notContaining}) =>
    isA<FormatException>()
        .having((FormatException e) => e.message, 'message', message)
        .having(
          (FormatException e) =>
              notContaining != null &&
              '$e'.toLowerCase().contains(notContaining.toLowerCase()),
          'holds the value',
          isFalse,
        );

void main() {
  test('fromProcessEnvironment reads the process environment', () {
    expect(
      () => DebugAppCheckProvider.fromProcessEnvironment(
        name: 'FIREBASE_APPCHECK_TEST_VARIABLE_THAT_IS_NOT_SET',
      ),
      throwsA(
        isA<FormatException>().having(
          (FormatException e) => e.message,
          'message',
          'The environment variable '
              'FIREBASE_APPCHECK_TEST_VARIABLE_THAT_IS_NOT_SET is not set.',
        ),
      ),
    );
  });

  test(
    'fromProcessEnvironment reads FIREBASE_APPCHECK_DEBUG_TOKEN by default',
    () {
      expect(
        DebugAppCheckProvider.fromProcessEnvironment,
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('FIREBASE_APPCHECK_DEBUG_TOKEN '),
          ),
        ),
      );
    },
    skip: Platform.environment.containsKey('FIREBASE_APPCHECK_DEBUG_TOKEN')
        ? 'FIREBASE_APPCHECK_DEBUG_TOKEN is set here'
        : false,
  );

  test('unset → FormatException naming the variable', () {
    expect(
      () => debugProviderFromMap(<String, String>{}, _variable),
      throwsA(_formatError('The environment variable $_variable is not set.')),
    );
  });

  test('unset ignores the process environment when a map is given', () {
    expect(
      () => debugProviderFromMap(<String, String>{
        'OTHER_VARIABLE': _valid,
      }, _variable),
      throwsA(_formatError('The environment variable $_variable is not set.')),
    );
  });

  test('empty → FormatException naming the variable', () {
    expect(
      () => debugProviderFromMap(<String, String>{_variable: ''}, _variable),
      throwsA(_formatError('The environment variable $_variable is empty.')),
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
      'malformed ($name) → FormatException naming the variable, not the value',
      () {
        expect(
          () => debugProviderFromMap(<String, String>{
            _variable: value,
          }, _variable),
          throwsA(
            _formatError(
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
      () => debugProviderFromMap(<String, String>{
        _variable: _valid,
      }, 'MY_APP_CHECK_TOKEN'),
      throwsA(
        _formatError('The environment variable MY_APP_CHECK_TOKEN is not set.'),
      ),
    );
  });

  test('valid → a provider that exchanges that token', () async {
    final DebugAppCheckProvider provider = debugProviderFromMap(
      <String, String>{_variable: _valid},
      _variable,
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
    final DebugAppCheckProvider provider = debugProviderFromMap(
      <String, String>{'MY_APP_CHECK_TOKEN': upper},
      'MY_APP_CHECK_TOKEN',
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
