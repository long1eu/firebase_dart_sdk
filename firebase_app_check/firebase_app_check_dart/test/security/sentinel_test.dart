// App Check specification v3, §7 and 5.11 rules 7 to 9: no log line, exception text, seam result
// text or object text holds a secret.
//
// Part one is SHARED's case T5b (SHARED §10) on this package's exception type: the HTTP client
// fails with an exception whose text carries the request URL and a marker. Part two provokes
// every failure of 5.9 with sentinel strings as the debug token, the API key, the App Check token,
// the server message and the text of the custom callback's exception, and searches everything a
// caller can print. The sentinels are unpadded random-looking strings, and every 6-character
// window of each one is searched for (in any case), so a part of a secret is caught as well as the
// whole (5.11 rule 7: "or part of one"). Print output is captured and must stay empty, and no store
// write may hold the debug token or the API key. None of them is a real token or key.
//
// Part three does the same for the reCAPTCHA Enterprise provider: the reCAPTCHA token of the page
// is a credential like the debug token, and what a page-defined `grecaptcha` throws is page text.
// Neither may reach a log line, an exception, a seam result, an object text or the store.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_check_dart/src/provider.dart'
    show uncheckedRecaptchaEnterpriseProvider;
import 'package:http/http.dart' as http;
import 'package:secure_flow/secure_flow.dart'
    show RecaptchaFailure, RecaptchaFailureReason, RecaptchaRequest;
import 'package:test/test.dart';

import '../support/fakes.dart';
import '../support/rig.dart';

/// The debug token: a version 4 UUID.
const String _debugSentinel = '9f3c7a1e-4b2d-4e8f-a6c5-1d7b3e9f2a4c';

/// The API key: "A" and 38 more characters, with no padding.
const String _apiKeySentinel = 'AsNtLq7Zw2Xk9Vb4Rm8Ty3Hp6Jd5Gf1Cu0Ne_Yo';

/// The App Check token the server or the callback returns.
const String _tokenSentinel = 'Tk7qXz2Lw9Rv4Pn8Hs3Jm';

/// The text of the server's error message.
const String _serverSentinel = 'Sm5vQ8xW2kZ7rT4yN9pL';

/// The text of the custom callback's exception.
const String _callbackSentinel = 'Cb3hY7nQ2wX9zK5rV8mT';

/// The marker in the text of the client's exception (T5b).
const String _markerSentinel = 'Mk4tB9xQ7wZ2jF6d';

/// The reCAPTCHA token the presenter returns.
const String _recaptchaSentinel = 'Rc6uD3jW8eF1oA7iG4bS9yH2xM5kP0qV';

/// The text of what the presenter (a page-defined `grecaptcha`) throws.
const String _pageSentinel = 'Pg2fU6cJ9aE4oW7i';

/// The reCAPTCHA site key. It is public, and still no text of the package repeats it.
const String _siteKeySentinel = '6LSk3nV7dZ1qY9tB5hX2mC8wJ4rF0gUe';

const List<String> _sentinels = <String>[
  _debugSentinel,
  _apiKeySentinel,
  _tokenSentinel,
  _serverSentinel,
  _callbackSentinel,
  _markerSentinel,
  _recaptchaSentinel,
  _pageSentinel,
  _siteKeySentinel,
];

/// The window length: a part of a secret this long is a leak.
const int _window = 6;

/// Every [_window]-character window of each of [secrets], in lower case.
List<String> _windowsOf(List<String> secrets) {
  final Set<String> windows = <String>{};
  for (final String secret in secrets) {
    final String lower = secret.toLowerCase();
    for (int start = 0; start + _window <= lower.length; start++) {
      windows.add(lower.substring(start, start + _window));
    }
  }
  return windows.toList();
}

/// What no printable text may contain, compared in lower case.
final List<String> _needles = _windowsOf(_sentinels);

/// What no store write may contain: the debug token, the API key, the reCAPTCHA token, the page
/// text and the site key. (The store keeps the App Check token by design.)
final List<String> _storeNeedles = _windowsOf(<String>[
  _debugSentinel,
  _apiKeySentinel,
  _recaptchaSentinel,
  _pageSentinel,
  _siteKeySentinel,
]);

/// The labels of [texts] that hold one of [needles], with the needle.
List<String> _hits(Iterable<(String, String)> texts, List<String> needles) {
  final List<String> hits = <String>[];
  for (final (String label, String value) in texts) {
    final String lower = value.toLowerCase();
    for (final String needle in needles) {
      if (lower.contains(needle)) {
        hits.add('$label holds "$needle": $value');
      }
    }
  }
  return hits;
}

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

/// An exception whose text quotes the reCAPTCHA token and page text, as a page-defined
/// `grecaptcha` could throw.
final class _LeakyPageError implements Exception {
  const _LeakyPageError();

  @override
  String toString() =>
      '_LeakyPageError: $_pageSentinel $_recaptchaSentinel $_siteKeySentinel '
      'key=$_apiKeySentinel';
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
    if (value is AppCheckToken) {
      _token('$label value token', value.token);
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

  /// Records [token], the text of a token a caller receives, unless it is the App Check token
  /// sentinel itself: a token the provider legitimately issued is the one value that may be it.
  void _token(String label, String token) {
    if (token != _tokenSentinel) {
      text(label, token);
    }
  }

  void _result(String label, AppCheckTokenResult result) {
    text('$label result', '$result');
    _token('$label result token', result.token);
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
    expect(_hits(texts, _needles), isEmpty);
  }
}

/// Fails when a store call or a stored value holds the debug token or the API key, or a part of
/// either.
void _expectStoreClean(KeyValueStore? store) {
  if (store is! ScriptedStore) {
    return;
  }
  expect(
    _hits(<(String, String)>[
      for (final StoreCall call in store.calls)
        if (call.value != null)
          ('store ${call.op.name} ${call.key}', call.value!),
      for (final MapEntry<String, String> entry in store.values.entries)
        ('stored ${entry.key}', entry.value),
    ], _storeNeedles),
    isEmpty,
  );
}

ZoneSpecification _capturing(List<String> printed) => ZoneSpecification(
  print: (Zone _, ZoneDelegate _, Zone _, String line) => printed.add(line),
);

/// Runs [body] with `print` captured, then fails when anything was printed.
void _withoutPrint(void Function() body) {
  final List<String> printed = <String>[];
  runZoned(body, zoneSpecification: _capturing(printed));
  expect(printed, isEmpty, reason: 'the package printed');
}

/// Runs [body] to its end with `print` captured, then fails when anything was printed.
Future<void> _withoutPrintAsync(Future<void> Function() body) async {
  final List<String> printed = <String>[];
  await runZoned(body, zoneSpecification: _capturing(printed));
  expect(printed, isEmpty, reason: 'the package printed');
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
    exposure
      ..text('onTokenChange', '$token')
      .._token('onTokenChange token', token.token);
  }
  for (final AppCheckTokenResult result in seamEvents) {
    exposure
      ..text('seam onTokenChanged', '$result')
      .._token('seam onTokenChanged token', result.token);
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
  _withoutPrint(
    () => fakeAsync((FakeAsync async) {
      final AppCheckRig rig = build(async);
      final List<AppCheckToken> events = <AppCheckToken>[];
      final List<AppCheckTokenResult> seamEvents = <AppCheckTokenResult>[];
      rig.appCheck.onTokenChange.listen(events.add);
      rig.appCheck.tokenProvider.onTokenChanged.listen(seamEvents.add);
      final _Exposure exposure = _Exposure();

      before?.call(async, rig, exposure);
      _probe(async, rig, exposure, beforeForced: beforeForced);
      _collectObjects(rig, exposure, events, seamEvents);

      expect(exposure.codes, containsAll(expectedCodes));
      expect(
        exposure.thrown.whereType<StateError>(),
        isNotEmpty,
        reason: 'the calls after close',
      );
      expect(rig.logger.at(AppCheckLogLevel.warning), isNotEmpty);
      after?.call(rig, exposure);
      exposure.expectClean();
      _expectStoreClean(rig.store);
      rig.tearDownInFake(async);
    }),
  );
}

/// A debug rig with the sentinel debug token and API key, a [ScriptedStore] unless [store] is
/// given, and [steps] copies of [step] in its script.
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
  store: store ?? ScriptedStore(),
  autoRefresh: autoRefresh,
  script: <ScriptStep>[for (int i = 0; i < steps; i++) step()],
);

/// The sentinels did reach the request: the debug token in the body, the API key in the header.
void _expectSentinelsSent(AppCheckRig rig) {
  expect(rig.client.requests, isNotEmpty);
  expect(rig.client.bodyOf(0), contains(_debugSentinel));
  expect(rig.client.requests.first.headers['X-Goog-Api-Key'], _apiKeySentinel);
}

/// Every "request failed" line (L3) of [rig] is the exact text for [code], with no HTTP status;
/// there is at least one. The type or text of a cause never reaches the log.
void _expectExactRequestFailedLines(AppCheckRig rig, String code) {
  final List<String> lines = <String>[
    for (final String line in rig.logger.messages)
      if (line.startsWith('App Check token request failed')) line,
  ];
  expect(lines, isNotEmpty, reason: 'L3 was written');
  final RegExp exact = RegExp(
    '^App Check token request failed for app ${RegExp.escape(rig.app.name)}: '
    '${RegExp.escape(code)}; next attempt in [0-9]+ s\\.\$',
  );
  for (final String line in lines) {
    expect(line, matches(exact));
  }
  for (final String line in rig.logger.messages) {
    expect(line, isNot(contains('Exception')), reason: 'no cause type');
    expect(line, isNot(contains('Error')), reason: 'no cause type');
    expect(line, isNot(contains('_Leaky')), reason: 'no cause type');
  }
}

/// A reCAPTCHA Enterprise rig with the sentinel site key and API key and a [ScriptedStore]. Its
/// presenter answers with [answer], or with the reCAPTCHA sentinel; its script is [steps] copies
/// of [step].
AppCheckRig _recaptchaRig(
  FakeAsync async, {
  required ScriptStep Function() step,
  Future<String> Function(RecaptchaRequest request)? answer,
  int steps = 8,
}) => AppCheckRig.recaptcha(
  siteKey: _siteKeySentinel,
  presenter: FakeRecaptchaPresenter(answer ?? (_) async => _recaptchaSentinel),
  options: _sentinelOptions(),
  fakeTime: async,
  store: ScriptedStore(),
  script: <ScriptStep>[for (int i = 0; i < steps; i++) step()],
);

/// The sentinels did reach the request: the reCAPTCHA token in the body, the API key in the
/// header; the site key went to the presenter only.
void _expectRecaptchaSent(AppCheckRig rig) {
  expect(rig.client.requests, isNotEmpty);
  expect(
    rig.client.jsonOf(0)['recaptcha_enterprise_token'],
    _recaptchaSentinel,
  );
  expect(rig.client.bodyOf(0), isNot(contains(_siteKeySentinel)));
  expect(rig.client.requests.first.headers['X-Goog-Api-Key'], _apiKeySentinel);
  expect(rig.presenter!.requests.first.siteKey, _siteKeySentinel);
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
  test('the sentinels are unpadded and valid where they must be', () {
    expect(_apiKeySentinel, hasLength(39));
    expect(_apiKeySentinel, matches(RegExp(r'^A[A-Za-z0-9_-]{38}$')));
    expect(
      DebugAppCheckProvider(debugToken: _debugSentinel),
      isA<DebugAppCheckProvider>(),
    );
    for (final String sentinel in _sentinels) {
      expect(sentinel, isNot(matches(RegExp(r'(.)\1\1'))), reason: sentinel);
    }
  });

  test('the leak check finds every 6-character part of every sentinel', () {
    for (final String sentinel in _sentinels) {
      for (int start = 0; start + _window <= sentinel.length; start++) {
        final String part = sentinel.substring(start, start + _window);
        for (final String leak in <String>[part, part.toUpperCase()]) {
          final _Exposure exposure = _Exposure()..text('planted', 'x${leak}y');
          expect(
            exposure.expectClean,
            throwsA(isA<TestFailure>()),
            reason: leak,
          );
        }
      }
      final String short = sentinel.substring(0, _window - 1);
      expect(
        (_Exposure()..text('short', short)).expectClean,
        returnsNormally,
        reason: 'five characters are not a leak',
      );
    }
    expect(
      () => _expectStoreClean(
        ScriptedStore(<String, String>{
          'k': 'a${_debugSentinel.substring(9, 15)}b',
        }),
      ),
      throwsA(isA<TestFailure>()),
    );
  });

  test('the fixed texts hold no needle (the windows give no false alarm)', () {
    final List<(String, String)> texts = <(String, String)>[
      for (final AppCheckErrorCode code in AppCheckErrorCode.values)
        ('code', code.code),
      ('placeholder', AppCheckTokenResult.placeholderToken),
      ('wall', fakeWallStart.add(const Duration(hours: 1)).toIso8601String()),
      ('app id', fakeAppId),
      ('project id', fakeProjectId),
    ];
    expect(_hits(texts, _needles), isEmpty);
  });

  group('toString, exactly', () {
    final DateTime issued = DateTime.utc(2026);
    final SessionToken session = SessionToken(
      token: _tokenSentinel,
      issuedWall: issued,
      issuedMono: const Duration(minutes: 3),
      ttl: const Duration(hours: 1),
    );

    test('AppCheckToken', () {
      expect(
        '${AppCheckToken(token: _tokenSentinel, expireTime: issued.add(const Duration(hours: 1)))}',
        'AppCheckToken(<redacted>, expireTime: 2026-01-01T01:00:00.000Z)',
      );
    });

    test('AppCheckToken with a local expireTime prints it in UTC', () {
      final DateTime local = DateTime.utc(2026, 1, 1, 1).toLocal();
      expect(
        '${AppCheckToken(token: _tokenSentinel, expireTime: local)}',
        'AppCheckToken(<redacted>, expireTime: 2026-01-01T01:00:00.000Z)',
      );
    });

    test('SessionToken', () {
      expect(
        '$session',
        'SessionToken(<redacted>, issued: 2026-01-01T00:00:00.000Z, ttl: 3600 s)',
      );
    });

    test('TokenEvent', () {
      expect(
        '${TokenEvent(session, TokenOrigin.exchange, announce: true)}',
        'TokenEvent(SessionToken(<redacted>, issued: 2026-01-01T00:00:00.000Z, '
            'ttl: 3600 s), exchange, announce: true)',
      );
      expect(
        '${TokenEvent(session, TokenOrigin.load, announce: false)}',
        'TokenEvent(SessionToken(<redacted>, issued: 2026-01-01T00:00:00.000Z, '
            'ttl: 3600 s), load, announce: false)',
      );
    });

    test('FirebaseAppCheckException with every field set', () {
      final FirebaseAppCheckException error = FirebaseAppCheckException(
        code: 'fetch-status-error',
        message: 'The App Check server refused the token request.',
        httpStatus: 403,
        serverStatus: 'PERMISSION_DENIED',
        serverMessage: _serverSentinel,
        retryAfter: issued,
        cause: const _LeakyError('a cause'),
      );
      expect(
        '$error',
        '[firebase_app_check/fetch-status-error] The App Check server refused '
            'the token request. (HTTP 403)',
      );
    });

    test('FirebaseAppCheckException without a status', () {
      const FirebaseAppCheckException error = FirebaseAppCheckException(
        code: 'provider-error',
        message: 'The custom App Check provider threw.',
        cause: _LeakyError('a cause'),
      );
      expect(
        '$error',
        '[firebase_app_check/provider-error] The custom App Check provider '
            'threw.',
      );
    });

    test('AppCheckTokenResult', () {
      expect(
        '${const AppCheckTokenResult(_tokenSentinel)}',
        'AppCheckTokenResult(token: <redacted>)',
      );
      expect(
        '${AppCheckTokenResult(_tokenSentinel, error: StateError(_tokenSentinel))}',
        'AppCheckTokenResult(token: <redacted>, error: StateError)',
      );
    });
  });

  group('T5b: the client fails with its URL and a marker in its text', () {
    const String marker = _markerSentinel;
    final Map<String, Object> failures = <String, Object>{
      'an http.ClientException': http.ClientException(
        'Connection failed for $_exchangeUrl?key=$_apiKeySentinel ($marker)',
        _exchangeUrl,
      ),
      'another exception': const _LeakyError(marker),
      'an Error': StateError('$marker at $_exchangeUrl'),
    };
    failures.forEach((String name, Object failure) {
      test(
        name,
        () => _withoutPrintAsync(() async {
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
          // The one exchange of the session gate failed: exactly one L3 line, the first window.
          expect(
            rig.logger.messages.where(
              (String line) =>
                  line.startsWith('App Check token request failed'),
            ),
            <String>[
              'App Check token request failed for app ${rig.app.name}: '
                  'fetch-network-error; next attempt in 1 s.',
            ],
          );
          _expectExactRequestFailedLines(rig, 'fetch-network-error');
          exposure.expectClean();
        }),
      );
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
        after: (AppCheckRig rig, _Exposure _) {
          _expectSentinelsSent(rig);
          _expectExactRequestFailedLines(rig, 'fetch-network-error');
        },
      );
    });

    test('fetch-timeout', () {
      _scenario(
        build: (FakeAsync async) => _debugRig(async, ScriptStep.pending),
        expectedCodes: <String>{'fetch-timeout', 'throttled'},
        after: (AppCheckRig rig, _Exposure _) {
          _expectSentinelsSent(rig);
          _expectExactRequestFailedLines(rig, 'fetch-timeout');
        },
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
          'the debug token inside a longer token': (
            () => ScriptStep.respond(
              200,
              body: _tokenBody('eyJ.${_debugSentinel.toUpperCase()}.sig'),
            ),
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
          expect(
            rig.scriptedStore.values.values.join(),
            contains(_tokenSentinel),
            reason: 'the store received a write, so its check saw one',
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
      _withoutPrint(
        () => fakeAsync((FakeAsync async) {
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
          _expectStoreClean(rig.store);
          rig.tearDownInFake(async);
        }),
      );
    });

    test('a missing option (ArgumentError at construction)', () {
      _withoutPrint(
        () => fakeAsync((FakeAsync async) {
          final _Exposure exposure = _Exposure();
          Object? thrown;
          try {
            AppCheckRig.debug(
              debugToken: _debugSentinel,
              options: FirebaseOptions(
                apiKey: _apiKeySentinel,
                appId: fakeAppId,
              ),
              fakeTime: async,
              useStore: false,
            );
          } on Object catch (error) {
            thrown = error;
          }
          expect(thrown, isA<ArgumentError>());
          exposure.outcome('construction', (value: null, error: thrown));
          exposure.expectClean();
        }),
      );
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

  group('every failure of 5.9, reCAPTCHA Enterprise provider', () {
    test('the reCAPTCHA sentinel is a token the provider accepts', () {
      expect(_recaptchaSentinel, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
      _scenario(
        build: (FakeAsync async) =>
            _recaptchaRig(async, step: () => ScriptStep.token(_tokenSentinel)),
        before: (FakeAsync async, AppCheckRig rig, _Exposure exposure) {
          final ScriptedStore store = rig.scriptedStore;
          store.failures[StoreOp.write] = const _LeakyError('the store write');
          store.failures[StoreOp.update] = const _LeakyError(
            'the store update',
          );
        },
        expectedCodes: const <String>{},
        after: (AppCheckRig rig, _Exposure exposure) {
          _expectRecaptchaSent(rig);
          expect(rig.logger.text, contains('App Check token store failed'));
        },
      );
    });

    test('a success: the store gets the App Check token and nothing of the '
        'reCAPTCHA token', () {
      _withoutPrint(
        () => fakeAsync((FakeAsync async) {
          final AppCheckRig rig = _recaptchaRig(
            async,
            step: () => ScriptStep.token(_tokenSentinel),
          );
          final _Exposure exposure = _Exposure()
            ..outcome('getToken', _run(async, rig.appCheck.getToken()))
            ..outcome(
              'getLimitedUseToken',
              _run(async, rig.appCheck.getLimitedUseToken()),
            );
          async.elapse(const Duration(seconds: 1));
          _collectObjects(
            rig,
            exposure,
            const <AppCheckToken>[],
            const <AppCheckTokenResult>[],
          );
          _expectRecaptchaSent(rig);
          expect(
            rig.scriptedStore.values.values.join(),
            contains(_tokenSentinel),
            reason: 'the store received a write, so its check saw one',
          );
          exposure.expectClean();
          _expectStoreClean(rig.store);
          rig.tearDownInFake(async);
        }),
      );
    });

    test('fetch-network-error', () {
      _scenario(
        build: (FakeAsync async) => _recaptchaRig(
          async,
          step: () => ScriptStep.fail(const _LeakyError('the client')),
        ),
        expectedCodes: <String>{'fetch-network-error', 'throttled'},
        after: (AppCheckRig rig, _Exposure _) {
          _expectRecaptchaSent(rig);
          _expectExactRequestFailedLines(rig, 'fetch-network-error');
        },
      );
    });

    test('fetch-timeout', () {
      _scenario(
        build: (FakeAsync async) =>
            _recaptchaRig(async, step: ScriptStep.pending),
        expectedCodes: <String>{'fetch-timeout', 'throttled'},
        after: (AppCheckRig rig, _Exposure _) {
          _expectRecaptchaSent(rig);
          _expectExactRequestFailedLines(rig, 'fetch-timeout');
        },
      );
    });

    test('fetch-status-error, with the echoed reCAPTCHA token redacted', () {
      _scenario(
        build: (FakeAsync async) => _recaptchaRig(
          async,
          step: () => ScriptStep.respond(
            403,
            body: jsonEncode(<String, Object>{
              'error': <String, Object>{
                'code': 403,
                'message':
                    '$_serverSentinel: token $_recaptchaSentinel '
                    '(${_recaptchaSentinel.toUpperCase()}) has a low score.',
                'status': 'PERMISSION_DENIED',
              },
            }),
          ),
        ),
        expectedCodes: <String>{'fetch-status-error', 'throttled'},
        after: (AppCheckRig rig, _Exposure exposure) {
          _expectRecaptchaSent(rig);
          final FirebaseAppCheckException error = exposure.exceptions
              .firstWhere(
                (FirebaseAppCheckException e) => e.serverMessage != null,
              );
          expect(
            error.serverMessage,
            '$_serverSentinel: token <redacted> (<redacted>) has a low score.',
          );
          expect(rig.logger.text, contains('(HTTP 403, PERMISSION_DENIED)'));
        },
      );
    });

    final Map<String, (ScriptStep Function(), String)> parseErrors =
        <String, (ScriptStep Function(), String)>{
          'a body that is not JSON': (
            () => ScriptStep.respond(
              200,
              body: 'not json: $_tokenSentinel $_recaptchaSentinel',
            ),
            'a body that is not JSON',
          ),
          'the reCAPTCHA token as the token': (
            () => ScriptStep.respond(200, body: _tokenBody(_recaptchaSentinel)),
            'an invalid token',
          ),
          'the reCAPTCHA token inside a longer token': (
            () => ScriptStep.respond(
              200,
              body: _tokenBody('eyJ.${_recaptchaSentinel.toUpperCase()}.sig'),
            ),
            'an invalid token',
          ),
          'an oversized body': (
            () => ScriptStep.respond(
              200,
              body: _tokenBody(_recaptchaSentinel).padRight(17 * 1024),
            ),
            'an oversized body',
          ),
        };
    parseErrors.forEach((String name, (ScriptStep Function(), String) row) {
      final (ScriptStep Function() step, String problem) = row;
      test('fetch-parse-error: $name', () {
        _scenario(
          build: (FakeAsync async) => _recaptchaRig(async, step: step),
          expectedCodes: <String>{'fetch-parse-error', 'throttled'},
          after: (AppCheckRig rig, _Exposure exposure) {
            _expectRecaptchaSent(rig);
            expect(
              exposure.messages,
              contains('The App Check server answered with $problem.'),
            );
          },
        );
      });
    });

    // What the presenter (the page) can do instead of giving a usable token. Whatever it throws
    // quotes every secret; nothing of it may be kept.
    final Map<String, Future<String> Function(RecaptchaRequest)> stepFailures =
        <String, Future<String> Function(RecaptchaRequest)>{
          for (final RecaptchaFailureReason reason
              in RecaptchaFailureReason.values)
            'a RecaptchaFailure (${reason.name})': (_) async =>
                throw RecaptchaFailure(
                  reason,
                  'page text $_pageSentinel $_recaptchaSentinel '
                  'key=$_apiKeySentinel',
                ),
          'an Exception': (_) async => throw const _LeakyPageError(),
          'an Error thrown before a future exists': (_) =>
              throw StateError('$_pageSentinel $_recaptchaSentinel'),
          'something that is not an Exception or Error':
              // ignore: only_throw_errors
              (_) async => throw '$_pageSentinel $_recaptchaSentinel',
          'an empty token': (_) async => '',
          'a token over 16 KiB': (_) async => _recaptchaSentinel * 600,
          'a check that never answers': (_) => Completer<String>().future,
        };
    stepFailures.forEach((
      String name,
      Future<String> Function(RecaptchaRequest) answer,
    ) {
      test('recaptcha-error: $name', () {
        _scenario(
          build: (FakeAsync async) => _recaptchaRig(
            async,
            answer: answer,
            step: () => ScriptStep.token(_tokenSentinel),
          ),
          expectedCodes: <String>{'recaptcha-error', 'throttled'},
          after: (AppCheckRig rig, _Exposure exposure) {
            expect(rig.client.requests, isEmpty, reason: 'nothing was sent');
            expect(rig.presenter!.requests, isNotEmpty);
            for (final FirebaseAppCheckException error in exposure.exceptions) {
              expect(error.cause, isNull, reason: 'no cause is kept');
              expect(error.serverMessage, isNull);
            }
            expect(
              exposure.messages.where(
                (String m) => m.startsWith('The App Check reCAPTCHA provider '),
              ),
              isNotEmpty,
            );
            _expectExactRequestFailedLines(rig, 'recaptcha-error');
          },
        );
      });
    });

    test('recaptcha-error: the time ends, and the late token goes nowhere', () {
      _withoutPrint(
        () => fakeAsync((FakeAsync async) {
          final Completer<String> check = Completer<String>();
          final AppCheckRig rig = _recaptchaRig(
            async,
            answer: (_) => check.future,
            step: () => ScriptStep.token(_tokenSentinel),
          );
          final List<AppCheckToken> events = <AppCheckToken>[];
          final List<AppCheckTokenResult> seamEvents = <AppCheckTokenResult>[];
          rig.appCheck.onTokenChange.listen(events.add);
          rig.appCheck.tokenProvider.onTokenChanged.listen(seamEvents.add);
          final _Exposure exposure = _Exposure()
            ..outcome('getToken', _run(async, rig.appCheck.getToken()));
          check.complete(_recaptchaSentinel);
          async.elapse(const Duration(seconds: 30));
          expect(rig.client.requests, isEmpty, reason: 'the late token');
          expect(events, isEmpty);
          // The next request is a new check, and its token is exchanged.
          exposure.outcome(
            'seam getToken',
            _run(
              async,
              rig.appCheck.tokenProvider.getToken(forceRefresh: false),
            ),
          );
          _collectObjects(rig, exposure, events, seamEvents);

          expect(exposure.codes, contains('recaptcha-error'));
          exposure.expectClean();
          _expectStoreClean(rig.store);
          rig.tearDownInFake(async);
        }),
      );
    });

    test('app-check-closed while the check or the exchange waits', () {
      for (final bool duringCheck in <bool>[true, false]) {
        _withoutPrint(
          () => fakeAsync((FakeAsync async) {
            final Completer<String> check = Completer<String>();
            final AppCheckRig rig = _recaptchaRig(
              async,
              answer: duringCheck ? (_) => check.future : null,
              step: ScriptStep.pending,
            );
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
            if (duringCheck) {
              check.complete(_recaptchaSentinel);
              async.elapse(const Duration(seconds: 10));
            }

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
            if (duringCheck) {
              expect(rig.client.requests, isEmpty);
            } else {
              _expectRecaptchaSent(rig);
            }
            exposure.expectClean();
            _expectStoreClean(rig.store);
            rig.tearDownInFake(async);
          }),
        );
      }
    });

    test('a malformed site key (ArgumentError) and the provider text', () {
      const String badKey = 'Bk8 $_pageSentinel<script>';
      final _Exposure exposure = _Exposure();
      try {
        uncheckedRecaptchaEnterpriseProvider(badKey);
        fail('expected an ArgumentError');
      } on ArgumentError catch (error) {
        exposure.outcome('constructor', (value: null, error: error));
      }
      exposure
        ..text(
          'provider',
          '${uncheckedRecaptchaEnterpriseProvider(_siteKeySentinel)}',
        )
        ..expectClean();
    });
  });

  group('every failure of 5.9, custom provider', () {
    test('provider-error: the callback throws an Exception', () {
      const _LeakyError leak = _LeakyError('the callback');
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          (AppCheckTokenRequest request) => Future<AppCheckToken>.error(leak),
        ),
        expectedCodes: <String>{'provider-error', 'throttled'},
        after: (AppCheckRig rig, _Exposure exposure) {
          final FirebaseAppCheckException error = exposure.exceptions
              .firstWhere((FirebaseAppCheckException e) => e.cause != null);
          expect(error.cause, same(leak), reason: 'kept as the cause only');
          expect(error.message, 'The custom App Check provider threw.');
          _expectExactRequestFailedLines(rig, 'provider-error');
        },
      );
    });

    test('provider-error: the callback throws an Error synchronously', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          (AppCheckTokenRequest request) =>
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
          _expectExactRequestFailedLines(rig, 'provider-error');
        },
      );
    });

    test('provider-error: an invalid token', () {
      _scenario(
        build: (FakeAsync async) => _customRig(
          async,
          (AppCheckTokenRequest request) async => AppCheckToken(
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
          (AppCheckTokenRequest request) async => AppCheckToken(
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
          (AppCheckTokenRequest request) async => AppCheckToken(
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
          (AppCheckTokenRequest request) => Future<AppCheckToken>.delayed(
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
          (AppCheckTokenRequest request) => Completer<AppCheckToken>().future,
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
          expect(
            _hits(<(String, String)>[('serverMessage', message)], _needles),
            isEmpty,
          );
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

/// The debug sentinel with [separator] after its 4th, 21st and 30th characters.
String _split(String separator) =>
    '${_debugSentinel.substring(0, 4)}$separator'
    '${_debugSentinel.substring(4, 21)}$separator'
    '${_debugSentinel.substring(21, 30)}$separator'
    '${_debugSentinel.substring(30)}';
