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

  // A developer may pass the debug token where the name of its variable belongs: the token is a
  // secret, so no error may print it.
  group('a debug token passed as the name', () {
    final Map<String, String> tokens = <String, String>{
      'as it is': _valid,
      'in upper case': _valid.toUpperCase(),
      'with spaces around it': ' $_valid ',
      'with a trailing new line': '$_valid\n',
    };
    tokens.forEach((String how, String name) {
      test('$how is refused, with the reason and without the value', () {
        for (final Map<String, String> environment in <Map<String, String>>[
          <String, String>{},
          <String, String>{name: _valid},
        ]) {
          expect(
            () => debugProviderFromMap(environment, name),
            throwsA(
              isA<ArgumentError>()
                  .having((ArgumentError e) => e.name, 'name', 'name')
                  .having(
                    (ArgumentError e) => '${e.message}',
                    'message',
                    allOf(
                      contains('looks like the debug token itself'),
                      contains('not the name of an environment variable'),
                    ),
                  )
                  .having(
                    (ArgumentError e) =>
                        '$e ${e.message} ${e.invalidValue}'.toLowerCase(),
                    'printed',
                    isNot(contains(_valid)),
                  ),
            ),
          );
        }
      });
    });

    test('the public constructor refuses it the same way', () {
      expect(
        () => DebugAppCheckProvider.fromProcessEnvironment(name: _valid),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '$e'.toLowerCase(),
            'printed',
            allOf(contains('debug token'), isNot(contains(_valid))),
          ),
        ),
      );
    });

    // Not a valid token as it stands, but it holds one: unset, empty and malformed must not
    // print it either.
    final Map<String, String> near = <String, String>{
      'in quotes': '"$_valid"',
      'after a prefix': 'token=$_valid',
      'twice': '$_valid,$_valid',
    };
    near.forEach((String how, String name) {
      test('a name that holds a token ($how) is never printed', () {
        for (final Map<String, String> environment in <Map<String, String>>[
          <String, String>{},
          <String, String>{name: ''},
          <String, String>{name: 'SENTINEL-not-a-uuid'},
        ]) {
          expect(
            () => debugProviderFromMap(environment, name),
            throwsA(
              isA<FormatException>()
                  .having(
                    (FormatException e) => e.message,
                    'message',
                    startsWith('The environment variable given as name '),
                  )
                  .having(
                    (FormatException e) => '$e'.toLowerCase(),
                    'printed',
                    isNot(contains(_valid)),
                  ),
            ),
          );
        }
      });
    });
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
