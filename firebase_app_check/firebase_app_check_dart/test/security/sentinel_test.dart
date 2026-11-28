// App Check specification v3, §7 and 5.11 rules 7 to 9: no log line, exception text, seam result
// text or object text holds a secret.
//
// Part one is SHARED's case T5b (SHARED §10) on this package's exception type: the HTTP client
// fails with an exception whose text carries the request URL and a marker. Part two provokes
// every failure of 5.9 with sentinel strings as the debug token, the API key, the App Check token,
// the server message and the text of the custom callback's exception, and searches everything a
// caller can print. Every sentinel except the debug token (which must be a UUID) holds the word
// SENTINEL; the debug token is searched by its two distinctive groups too, so a partial copy is
// caught. None of them is a real token or key.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fakes.dart';
import '../support/rig.dart';

/// The debug token: a version 4 UUID, searched for in any case and by its groups.
const String _debugSentinel = 'feedface-5e17-4e1a-8bad-5e171e15e171';

/// The API key: "A" and 38 more characters.
final String _apiKeySentinel = 'ASENTINELAPIKEY'.padRight(39, 'x');

/// The App Check token the server or the callback returns.
const String _tokenSentinel = 'SENTINEL-APP-CHECK-TOKEN';

/// The text of the server's error message.
const String _serverSentinel = 'SENTINEL-SERVER-MESSAGE';

/// The text of the custom callback's exception.
const String _callbackSentinel = 'SENTINEL-CALLBACK-ERROR';

/// What no printable text may contain, compared in lower case.
const List<String> _needles = <String>[
  'sentinel',
  _debugSentinel,
  'feedface',
  '5e171e15e171',
  '5e17-4e1a-8bad',
];

final Uri _exchangeUrl = Uri.parse(
  'https://firebaseappcheck.googleapis.com/v1/projects/$fakeProjectId/apps/'
  '$fakeAppId:exchangeDebugToken',
);

FirebaseOptions _sentinelOptions() => FirebaseOptions(
  apiKey: _apiKeySentinel,
  appId: fakeAppId,
  projectId: fakeProjectId,
);

/// An exception whose text quotes every secret, as a careless client's or callback's would.
final class _LeakyError implements Exception {
  const _LeakyError(this.where);

  final String where;

  @override
  String toString() =>
      '_LeakyError in $where: $_callbackSentinel $_tokenSentinel '
      '$_debugSentinel key=$_apiKeySentinel $_exchangeUrl';
}

/// Every text a caller can print, collected from the outcomes of one scenario.
final class _Exposure {
  final List<(String, String)> texts = <(String, String)>[];
  final List<FirebaseAppCheckException> exceptions =
      <FirebaseAppCheckException>[];
  final List<Object> thrown = <Object>[];

  void text(String label, String value) => texts.add((label, value));

  /// Records what a call gave: an error it threw, or the value it returned.
  void outcome(String label, ({Object? value, Object? error}) result) {
    final Object? error = result.error;
    if (error != null) {
      _error(label, error);
    }
    final Object? value = result.value;
    if (value is AppCheckTokenResult) {
      _result(label, value);
    } else if (value != null) {
      text('$label value', '$value');
    }
  }

  void _error(String label, Object error) {
    thrown.add(error);
    text('$label toString', '$error');
    switch (error) {
      case FirebaseAppCheckException():
        exceptions.add(error);
        text('$label message', '${error.message}');
        text('$label code', error.code);
      case ArgumentError():
        text('$label message', '${error.message}');
        text('$label name', '${error.name}');
        text('$label invalidValue', '${error.invalidValue}');
      case StateError():
        text('$label message', error.message);
      default:
        break;
    }
  }

  void _result(String label, AppCheckTokenResult result) {
    text('$label result', '$result');
    // A token the provider legitimately issued is the one value that may be the sentinel.
    if (result.token != _tokenSentinel) {
      text('$label result token', result.token);
    }
    final Object? error = result.error;
    if (error != null) {
      text('$label result error', '$error');
      if (error is FirebaseAppCheckException) {
        exceptions.add(error);
        text('$label result error message', '${error.message}');
      }
      if (error is StateError) {
        text('$label result error message', error.message);
      }
    }
  }

  Set<String> get codes => <String>{
    for (final FirebaseAppCheckException error in exceptions) error.code,
  };

  Set<String> get messages => <String>{
    for (final FirebaseAppCheckException error in exceptions)
      '${error.message}',
  };

  /// Fails when any collected text holds a needle.
  void expectClean() {
    expect(texts, isNotEmpty);
    for (final (String label, String value) in texts) {
      final String lower = value.toLowerCase();
      for (final String needle in _needles) {
        expect(
          lower,
          isNot(contains(needle.toLowerCase())),
          reason: '$label holds "$needle": $value',
        );
      }
    }
  }
}

/// Runs [future] to its end in fake time, in steps of 100 ms, for at most 20 s.
({Object? value, Object? error}) _run(FakeAsync async, Future<Object?> future) {
  Object? value;
  Object? error;
  bool done = false;
  future.then<void>(
    (Object? result) {
      value = result;
      done = true;
    },
    onError: (Object failure) {
      error = failure;
      done = true;
    },
  );
  async.flushMicrotasks();
  for (int step = 0; !done && step < 200; step++) {
    async.elapse(const Duration(milliseconds: 100));
  }
  if (!done) {
    fail('the call did not complete in 20 s');
  }
  return (value: value, error: error);
}

/// Every call of the public API and of the seam object, then `close()` and the calls after it,
/// with every printable text of their outcomes in [exposure]. [beforeForced] is fake time that
/// passes before the forced calls.
void _probe(
  FakeAsync async,
  AppCheckRig rig,
  _Exposure exposure, {
  Duration beforeForced = Duration.zero,
}) {
  final FirebaseAppCheck appCheck = rig.appCheck;
  final AppCheckTokenProvider seam = appCheck.tokenProvider;
  final LimitedUseAppCheckTokenProvider limitedSeam =
      seam as LimitedUseAppCheckTokenProvider;

  exposure
    ..outcome('getToken', _run(async, appCheck.getToken()))
    ..outcome('getToken again', _run(async, appCheck.getToken()))
    ..outcome('seam getToken', _run(async, seam.getToken(forceRefresh: false)));
  async.elapse(beforeForced);
  exposure
    ..outcome(
      'getToken forced',
      _run(async, appCheck.getToken(forceRefresh: true)),
    )
    ..outcome(
      'seam getToken forced',
      _run(async, seam.getToken(forceRefresh: true)),
    )
    ..outcome('getLimitedUseToken', _run(async, appCheck.getLimitedUseToken()))
    ..outcome(
      'seam getLimitedUseToken',
      _run(async, limitedSeam.getLimitedUseToken()),
    );
  _run(async, appCheck.close());
  exposure
    ..outcome(
      'seam getToken after close',
      _run(async, seam.getToken(forceRefresh: false)),
    )
    ..outcome(
      'seam getLimitedUseToken after close',
      _run(async, limitedSeam.getLimitedUseToken()),
    )
    ..outcome('getToken after close', _run(async, appCheck.getToken()))
    ..outcome(
      'getLimitedUseToken after close',
      _run(async, appCheck.getLimitedUseToken()),
    );
}

/// Adds the texts that do not come from a call: the log, the objects' `toString`, the events.
void _collectObjects(
  AppCheckRig rig,
  _Exposure exposure,
  List<AppCheckToken> events,
  List<AppCheckTokenResult> seamEvents,
) {
  for (final LogLine line in rig.logger.lines) {
    exposure.text('log ${line.level.name}', line.message);
  }
  exposure
    ..text('FirebaseAppCheck', '${rig.appCheck}')
    ..text('provider', '${rig.provider}')
    ..text('seam', '${rig.appCheck.tokenProvider}');
  for (final AppCheckToken token in events) {
    exposure.text('onTokenChanged', '$token');
  }
  for (final AppCheckTokenResult result in seamEvents) {
    exposure.text('seam onTokenChanged', '$result');
  }
}

/// One scenario in fake time: a rig from [build], [before] (for example a first success), the
/// probe, then the checks: every expected code was seen (so the failure was provoked) and no text
/// holds a sentinel. [after] checks the scenario's own facts.
void _scenario({
  required AppCheckRig Function(FakeAsync async) build,
  required Set<String> expectedCodes,
  void Function(FakeAsync async, AppCheckRig rig, _Exposure exposure)? before,
  void Function(AppCheckRig rig, _Exposure exposure)? after,
  Duration beforeForced = Duration.zero,
}) {
  fakeAsync((FakeAsync async) {
    final AppCheckRig rig = build(async);
    final List<AppCheckToken> events = <AppCheckToken>[];
    final List<AppCheckTokenResult> seamEvents = <AppCheckTokenResult>[];
    rig.appCheck.onTokenChanged.listen(events.add);
    rig.appCheck.tokenProvider.onTokenChanged.listen(seamEvents.add);
    final _Exposure exposure = _Exposure();

    before?.call(async, rig, exposure);
    _probe(async, rig, exposure, beforeForced: beforeForced);
    _collectObjects(rig, exposure, events, seamEvents);

    expect(exposure.codes, containsAll(expectedCodes));
    expect(
      exposure.codes,
      contains('app-check-closed'),
      reason: 'the calls after close',
    );
    expect(rig.logger.at(AppCheckLogLevel.warning), isNotEmpty);
    after?.call(rig, exposure);
    exposure.expectClean();
    rig.tearDownInFake(async);
  });
}

/// A debug rig with the sentinel debug token and API key, no store, and [steps] copies of
/// [step] in its script.
AppCheckRig _debugRig(
  FakeAsync async,
  ScriptStep Function() step, {
  int steps = 8,
  bool autoRefresh = true,
  KeyValueStore? store,
}) => AppCheckRig.debug(
  debugToken: _debugSentinel,
  options: _sentinelOptions(),
  fakeTime: async,
  useStore: store != null,
  store: store,
  autoRefresh: autoRefresh,
  script: <ScriptStep>[for (int i = 0; i < steps; i++) step()],
);

/// The sentinels did reach the request: the debug token in the body, the API key in the header.
void _expectSentinelsSent(AppCheckRig rig) {
  expect(rig.client.requests, isNotEmpty);
  expect(rig.client.bodyOf(0), contains(_debugSentinel));
  expect(rig.client.requests.first.headers['X-Goog-Api-Key'], _apiKeySentinel);
}

/// A custom rig with the sentinel API key, no store, calling [getToken].
AppCheckRig _customRig(FakeAsync async, GetToken getToken) =>
    AppCheckRig.custom(
      getToken: getToken,
      options: _sentinelOptions(),
      fakeTime: async,
      useStore: false,
    );

String _tokenBody(String token, {String ttl = '3600s'}) =>
    jsonEncode(<String, String>{'token': token, 'ttl': ttl});

void main() {
  test('the leak check finds a sentinel (it can fail)', () {
    for (final String leak in <String>[
      'x $_tokenSentinel',
      'x ${_debugSentinel.toUpperCase()}',
      'x feedface-',
      'x 5e171e15e171',
      'x $_apiKeySentinel',
      'x $_serverSentinel',
      'x $_callbackSentinel',
    ]) {
      final _Exposure exposure = _Exposure()..text('planted', leak);
      expect(exposure.expectClean, throwsA(isA<TestFailure>()), reason: leak);
    }
    final _Exposure clean = _Exposure()..text('clean', 'nothing here');
    expect(clean.expectClean, returnsNormally);
  });

  group('T5b: the client fails with its URL and a marker in its text', () {
    const String marker = 'T5B-MARKER-SENTINEL';
    final Map<String, Object> failures = <String, Object>{
      'an http.ClientException': http.ClientException(
        'Connection failed for $_exchangeUrl?key=$_apiKeySentinel ($marker)',
        _exchangeUrl,
      ),
      'another exception': const _LeakyError(marker),
      'an Error': StateError('$marker at $_exchangeUrl'),
    };
    failures.forEach((String name, Object failure) {
      test(name, () async {
        final AppCheckRig rig = AppCheckRig.debug(
          debugToken: _debugSentinel,
          options: _sentinelOptions(),
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.fail(failure),
            ScriptStep.fail(failure),
          ],
        );
        addTearDown(rig.tearDown);
        final _Exposure exposure = _Exposure();
        final AppCheckTokenProvider seam = rig.appCheck.tokenProvider;

        Future<({Object? value, Object? error})> settle(
          Future<Object?> call,
        ) async {
          try {
            return (value: await call, error: null);
          } on Object catch (error) {
            return (value: null, error: error);
          }
        }

        exposure
          ..outcome('getToken', await settle(rig.appCheck.getToken()))
          ..outcome(
            'seam getToken',
            await settle(seam.getToken(forceRefresh: false)),
          )
          ..outcome(
            'getLimitedUseToken',
            await settle(rig.appCheck.getLimitedUseToken()),
          );
        _collectObjects(
          rig,
          exposure,
          const <AppCheckToken>[],
          const <AppCheckTokenResult>[],
        );

        expect(exposure.codes, contains('fetch-network-error'));
        for (final FirebaseAppCheckException error in exposure.exceptions) {
          expect(error.cause, isNull);
          expect(error.serverMessage, isNull);
        }
        for (final (String label, String text) in exposure.texts) {
          expect(text, isNot(contains('exchangeDebugToken')), reason: label);
          expect(text, isNot(contains('googleapis')), reason: label);
        }
        expect(rig.logger.text, contains('fetch-network-error'));
        exposure.expectClean();
      });
    });
  });

  group('every failure of 5.9, debug provider', () {
    test('fetch-network-error', () {
      _scenario(
        build: (FakeAsync async) => _debugRig(
          async,
          () => ScriptStep.fail(const _LeakyError('the client')),
        ),
        expectedCodes: <String>{'fetch-network-error', 'throttled'},
        after: (AppCheckRig rig, _Exposure _) => _expectSentinelsSent(rig),
      );
    });

    test('fetch-timeout', () {
      _scenario(
        build: (FakeAsync async) => _debugRig(async, ScriptStep.pending),
        expectedCodes: <String>{'fetch-timeout', 'throttled'},
        after: (AppCheckRig rig, _Exposure _) => _expectSentinelsSent(rig),
      );
    });

    test('fetch-status-error, with the echoed debug token redacted', () {
      _scenario(
        build: (FakeAsync async) => _debugRig(
          async,
          () => ScriptStep.respond(
            403,
            body: jsonEncode(<String, Object>{
              'error': <String, Object>{
                'code': 403,
                'message':
                    '$_serverSentinel: debug token $_debugSentinel '
                    '(${_debugSentinel.toUpperCase()}) is not registered.',
                'status': 'PERMISSION_DENIED',
              },
            }),
          ),
        ),
        expectedCodes: <String>{'fetch-status-error', 'throttled'},
        after: (AppCheckRig rig, _Exposure exposure) {
          _expectSentinelsSent(rig);
          final FirebaseAppCheckException error = exposure.exceptions
              .firstWhere(
                (FirebaseAppCheckException e) => e.serverMessage != null,
              );
          expect(
            error.serverMessage,
            '$_serverSentinel: debug token <redacted> (<redacted>) is not '
            'registered.',
          );
          expect(error.serverStatus, 'PERMISSION_DENIED');
          expect(rig.logger.text, contains('(HTTP 403, PERMISSION_DENIED)'));
        },
      );
    });

    final Map<String, (ScriptStep Function(), String)> parseErrors =
        <String, (ScriptStep Function(), String)>{
          'a body that is not JSON': (
            () => ScriptStep.respond(
              200,
              body: 'not json: $_tokenSentinel $_debugSentinel',
            ),
            'a body that is not JSON',
          ),
          'no token': (
            () => ScriptStep.respond(
              200,
              body: '{"tokn":"$_tokenSentinel","ttl":"3600s"}',
            ),
            'no token',
          ),
          'an invalid token': (
            () => ScriptStep.respond(
              200,
              body: _tokenBody('$_tokenSentinel with spaces'),
            ),
            'an invalid token',
          ),
          'the debug token as the token': (
            () => ScriptStep.respond(200, body: _tokenBody(_debugSentinel)),
            'an invalid token',
          ),
          'an invalid ttl': (
            () => ScriptStep.respond(
              200,
              body: _tokenBody(_tokenSentinel, ttl: '3.600s'),
            ),
            'an invalid ttl',
          ),
          'an oversized body': (
            () => ScriptStep.respond(
              200,
              body: _tokenBody(_tokenSentinel).padRight(17 * 1024),
            ),
            'an oversized body',
          ),
        };
    parseErrors.forEach((String name, (ScriptStep Function(), String) row) {
      final (ScriptStep Function() step, String problem) = row;
      test('fetch-parse-error: $name', () {
        _scenario(
          build: (FakeAsync async) => _debugRig(async, step),
          expectedCodes: <String>{'fetch-parse-error', 'throttled'},
          after: (AppCheckRig rig, _Exposure exposure) {
            _expectSentinelsSent(rig);
            expect(
              exposure.messages,
              contains('The App Check server answered with $problem.'),
            );
          },
        );
      });
    });

    test('a token in its last minutes comes with the error', () {
      int calls = 0;
      _scenario(
        build: (FakeAsync async) => _debugRig(
          async,
          () => calls++ == 0
              ? ScriptStep.token(_tokenSentinel, ttl: '3600s')
              : ScriptStep.respond(
                  503,
                  body: '{"error":{"message":"$_serverSentinel"}}',
                ),
          autoRefresh: false,
        ),
        before: (FakeAsync async, AppCheckRig rig, _Exposure exposure) {
          exposure.outcome(
            'first getToken',
            _run(async, rig.appCheck.getToken()),
          );
          async.elapse(const Duration(minutes: 57));
        },
        // The failed exchange is reported by the token it falls back to; the calls after it meet
        // the closed gate.
        expectedCodes: <String>{'throttled'},
        after: (AppCheckRig rig, _Exposure exposure) {
          expect(
            exposure.texts.where(
              ((String, String) entry) =>
                  entry.$1 == 'seam getToken result' &&
                  entry.$2.contains('error: FirebaseAppCheckException'),
            ),
            isNotEmpty,
            reason: 'the seam gave the token with the error',
          );
          expect(
            rig.logger.text,
            contains('fetch-status-error (HTTP 503)'),
            reason: 'the exchange in the last minutes failed',
          );
        },
      );
    });

    test('a success, with the store failing and a stored record ignored', () {
      _scenario(
        build: (FakeAsync async) => _debugRig(
          async,
          () => ScriptStep.token(_tokenSentinel),
          store: ScriptedStore(),
        ),
        before: (FakeAsync async, AppCheckRig rig, _Exposure exposure) {
          final ScriptedStore store = rig.scriptedStore;
          store.failures[StoreOp.write] = const _LeakyError('the store write');
          store.failures[StoreOp.update] = const _LeakyError(
            'the store update',
          );
          store.values[recordKey(rig.app)] = jsonEncode(<String, Object>{
            'v': 2,
            'token': _tokenSentinel,
            'issuedAt': fakeWallStart.millisecondsSinceEpoch,
            'ttl': 3600000,
          });
        },
        expectedCodes: const <String>{},
        after: (AppCheckRig rig, _Exposure exposure) {
          _expectSentinelsSent(rig);
          expect(rig.logger.at(AppCheckLogLevel.debug), isNotEmpty);
          expect(rig.logger.at(AppCheckLogLevel.info), isNotEmpty);
          expect(rig.logger.text, contains('App Check token store failed'));
        },
      );
    });

    test('app-check-closed while an exchange waits', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _debugRig(async, ScriptStep.pending);
        final _Exposure exposure = _Exposure();
        final AppCheckTokenProvider seam = rig.appCheck.tokenProvider;
        ({Object? value, Object? error})? public;
        ({Object? value, Object? error})? fromSeam;
        rig.appCheck.getToken().then<void>(
          (AppCheckToken token) => public = (value: token, error: null),
          onError: (Object error) => public = (value: null, error: error),
        );
        seam
            .getToken(forceRefresh: false)
            .then<void>(
              (AppCheckTokenResult result) =>
                  fromSeam = (value: result, error: null),
            );
        async.elapse(const Duration(seconds: 1));
        _run(async, rig.appCheck.close());

        exposure
          ..outcome('waiting getToken', public!)
          ..outcome('waiting seam getToken', fromSeam!);
        _collectObjects(
          rig,
          exposure,
          const <AppCheckToken>[],
          const <AppCheckTokenResult>[],
        );

        expect(exposure.codes, contains('app-check-closed'));
        _expectSentinelsSent(rig);
        exposure.expectClean();
        rig.tearDownInFake(async);
      });
    });

    test('a missing option (StateError)', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          debugToken: _debugSentinel,
          options: FirebaseOptions(apiKey: _apiKeySentinel, appId: fakeAppId),
          fakeTime: async,
          useStore: false,
        );
        final _Exposure exposure = _Exposure();
        _probe(async, rig, exposure);
        _collectObjects(
          rig,
          exposure,
          const <AppCheckToken>[],
          const <AppCheckTokenResult>[],
        );

        expect(exposure.thrown.whereType<StateError>(), isNotEmpty);
        expect(rig.client.requests, isEmpty);
        exposure.expectClean();
        rig.tearDownInFake(async);
      });
    });

    test('a malformed option (ArgumentError)', () {
      final FirebaseApp app = FirebaseApp.withOptions(
        FirebaseOptions(
          apiKey: '$_apiKeySentinel.',
          appId: fakeAppId,
          projectId: fakeProjectId,
        ),
        name: uniqueAppName(),
      );
      addTearDown(app.delete);
      final _Exposure exposure = _Exposure();
      final RecordingLogger logger = RecordingLogger();

      Object? thrown;
      try {
        FirebaseAppCheck(
          app,
          provider: DebugAppCheckProvider(debugToken: _debugSentinel),
          logger: logger.log,
        );
      } on Object catch (error) {
        thrown = error;
      }

      expect(thrown, isA<ArgumentError>());
      exposure.outcome('constructor', (value: null, error: thrown));
      for (final LogLine line in logger.lines) {
        exposure.text('log', line.message);
      }
      exposure.expectClean();
    });
  });

  group('every failure of 5.9, custom provider', () {
    test('provider-error: the callback throws an Exception', () {
      const _LeakyError leak = _LeakyError('the callback');
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          ({required bool limitedUse, required bool forceRefresh}) =>
              Future<AppCheckToken>.error(leak),
        ),
        expectedCodes: <String>{'provider-error', 'throttled'},
        after: (AppCheckRig rig, _Exposure exposure) {
          final FirebaseAppCheckException error = exposure.exceptions
              .firstWhere((FirebaseAppCheckException e) => e.cause != null);
          expect(error.cause, same(leak), reason: 'kept as the cause only');
          expect(error.message, 'The custom App Check provider threw.');
        },
      );
    });

    test('provider-error: the callback throws an Error synchronously', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          ({required bool limitedUse, required bool forceRefresh}) =>
              throw StateError('$_callbackSentinel $_tokenSentinel'),
        ),
        expectedCodes: <String>{'provider-error', 'throttled'},
        after: (AppCheckRig rig, _Exposure exposure) {
          expect(
            exposure.exceptions.where(
              (FirebaseAppCheckException e) => e.cause is StateError,
            ),
            isNotEmpty,
          );
        },
      );
    });

    test('provider-error: an invalid token', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          ({required bool limitedUse, required bool forceRefresh}) async =>
              AppCheckToken(
                token: '$_tokenSentinel with spaces',
                expireTime: fakeWallStart.add(const Duration(hours: 1)),
              ),
        ),
        expectedCodes: <String>{'provider-error'},
        after: (AppCheckRig rig, _Exposure exposure) {
          expect(
            exposure.messages,
            contains(
              'The custom App Check provider returned an invalid token.',
            ),
          );
        },
      );
    });

    test('provider-error: a token that expires within 60 s', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          ({required bool limitedUse, required bool forceRefresh}) async =>
              AppCheckToken(
                token: _tokenSentinel,
                expireTime: fakeWallStart.add(const Duration(seconds: 30)),
              ),
        ),
        expectedCodes: <String>{'provider-error'},
        after: (AppCheckRig rig, _Exposure exposure) {
          expect(
            exposure.messages,
            contains(
              'The custom App Check provider returned a token that expires '
              'within 60 s.',
            ),
          );
        },
      );
    });

    test('provider-error: the token it was asked to replace', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          ({required bool limitedUse, required bool forceRefresh}) async =>
              AppCheckToken(
                token: _tokenSentinel,
                expireTime: fakeWallStart.add(const Duration(hours: 1)),
              ),
        ),
        // Past the forced floor, so the forced call asks the callback again.
        beforeForced: const Duration(seconds: 31),
        expectedCodes: <String>{'provider-error'},
        after: (AppCheckRig rig, _Exposure exposure) {
          expect(
            exposure.messages,
            contains(
              'The custom App Check provider returned the token it was asked '
              'to replace.',
            ),
          );
          expect(rig.logger.at(AppCheckLogLevel.debug), isNotEmpty);
        },
      );
    });

    test('provider-timeout, and a late answer that is kept', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          ({required bool limitedUse, required bool forceRefresh}) =>
              Future<AppCheckToken>.delayed(
                const Duration(seconds: 9),
                () => AppCheckToken(
                  token: _tokenSentinel,
                  expireTime: fakeWallStart.add(const Duration(hours: 2)),
                ),
              ),
        ),
        expectedCodes: <String>{'provider-timeout'},
        after: (AppCheckRig rig, _Exposure exposure) {
          expect(
            exposure.messages,
            contains('The custom App Check provider timed out.'),
          );
        },
      );
    });

    test('provider-timeout, and a callback that never answers', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          ({required bool limitedUse, required bool forceRefresh}) =>
              Completer<AppCheckToken>().future,
        ),
        expectedCodes: <String>{'provider-timeout', 'throttled'},
      );
    });
  });

  group(
    'serverMessage is redacted where the server echoed the debug token',
    () {
      final Map<String, String> echoes = <String, String>{
        'as sent': _debugSentinel,
        'in upper case': _debugSentinel.toUpperCase(),
        'split by a zero-width space (U+200B)': _split('\u200b'),
        'split by a zero-width joiner (U+200D)': _split('\u200d'),
        'split by a soft hyphen (U+00AD)': _split('\u00ad'),
        'split by a word joiner (U+2060)': _split('\u2060'),
        'split by a byte order mark (U+FEFF)': _split('\ufeff'),
        'split by a right-to-left override (U+202E)': _split('\u202e'),
        'split by a left-to-right mark (U+200E)': _split('\u200e'),
        'split by an Arabic letter mark (U+061C)': _split('\u061c'),
        'split by a Mongolian vowel separator (U+180E)': _split('\u180e'),
        'split by a line separator (U+2028)': _split('\u2028'),
        'split by an invisible separator (U+2063)': _split('\u2063'),
        'split by a bell (U+0007)': _split('\u0007'),
        'split by a new line': _split('\n'),
        'split by DEL (U+007F)': _split('\u007f'),
        'split by a C1 control (U+0085)': _split('\u0085'),
        'split in several places': _debugSentinel.split('').join('\u200b'),
      };
      echoes.forEach((String name, String echo) {
        test(name, () async {
          final AppCheckRig rig = AppCheckRig.debug(
            debugToken: _debugSentinel,
            options: _sentinelOptions(),
            useStore: false,
            script: <ScriptStep>[
              ScriptStep.respond(
                400,
                body: jsonEncode(<String, Object>{
                  'error': <String, Object>{
                    'message': 'Unknown debug token "$echo".',
                    'status': 'INVALID_ARGUMENT',
                  },
                }),
              ),
            ],
          );
          addTearDown(rig.tearDown);

          FirebaseAppCheckException? error;
          try {
            await rig.appCheck.getToken();
          } on FirebaseAppCheckException catch (e) {
            error = e;
          }

          expect(error?.code, 'fetch-status-error');
          final String message = error!.serverMessage!;
          expect(message, 'Unknown debug token "<redacted>".');
          for (final String needle in _needles) {
            expect(message.toLowerCase(), isNot(contains(needle)));
          }
        });
      });

      test('a JSON-escaped echo is redacted after decoding', () async {
        final String escaped = _debugSentinel
            .split('')
            .map(
              (String c) =>
                  '\\u${c.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
            )
            .join();
        final AppCheckRig rig = AppCheckRig.debug(
          debugToken: _debugSentinel,
          options: _sentinelOptions(),
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.respond(
              400,
              body: '{"error":{"message":"token $escaped refused"}}',
            ),
          ],
        );
        addTearDown(rig.tearDown);

        FirebaseAppCheckException? error;
        try {
          await rig.appCheck.getToken();
        } on FirebaseAppCheckException catch (e) {
          error = e;
        }

        expect(error?.serverMessage, 'token <redacted> refused');
      });
    },
  );
}

/// The debug sentinel with [separator] inside each of its groups' boundaries and in its middle.
String _split(String separator) =>
    'feed${separator}face-5e17-4e1a-8b${separator}ad-5e171e${separator}15e171';
