// The reCAPTCHA Enterprise provider with a presenter of the test in place of the page: the
// refusal off the web, the request of the exchange, every failure of the reCAPTCHA step and its
// gate class, the one deadline, independent checks, close, and what happens to the reCAPTCHA
// token in errors. Nothing here touches a page or the network, so the file runs on the VM and in
// a browser; test/browser/recaptcha_enterprise_test.dart runs the provider against a fake
// `window.grecaptcha`.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/provider.dart'
    show uncheckedRecaptchaEnterpriseProvider;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:secure_flow/secure_flow.dart'
    show
        RecaptchaFailure,
        RecaptchaFailureReason,
        RecaptchaKind,
        RecaptchaRequest;
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _expectedPath =
    '/v1/projects/$fakeProjectId/apps/$fakeAppId:exchangeRecaptchaEnterpriseToken';

const String _prefix = 'The App Check reCAPTCHA provider ';
const String _scriptLoad = '${_prefix}could not load the reCAPTCHA script.';
const String _loadTimeout =
    '${_prefix}did not get the reCAPTCHA script in time.';
const String _widget = '${_prefix}could not make a reCAPTCHA token.';
const String _noToken = '${_prefix}got no usable reCAPTCHA token.';
const String _timeout = '${_prefix}did not get a reCAPTCHA token in time.';

/// The exception [call] throws; fails the test when it completes or throws anything else.
Future<FirebaseAppCheckException> _failureOf(Future<Object?> call) async {
  try {
    await call;
  } on FirebaseAppCheckException catch (error) {
    return error;
  }
  fail('expected a FirebaseAppCheckException');
}

/// A reCAPTCHA rig without a store and without auto-refresh; torn down after the test.
AppCheckRig _rig({
  List<ScriptStep> script = const <ScriptStep>[],
  FakeRecaptchaPresenter? presenter,
}) {
  final AppCheckRig rig = AppCheckRig.recaptcha(
    script: script,
    presenter: presenter,
    useStore: false,
    autoRefresh: false,
  );
  addTearDown(rig.tearDown);
  return rig;
}

/// The same inside `fakeAsync`: its clocks follow [async]. Call `tearDownInFake` at the end.
AppCheckRig _fakeRig(
  FakeAsync async, {
  List<ScriptStep> script = const <ScriptStep>[],
  FakeRecaptchaPresenter? presenter,
}) => AppCheckRig.recaptcha(
  script: script,
  presenter: presenter,
  fakeTime: async,
  useStore: false,
  autoRefresh: false,
);

/// What a call ended with, once it has: the value or the error.
final class _Outcome {
  _Outcome(Future<Object?> call) {
    call.then<void>(
      (Object? value) => this.value = value,
      onError: (Object error) => this.error = error,
    );
  }

  Object? value;
  Object? error;

  bool get isDone => value != null || error != null;

  FirebaseAppCheckException get failure => error! as FirebaseAppCheckException;
}

String _statusBody(String status, String message) =>
    jsonEncode(<String, Object>{
      'error': <String, Object>{
        'code': 403,
        'status': status,
        'message': message,
      },
    });

void main() {
  group('construction', () {
    test('off the web the constructor throws an UnsupportedError that names '
        'the providers that work there', () {
      expect(
        () => RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
        throwsA(
          isA<UnsupportedError>().having(
            (UnsupportedError e) => e.message,
            'message',
            allOf(
              contains('web page'),
              contains('DebugAppCheckProvider'),
              contains('CustomAppCheckProvider'),
              isNot(contains(fakeSiteKey)),
            ),
          ),
        ),
      );
      // The platform comes first: a malformed key changes nothing off the web.
      expect(
        () => RecaptchaEnterpriseAppCheckProvider(siteKey: 'not a key'),
        throwsUnsupportedError,
      );
    }, testOn: 'vm');

    test('a malformed site key is an ArgumentError without the value', () {
      for (final String bad in <String>[
        '',
        'not a key',
        'key<script>',
        'k' * 101,
      ]) {
        expect(
          () => uncheckedRecaptchaEnterpriseProvider(bad),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '$e',
              'text',
              bad.isEmpty ? anything : isNot(contains(bad)),
            ),
          ),
          reason: 'length ${bad.length}',
        );
      }
    });

    test('toString prints the class name only', () {
      expect(
        uncheckedRecaptchaEnterpriseProvider(fakeSiteKey).toString(),
        'RecaptchaEnterpriseAppCheckProvider',
      );
    });

    for (final (String, FirebaseOptions) c in <(String, FirebaseOptions)>[
      (
        'apiKey',
        const FirebaseOptions(
          apiKey: '',
          appId: fakeAppId,
          projectId: fakeProjectId,
        ),
      ),
      // No row for an empty appId: FirebaseOptions asserts against it, so no app with one
      // reaches App Check.
      ('projectId', FirebaseOptions(apiKey: fakeApiKey, appId: fakeAppId)),
    ]) {
      test('a missing ${c.$1} is an ArgumentError at construction', () async {
        final FakeRecaptchaPresenter presenter = FakeRecaptchaPresenter();
        final FirebaseApp app = FirebaseApp.withOptions(
          c.$2,
          name: uniqueAppName(),
        );
        addTearDown(app.delete);
        expect(
          () => FirebaseAppCheck.test(
            app,
            provider: uncheckedRecaptchaEnterpriseProvider(fakeSiteKey),
            httpClient: ScriptedClient(),
            recaptchaPresenter: presenter,
          ),
          throwsA(
            isA<ArgumentError>()
                .having(
                  (ArgumentError e) => e.name,
                  'name',
                  'FirebaseOptions.${c.$1}',
                )
                .having(
                  (ArgumentError e) => e.message,
                  'message',
                  'is missing; this App Check provider needs it.',
                ),
          ),
        );
        expect(presenter.requests, isEmpty);
        expect(app.appCheckProvider, isNull);
      });
    }

    test('nothing is asked of the presenter before the first token', () async {
      final AppCheckRig rig = _rig();
      await Future<void>.delayed(Duration.zero);
      expect(rig.presenter!.requests, isEmpty);
      expect(rig.client.requests, isEmpty);
    });

    test('a provider that got past the constructor off the web gets no token: '
        'the presenter of such a program throws', () async {
      final ScriptedClient client = ScriptedClient(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ]);
      final FirebaseApp app = FirebaseApp.withOptions(
        fakeOptions(),
        name: uniqueAppName(),
      );
      // No presenter of the test: the instance makes its own, as in an application.
      final FirebaseAppCheck appCheck = FirebaseAppCheck.test(
        app,
        provider: uncheckedRecaptchaEnterpriseProvider(fakeSiteKey),
        httpClient: client,
        autoRefresh: false,
      );
      addTearDown(app.delete);
      final FirebaseAppCheckException error = await _failureOf(
        appCheck.getToken(),
      );
      expect(error.code, 'recaptcha-error');
      expect(error.message, _widget);
      expect(error.cause, isNull);
      expect(client.requests, isEmpty, reason: 'nothing was exchanged');
    }, testOn: 'vm');
  });

  group('the request', () {
    test('a session token: POST, the Enterprise method, the token in the '
        'body, the key in the header and not in the address', () async {
      final AppCheckRig rig = _rig(
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
      );
      final AppCheckToken token = await rig.appCheck.getToken();
      expect(token.token, fakeAppCheckToken);

      final http.BaseRequest request = rig.client.requests.single;
      expect(request.method, 'POST');
      expect(request.url.scheme, 'https');
      expect(request.url.host, 'firebaseappcheck.googleapis.com');
      expect(request.url.path, _expectedPath);
      expect(request.url.hasQuery, isFalse, reason: 'no ?key=');
      expect(
        request.headers.keys.map((String k) => k.toLowerCase()).toSet(),
        <String>{'content-type', 'x-goog-api-key'},
      );
      expect(request.headers['X-Goog-Api-Key'], fakeApiKey);
      expect(request.followRedirects, isFalse);
      expect(rig.client.jsonOf(0), <String, Object?>{
        'recaptcha_enterprise_token': rig.presenter!.tokens.single,
      });
    });

    test('a limited-use token adds limited_use', () async {
      final AppCheckRig rig = _rig(
        script: <ScriptStep>[ScriptStep.token('fake-limited-use-token')],
      );
      final AppCheckToken token = await rig.appCheck.getLimitedUseToken();
      expect(token.token, 'fake-limited-use-token');
      expect(rig.client.requests.single.url.path, _expectedPath);
      expect(rig.client.jsonOf(0), <String, Object?>{
        'recaptcha_enterprise_token': rig.presenter!.tokens.single,
        'limited_use': true,
      });
    });

    test('the presenter is asked for an Enterprise check with the site key '
        'and the action fire_app_check', () async {
      final AppCheckRig rig = _rig(
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
      );
      await rig.appCheck.getToken();
      final RecaptchaRequest request = rig.presenter!.requests.single;
      expect(request.kind, RecaptchaKind.enterprise);
      expect(request.action, 'fire_app_check');
      expect(request.siteKey, fakeSiteKey);
    });

    test('a token of exactly 16 KiB is exchanged', () async {
      final String large = 'r' * 16384;
      final AppCheckRig rig = _rig(
        presenter: FakeRecaptchaPresenter((_) async => large),
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
      );
      expect((await rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(rig.client.jsonOf(0)['recaptcha_enterprise_token'], large);
    });
  });

  group('a failure of the reCAPTCHA step is recaptcha-error, sends nothing '
      'and closes the gate', () {
    RecaptchaFailure failure(RecaptchaFailureReason reason) =>
        RecaptchaFailure(reason, 'text of the presenter that must not show');

    final List<(String, Future<String> Function(RecaptchaRequest), String)>
    rows = <(String, Future<String> Function(RecaptchaRequest), String)>[
      (
        'the script could not load',
        (_) async => throw failure(RecaptchaFailureReason.scriptLoad),
        _scriptLoad,
      ),
      (
        "the loader's own time ended",
        (_) async => throw failure(RecaptchaFailureReason.loadTimeout),
        _loadTimeout,
      ),
      (
        'reCAPTCHA refused to make a token',
        (_) async => throw failure(RecaptchaFailureReason.widget),
        _widget,
      ),
      (
        'a superseded check (cannot happen with Enterprise)',
        (_) async => throw failure(RecaptchaFailureReason.superseded),
        _widget,
      ),
      (
        'the presenter reports no token',
        (_) async => throw failure(RecaptchaFailureReason.noToken),
        _noToken,
      ),
      (
        'the presenter throws an Error later',
        (_) async => throw StateError('page-defined text'),
        _widget,
      ),
      (
        'the presenter throws an Error before it returns a future',
        (_) => throw UnsupportedError('page-defined text'),
        _widget,
      ),
      (
        'the presenter throws something that is not an Exception or Error',
        // ignore: only_throw_errors
        (_) async => throw 'page-defined text',
        _widget,
      ),
      ('an empty token', (_) async => '', _noToken),
      ('a token over 16 KiB', (_) async => 'r' * 16385, _noToken),
      (
        'a token over 16 KiB in UTF-8 bytes only',
        (_) async => 'é' * 9000,
        _noToken,
      ),
    ];

    for (final (
          String name,
          Future<String> Function(RecaptchaRequest) answer,
          String message,
        )
        in rows) {
      test(name, () async {
        final AppCheckRig rig = _rig(
          presenter: FakeRecaptchaPresenter(answer),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        final FirebaseAppCheckException error = await _failureOf(
          rig.appCheck.getToken(),
        );
        expect(error.code, 'recaptcha-error');
        expect(error.errorCode, AppCheckErrorCode.recaptchaError);
        expect(error.message, message);
        expect(error.cause, isNull, reason: 'what was thrown is not kept');
        expect(error.httpStatus, isNull);
        expect(error.serverMessage, isNull);
        expect('$error', isNot(contains('page-defined')));
        expect('$error', isNot(contains('must not show')));
        // Counted on the gate: the first failure of the "no answer" class, 1 s with random 0.5.
        expect(
          error.retryAfter,
          rig.clocks.wallNow().add(const Duration(seconds: 1)),
        );
        expect(rig.client.requests, isEmpty, reason: 'nothing was exchanged');

        final FirebaseAppCheckException next = await _failureOf(
          rig.appCheck.getToken(),
        );
        expect(next.code, 'throttled');
        expect(rig.presenter!.requests, hasLength(1), reason: 'no new check');
      });
    }

    test('a limited-use mint fails in the same way, on its own gate', () async {
      final AppCheckRig rig = _rig(
        presenter: FakeRecaptchaPresenter(
          (_) async => throw failure(RecaptchaFailureReason.widget),
        ),
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
      );
      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getLimitedUseToken(),
      );
      expect(error.code, 'recaptcha-error');
      expect(error.message, _widget);
      expect(error.retryAfter, isNotNull);
      expect(
        (await _failureOf(rig.appCheck.getLimitedUseToken())).code,
        'throttled',
      );
      // The session gate is open: a session mint runs its own check.
      rig.presenter!.answer = null;
      expect((await rig.appCheck.getToken()).token, fakeAppCheckToken);
    });
  });

  group('gate classes', () {
    /// Fails [failures] mints in a row, each after the window of the one before, and returns
    /// the windows.
    List<Duration> windows(
      FakeAsync async,
      AppCheckRig rig,
      int failures,
      String code,
    ) {
      final List<Duration> result = <Duration>[];
      for (int index = 0; index < failures; index++) {
        final _Outcome outcome = _Outcome(rig.appCheck.getToken());
        async.flushMicrotasks();
        expect(outcome.failure.code, code, reason: 'failure ${index + 1}');
        final Duration window = outcome.failure.retryAfter!.difference(
          rig.clocks.wallNow(),
        );
        result.add(window);
        async.elapse(window + const Duration(milliseconds: 1));
      }
      return result;
    }

    test('reCAPTCHA step failures grow to 5 minutes and no further', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _fakeRig(
          async,
          presenter: FakeRecaptchaPresenter(
            (_) async => throw const RecaptchaFailure(
              RecaptchaFailureReason.scriptLoad,
              'blocked',
            ),
          ),
        );
        final List<Duration> seen = windows(async, rig, 13, 'recaptcha-error');
        expect(seen.first, const Duration(seconds: 1));
        expect(seen[1], const Duration(seconds: 2));
        expect(seen[8], const Duration(seconds: 256));
        expect(seen.sublist(9), everyElement(const Duration(minutes: 5)));
        expect(rig.client.requests, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('a refused exchange grows to 4 hours', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _fakeRig(
          async,
          script: <ScriptStep>[
            for (int index = 0; index < 17; index++)
              ScriptStep.respond(
                403,
                body: _statusBody('PERMISSION_DENIED', 'score too low'),
              ),
          ],
        );
        final List<Duration> seen = windows(
          async,
          rig,
          17,
          'fetch-status-error',
        );
        expect(seen[9], const Duration(seconds: 512), reason: 'past 5 min');
        expect(seen.last, const Duration(hours: 4));
        expect(rig.presenter!.requests, hasLength(17));
        rig.tearDownInFake(async);
      });
    });

    test('a success after a failed check opens the gate again', () {
      fakeAsync((FakeAsync async) {
        int calls = 0;
        final AppCheckRig rig = _fakeRig(
          async,
          presenter: FakeRecaptchaPresenter((_) async {
            calls += 1;
            if (calls == 1) {
              throw const RecaptchaFailure(
                RecaptchaFailureReason.widget,
                'refused',
              );
            }
            return 'fake-recaptcha-token-$calls';
          }),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        final _Outcome first = _Outcome(rig.appCheck.getToken());
        async.flushMicrotasks();
        expect(first.failure.code, 'recaptcha-error');
        async.elapse(const Duration(seconds: 2));
        final _Outcome second = _Outcome(rig.appCheck.getToken());
        async.flushMicrotasks();
        expect((second.value! as AppCheckToken).token, fakeAppCheckToken);
        expect(rig.client.jsonOf(0), <String, Object?>{
          'recaptcha_enterprise_token': 'fake-recaptcha-token-2',
        });
        rig.tearDownInFake(async);
      });
    });
  });

  group('the one deadline', () {
    test('a presenter that never answers: recaptcha-error at 7 s; its late '
        'token is not exchanged', () {
      fakeAsync((FakeAsync async) {
        final Completer<String> check = Completer<String>();
        final AppCheckRig rig = _fakeRig(
          async,
          presenter: FakeRecaptchaPresenter((_) => check.future),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        final List<AppCheckToken> announced = <AppCheckToken>[];
        rig.appCheck.onTokenChange.listen(announced.add);
        final _Outcome outcome = _Outcome(rig.appCheck.getToken());
        async.elapse(const Duration(milliseconds: 6999));
        expect(outcome.isDone, isFalse, reason: 'still inside the 7 s');
        async.elapse(const Duration(milliseconds: 1));
        expect(outcome.failure.code, 'recaptcha-error');
        expect(outcome.failure.message, _timeout);
        expect(outcome.failure.cause, isNull);
        expect(
          outcome.failure.retryAfter,
          fakeWallStart.add(const Duration(seconds: 8)),
        );

        // The token arrives after App Check stopped waiting.
        check.complete('fake-late-recaptcha-token');
        async.elapse(const Duration(seconds: 30));
        expect(rig.client.requests, isEmpty, reason: 'not exchanged');
        expect(announced, isEmpty, reason: 'not cached');
        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('a late token is dropped by the mint step itself, also when the '
        'monotonic clock says that time is left', () {
      fakeAsync((FakeAsync async) {
        final Completer<String> check = Completer<String>();
        // Clocks that do not follow fake time: the deadline timer fires at 7 s while the
        // monotonic clock stands still, so "time left" is 7 s and the check for it lets the late
        // token through. Only the guard of the mint step stands between that token and a request.
        final AppCheckRig rig = AppCheckRig.recaptcha(
          presenter: FakeRecaptchaPresenter((_) => check.future),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
          clocks: FakeClocks(),
          useStore: false,
          autoRefresh: false,
        );
        final List<AppCheckToken> announced = <AppCheckToken>[];
        rig.appCheck.onTokenChange.listen(announced.add);
        final _Outcome outcome = _Outcome(rig.appCheck.getToken());
        async.elapse(const Duration(seconds: 7));
        expect(outcome.failure.code, 'recaptcha-error');
        expect(outcome.failure.message, _timeout);

        check.complete('fake-late-recaptcha-token');
        async.elapse(const Duration(seconds: 30));
        expect(rig.client.requests, isEmpty, reason: 'not exchanged');
        expect(announced, isEmpty, reason: 'not cached');
        rig.tearDownInFake(async);
      });
    });

    test('a presenter that fails after the deadline changes nothing', () {
      fakeAsync((FakeAsync async) {
        final Completer<String> check = Completer<String>();
        final AppCheckRig rig = _fakeRig(
          async,
          presenter: FakeRecaptchaPresenter((_) => check.future),
        );
        final _Outcome outcome = _Outcome(rig.appCheck.getToken());
        async.elapse(const Duration(seconds: 7));
        expect(outcome.failure.message, _timeout);
        check.completeError(StateError('late'));
        async.flushMicrotasks();
        expect(outcome.failure.message, _timeout);
        rig.tearDownInFake(async);
      });
    });

    test('the exchange gets the time that is left', () {
      fakeAsync((FakeAsync async) {
        final Completer<String> check = Completer<String>();
        final AppCheckRig rig = _fakeRig(
          async,
          presenter: FakeRecaptchaPresenter((_) => check.future),
          script: <ScriptStep>[ScriptStep.pending()],
        );
        final _Outcome outcome = _Outcome(rig.appCheck.getToken());
        async.elapse(const Duration(seconds: 3));
        check.complete('fake-recaptcha-token-at-3-s');
        async.flushMicrotasks();
        expect(rig.client.requests, hasLength(1));
        // 4 s are left for an exchange that never answers.
        async.elapse(const Duration(milliseconds: 3999));
        expect(outcome.isDone, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        expect(outcome.failure.code, 'fetch-timeout');
        expect(rig.client.aborted.single, isTrue);
        rig.tearDownInFake(async);
      });
    });

    test('exactly 1 s left: the exchange is sent', () {
      fakeAsync((FakeAsync async) {
        final Completer<String> check = Completer<String>();
        final AppCheckRig rig = _fakeRig(
          async,
          presenter: FakeRecaptchaPresenter((_) => check.future),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        final _Outcome outcome = _Outcome(rig.appCheck.getToken());
        async.elapse(const Duration(seconds: 6));
        check.complete('fake-recaptcha-token-at-6-s');
        async.flushMicrotasks();
        expect(rig.client.requests, hasLength(1));
        expect((outcome.value! as AppCheckToken).token, fakeAppCheckToken);
        rig.tearDownInFake(async);
      });
    });

    test('less than 1 s left: recaptcha-error, and nothing is sent', () {
      fakeAsync((FakeAsync async) {
        final Completer<String> check = Completer<String>();
        final AppCheckRig rig = _fakeRig(
          async,
          presenter: FakeRecaptchaPresenter((_) => check.future),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        final _Outcome outcome = _Outcome(rig.appCheck.getToken());
        async.elapse(const Duration(milliseconds: 6001));
        check.complete('fake-recaptcha-token-too-late-to-use');
        async.flushMicrotasks();
        expect(outcome.failure.code, 'recaptcha-error');
        expect(outcome.failure.message, _timeout);
        expect(outcome.failure.retryAfter, isNotNull);
        async.elapse(const Duration(seconds: 30));
        expect(rig.client.requests, isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });

  group('checks are independent', () {
    test('a limited-use mint during a session mint: both succeed, two '
        'checks, two exchanges', () async {
      final List<Completer<String>> checks = <Completer<String>>[];
      final AppCheckRig rig = _rig(
        presenter: FakeRecaptchaPresenter((_) {
          final Completer<String> check = Completer<String>();
          checks.add(check);
          return check.future;
        }),
        script: <ScriptStep>[
          ScriptStep.token('fake-limited-use-token'),
          ScriptStep.token('fake-session-token'),
        ],
      );
      final Future<AppCheckToken> session = rig.appCheck.getToken();
      // The session check starts first, so checks[0] is its check.
      await Future<void>.delayed(Duration.zero);
      expect(checks, hasLength(1));
      final Future<AppCheckToken> limited = rig.appCheck.getLimitedUseToken();
      await Future<void>.delayed(Duration.zero);
      expect(checks, hasLength(2), reason: 'one check per mint');
      // The limited-use check answers first.
      checks[1].complete('fake-recaptcha-for-limited-use');
      expect((await limited).token, 'fake-limited-use-token');
      checks[0].complete('fake-recaptcha-for-session');
      expect((await session).token, 'fake-session-token');

      expect(rig.client.requests, hasLength(2));
      expect(rig.client.jsonOf(0), <String, Object?>{
        'recaptcha_enterprise_token': 'fake-recaptcha-for-limited-use',
        'limited_use': true,
      });
      expect(rig.client.jsonOf(1), <String, Object?>{
        'recaptcha_enterprise_token': 'fake-recaptcha-for-session',
      });
    });

    test('a failed limited-use check does not fail the session mint', () async {
      final List<Completer<String>> checks = <Completer<String>>[];
      final AppCheckRig rig = _rig(
        presenter: FakeRecaptchaPresenter((_) {
          final Completer<String> check = Completer<String>();
          checks.add(check);
          return check.future;
        }),
        script: <ScriptStep>[ScriptStep.token('fake-session-token')],
      );
      final Future<AppCheckToken> session = rig.appCheck.getToken();
      await Future<void>.delayed(Duration.zero);
      expect(checks, hasLength(1));
      final Future<FirebaseAppCheckException> limited = _failureOf(
        rig.appCheck.getLimitedUseToken(),
      );
      await Future<void>.delayed(Duration.zero);
      expect(checks, hasLength(2));
      checks[1].completeError(
        const RecaptchaFailure(RecaptchaFailureReason.widget, 'refused'),
      );
      expect((await limited).code, 'recaptcha-error');
      checks[0].complete('fake-recaptcha-for-session');
      expect((await session).token, 'fake-session-token');
    });

    test('a forced refresh and each limited-use token use a new reCAPTCHA '
        'token', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _fakeRig(
          async,
          script: <ScriptStep>[
            ScriptStep.token('fake-app-check-token-a'),
            ScriptStep.token('fake-app-check-token-b'),
            ScriptStep.token('fake-app-check-token-c'),
            ScriptStep.token('fake-app-check-token-d'),
          ],
        );
        _Outcome(rig.appCheck.getToken());
        async.flushMicrotasks();
        // Past the 30 s during which a forced call gets the cached token.
        async.elapse(const Duration(seconds: 31));
        _Outcome(rig.appCheck.getToken(forceRefresh: true));
        async.flushMicrotasks();
        _Outcome(rig.appCheck.getLimitedUseToken());
        async.flushMicrotasks();
        _Outcome(rig.appCheck.getLimitedUseToken());
        async.flushMicrotasks();

        expect(rig.client.requests, hasLength(4));
        final List<Object?> sent = <Object?>[
          for (int index = 0; index < 4; index++)
            rig.client.jsonOf(index)['recaptcha_enterprise_token'],
        ];
        expect(sent, rig.presenter!.tokens);
        expect(sent.toSet(), hasLength(4), reason: 'never reused');
        rig.tearDownInFake(async);
      });
    });

    test('a cached token needs no check', () async {
      final AppCheckRig rig = _rig(
        script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
      );
      await rig.appCheck.getToken();
      await rig.appCheck.getToken();
      expect(rig.presenter!.requests, hasLength(1));
      expect(rig.client.requests, hasLength(1));
    });
  });

  group('close', () {
    test(
      'during the check: app-check-closed, and the late token is dropped',
      () {
        fakeAsync((FakeAsync async) {
          final Completer<String> check = Completer<String>();
          final AppCheckRig rig = _fakeRig(
            async,
            presenter: FakeRecaptchaPresenter((_) => check.future),
            script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
          );
          final _Outcome outcome = _Outcome(rig.appCheck.getToken());
          async.elapse(const Duration(seconds: 1));
          unawaited(rig.appCheck.close());
          async.flushMicrotasks();
          expect(outcome.failure.code, 'app-check-closed');
          expect(async.pendingTimers, isEmpty, reason: 'the deadline timer');

          check.complete('fake-recaptcha-token-after-close');
          async.elapse(const Duration(seconds: 30));
          expect(rig.client.requests, isEmpty, reason: 'not exchanged');
          rig.tearDownInFake(async);
        });
      },
    );

    test(
      'during the exchange: app-check-closed, and the request is aborted',
      () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = _fakeRig(
            async,
            script: <ScriptStep>[ScriptStep.pending()],
          );
          final _Outcome outcome = _Outcome(rig.appCheck.getToken());
          async.flushMicrotasks();
          expect(rig.client.requests, hasLength(1));
          unawaited(rig.appCheck.close());
          async.flushMicrotasks();
          expect(outcome.failure.code, 'app-check-closed');
          expect(rig.client.aborted.single, isTrue);
          rig.tearDownInFake(async);
        });
      },
    );
  });

  group('the reCAPTCHA token is treated as the debug token is', () {
    const String recaptchaToken = 'fake-RECAPTCHA-token-that-must-not-leak';

    test('echoed in a server message, it is redacted, ignoring case', () async {
      final AppCheckRig rig = _rig(
        presenter: FakeRecaptchaPresenter((_) async => recaptchaToken),
        script: <ScriptStep>[
          ScriptStep.respond(
            403,
            body: _statusBody(
              'PERMISSION_DENIED',
              'bad token $recaptchaToken and ${recaptchaToken.toUpperCase()} '
                  'and ${recaptchaToken.toLowerCase()}.',
            ),
          ),
        ],
      );
      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );
      expect(error.code, 'fetch-status-error');
      expect(error.httpStatus, 403);
      expect(
        error.serverMessage,
        'bad token <redacted> and <redacted> and <redacted>.',
      );
      expect('$error'.toLowerCase(), isNot(contains('must-not-leak')));
    });

    test('a 200 whose token contains it is refused and not cached', () async {
      final AppCheckRig rig = _rig(
        presenter: FakeRecaptchaPresenter((_) async => recaptchaToken),
        script: <ScriptStep>[
          ScriptStep.token('prefix.${recaptchaToken.toUpperCase()}.suffix'),
        ],
      );
      final List<AppCheckToken> announced = <AppCheckToken>[];
      rig.appCheck.onTokenChange.listen(announced.add);
      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );
      expect(error.code, 'fetch-parse-error');
      expect(
        error.message,
        'The App Check server answered with an invalid token.',
      );
      expect(announced, isEmpty);
    });

    test('a token made of pattern characters is matched as text', () async {
      const String odd = r'.*(a+)+$[x]\d{2}';
      final AppCheckRig rig = _rig(
        presenter: FakeRecaptchaPresenter((_) async => odd),
        script: <ScriptStep>[
          ScriptStep.respond(
            400,
            body: _statusBody(
              'INVALID_ARGUMENT',
              'no: $odd; aaaaaaaaaaaaaaaa!',
            ),
          ),
        ],
      );
      final FirebaseAppCheckException error = await _failureOf(
        rig.appCheck.getToken(),
      );
      expect(error.serverMessage, 'no: <redacted>; aaaaaaaaaaaaaaaa!');
    });
  });

  test('AppCheckErrorCode knows recaptcha-error', () {
    expect(
      AppCheckErrorCode.fromCode('recaptcha-error'),
      AppCheckErrorCode.recaptchaError,
    );
    expect(AppCheckErrorCode.recaptchaError.code, 'recaptcha-error');
  });
}
