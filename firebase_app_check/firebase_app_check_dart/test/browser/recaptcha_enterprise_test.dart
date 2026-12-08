// The reCAPTCHA Enterprise provider in a real browser page, through the real in-page presenter of
// secure_flow, against a fake `window.grecaptcha` and a scripted HTTP client. Google's script is
// never loaded (the presenter gets a script address of the test) and nothing leaves the machine.
//
// dart test -p chrome test/browser/recaptcha_enterprise_test.dart
// dart test -p chrome -c dart2wasm test/browser/recaptcha_enterprise_test.dart
@TestOn('browser')
@Tags(<String>['browser'])
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:secure_flow/secure_flow.dart' show InPageRecaptchaPresenter;
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../support/fakes.dart';
import '../support/rig.dart';

const String _expectedPath =
    '/v1/projects/$fakeProjectId/apps/$fakeAppId:exchangeRecaptchaEnterpriseToken';

/// A fake of Google's Enterprise API, installed as `window.grecaptcha`.
final class _FakeGrecaptcha {
  /// What each `grecaptcha.enterprise.execute` resolves with; null rejects with a JS error.
  JSAny? Function()? answer;

  final List<String> keys = <String>[];
  final List<String> actions = <String>[];

  void install() {
    globalContext['grecaptcha'] = JSObject()
      ..['enterprise'] = (JSObject()
        ..['ready'] = ((JSFunction ready) {
          ready.callAsFunction();
        }).toJS
        ..['execute'] = ((JSString siteKey, JSObject options) {
          keys.add(siteKey.toDart);
          actions.add((options['action']! as JSString).toDart);
          final JSAny? Function()? answer = this.answer;
          return (answer == null
                  ? Future<JSAny?>.error(StateError('page-defined refusal'))
                  : Future<JSAny?>.value(answer()))
              .toJS;
        }).toJS);
  }
}

/// The Google script addresses a [_loader] was asked for.
final List<Uri> _loaded = <Uri>[];

/// A script address that calls the onload callback of Google's address at once: a load that
/// works, without contacting Google.
Uri _loader(Uri google) {
  _loaded.add(google);
  return Uri.dataFromString(
    'window["${google.queryParameters['onload']}"]();',
    mimeType: 'text/javascript',
  );
}

int _scripts() => web.document.querySelectorAll('script').length;

/// The exception [call] throws; fails the test when it completes or throws anything else.
Future<FirebaseAppCheckException> _failureOf(Future<Object?> call) async {
  try {
    await call;
  } on FirebaseAppCheckException catch (error) {
    return error;
  }
  fail('expected a FirebaseAppCheckException');
}

/// An instance over [provider] and [client] with the real in-page presenter loading through
/// [scriptAddress]; closed after the test.
FirebaseAppCheck _appCheck(
  AppCheckProvider provider,
  ScriptedClient client, {
  Uri Function(Uri google) scriptAddress = _loader,
}) {
  final FirebaseApp app = FirebaseApp.withOptions(
    fakeOptions(),
    name: uniqueAppName(),
  );
  final FirebaseAppCheck appCheck = FirebaseAppCheck.test(
    app,
    provider: provider,
    httpClient: client,
    autoRefresh: false,
    random: fixedRandom(0.5),
    recaptchaPresenter: provider is RecaptchaEnterpriseAppCheckProvider
        ? InPageRecaptchaPresenter(scriptAddress: scriptAddress)
        : null,
  );
  addTearDown(() async {
    await appCheck.close();
    await app.delete();
  });
  return appCheck;
}

void main() {
  late _FakeGrecaptcha fake;

  setUp(() {
    _loaded.clear();
    fake = _FakeGrecaptcha()..install();
  });

  tearDown(() {
    globalContext.delete('grecaptcha'.toJS);
  });

  test('on a web page the constructor accepts a site key, and rejects a '
      'malformed one without its value', () {
    expect(
      RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey).toString(),
      'RecaptchaEnterpriseAppCheckProvider',
    );
    for (final String bad in <String>['', 'not a key', 'key<script>']) {
      expect(
        () => RecaptchaEnterpriseAppCheckProvider(siteKey: bad),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '$e',
            'text',
            bad.isEmpty ? anything : isNot(contains(bad)),
          ),
        ),
      );
    }
  });

  test('constructing the provider and the instance touches nothing of the '
      'page', () async {
    final int before = _scripts();
    _appCheck(
      RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
      ScriptedClient(),
    );
    await Future<void>.delayed(Duration.zero);
    expect(_loaded, isEmpty, reason: 'the script is loaded at the first mint');
    expect(_scripts(), before);
    expect(fake.keys, isEmpty);
  });

  test('a token: the script of the key, the action fire_app_check, the '
      'Enterprise exchange with the token of the page', () async {
    fake.answer = () => 'fake-recaptcha-token-of-the-page'.toJS;
    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
      ScriptStep.token('fake-limited-use-token'),
    ]);
    final FirebaseAppCheck appCheck = _appCheck(
      RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
      client,
    );
    expect((await appCheck.getToken()).token, fakeAppCheckToken);

    expect(_loaded.single.host, 'www.google.com');
    expect(_loaded.single.path, '/recaptcha/enterprise.js');
    expect(_loaded.single.queryParameters['render'], fakeSiteKey);
    expect(fake.keys, <String>[fakeSiteKey]);
    expect(fake.actions, <String>['fire_app_check']);
    expect(client.requests.single.url.path, _expectedPath);
    expect(client.requests.single.url.hasQuery, isFalse);
    expect(client.requests.single.headers['X-Goog-Api-Key'], fakeApiKey);
    expect(client.jsonOf(0), <String, Object?>{
      'recaptcha_enterprise_token': 'fake-recaptcha-token-of-the-page',
    });

    // A limited-use token: a new check, the same script.
    fake.answer = () => 'fake-recaptcha-token-of-the-page-2'.toJS;
    expect(
      (await appCheck.getLimitedUseToken()).token,
      'fake-limited-use-token',
    );
    expect(_loaded, hasLength(1), reason: 'no second script');
    expect(fake.actions, <String>['fire_app_check', 'fire_app_check']);
    expect(client.jsonOf(1), <String, Object?>{
      'recaptcha_enterprise_token': 'fake-recaptcha-token-of-the-page-2',
      'limited_use': true,
    });
  });

  test('a rejected execute (a JS exception of the page): recaptcha-error, no '
      'cause, nothing sent', () async {
    fake.answer = null;
    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
    ]);
    final FirebaseAppCheck appCheck = _appCheck(
      RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
      client,
    );
    final FirebaseAppCheckException error = await _failureOf(
      appCheck.getToken(),
    );
    expect(error.code, 'recaptcha-error');
    expect(
      error.message,
      'The App Check reCAPTCHA provider could not make a reCAPTCHA token.',
    );
    expect(error.cause, isNull);
    expect('$error', isNot(contains('page-defined')));
    expect(error.retryAfter, isNotNull);
    expect(client.requests, isEmpty);
  });

  test(
    'an execute that throws at once: recaptcha-error, nothing sent',
    () async {
      (globalContext['grecaptcha']! as JSObject)['enterprise'] = JSObject()
        ..['ready'] = ((JSFunction ready) {
          ready.callAsFunction();
        }).toJS
        ..['execute'] = ((JSString siteKey, JSObject options) {
          if (siteKey.toDart.isNotEmpty) {
            throw StateError('page-defined throw');
          }
          return null;
        }).toJS;
      final ScriptedClient client = ScriptedClient(<ScriptStep>[
        ScriptStep.token(fakeAppCheckToken),
      ]);
      final FirebaseAppCheck appCheck = _appCheck(
        RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
        client,
      );
      final FirebaseAppCheckException error = await _failureOf(
        appCheck.getToken(),
      );
      expect(error.code, 'recaptcha-error');
      expect(error.cause, isNull);
      expect('$error', isNot(contains('page-defined')));
      expect(client.requests, isEmpty);
    },
  );

  for (final (String, JSAny? Function()) c in <(String, JSAny? Function())>[
    ('a number', () => 42.toJS),
    ('an object', JSObject.new),
    ('null', () => null),
    ('an empty string', () => ''.toJS),
    ('a string over 16 KiB', () => ('r' * 16385).toJS),
  ]) {
    test(
      'execute resolves with ${c.$1}: recaptcha-error, nothing sent',
      () async {
        fake.answer = c.$2;
        final ScriptedClient client = ScriptedClient(<ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
        ]);
        final FirebaseAppCheck appCheck = _appCheck(
          RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
          client,
        );
        final FirebaseAppCheckException error = await _failureOf(
          appCheck.getToken(),
        );
        expect(error.code, 'recaptcha-error');
        expect(
          error.message,
          'The App Check reCAPTCHA provider got no usable reCAPTCHA token.',
        );
        expect(error.cause, isNull);
        expect(client.requests, isEmpty);
      },
    );
  }

  test('a script that loads without grecaptcha.enterprise.execute: '
      'recaptcha-error, nothing sent', () async {
    globalContext['grecaptcha'] = JSObject()
      ..['enterprise'] = (JSObject()
        ..['ready'] = 'not a function'.toJS
        ..['execute'] = JSObject());
    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
    ]);
    final FirebaseAppCheck appCheck = _appCheck(
      RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
      client,
    );
    final FirebaseAppCheckException error = await _failureOf(
      appCheck.getToken(),
    );
    expect(error.code, 'recaptcha-error');
    expect(
      error.message,
      'The App Check reCAPTCHA provider could not load the reCAPTCHA script.',
    );
    expect(client.requests, isEmpty);
  });

  test('a script that cannot load: recaptcha-error, its tag removed', () async {
    final int before = _scripts();
    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
    ]);
    final FirebaseAppCheck appCheck = _appCheck(
      RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
      client,
      // Refused locally (a closed port that Chrome also treats as unsafe): no network.
      scriptAddress: (Uri google) => Uri.parse('http://127.0.0.1:9/never.js'),
    );
    final FirebaseAppCheckException error = await _failureOf(
      appCheck.getToken(),
    );
    expect(error.code, 'recaptcha-error');
    expect(
      error.message,
      'The App Check reCAPTCHA provider could not load the reCAPTCHA script.',
    );
    expect(_scripts(), before);
    expect(client.requests, isEmpty);
  });

  test('the first mint ends at 7 s while the script still loads; the load '
      'finishes later, and the next mint succeeds without a second script', () async {
    fake.answer = () => 'fake-recaptcha-token-after-a-slow-load'.toJS;
    final List<String> onloads = <String>[];
    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
    ]);
    final FirebaseAppCheck appCheck = _appCheck(
      RecaptchaEnterpriseAppCheckProvider(siteKey: fakeSiteKey),
      client,
      scriptAddress: (Uri google) {
        onloads.add(google.queryParameters['onload']!);
        // A script that loads and does nothing: the test calls the onload callback itself.
        return Uri.dataFromString('', mimeType: 'text/javascript');
      },
    );
    final Stopwatch watch = Stopwatch()..start();
    final FirebaseAppCheckException error = await _failureOf(
      appCheck.getToken(),
    );
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 6)));
    expect(error.code, 'recaptcha-error');
    expect(
      error.message,
      'The App Check reCAPTCHA provider did not get a reCAPTCHA token in time.',
    );
    expect(client.requests, isEmpty);
    expect(fake.keys, isEmpty);

    // The script "arrives" after App Check stopped waiting: the check of the first mint ends
    // with a token nobody uses.
    globalContext.callMethod<JSAny?>(onloads.single.toJS);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(client.requests, isEmpty, reason: 'the late token is dropped');

    // Past the 1 s window of the first failure.
    expect((await appCheck.getToken()).token, fakeAppCheckToken);
    expect(onloads, hasLength(1), reason: 'no second script');
    expect(client.requests, hasLength(1));
    expect(
      client.jsonOf(0)['recaptcha_enterprise_token'],
      'fake-recaptcha-token-after-a-slow-load',
    );
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('a debug provider never reads window.grecaptcha and adds no '
      'script', () async {
    int reads = 0;
    globalContext.delete('grecaptcha'.toJS);
    (globalContext['Object']! as JSObject).callMethod<JSAny?>(
      'defineProperty'.toJS,
      globalContext,
      'grecaptcha'.toJS,
      JSObject()
        ..['configurable'] = true.toJS
        ..['get'] = (() {
          reads += 1;
          return null;
        }).toJS,
    );
    final int before = _scripts();
    final ScriptedClient client = ScriptedClient(<ScriptStep>[
      ScriptStep.token(fakeAppCheckToken),
      ScriptStep.token('fake-limited-use-token'),
    ]);
    final FirebaseAppCheck appCheck = _appCheck(
      DebugAppCheckProvider(debugToken: fakeDebugToken),
      client,
    );
    expect((await appCheck.getToken()).token, fakeAppCheckToken);
    expect(
      (await appCheck.getLimitedUseToken()).token,
      'fake-limited-use-token',
    );
    expect(reads, 0);
    expect(_scripts(), before);
    expect(_loaded, isEmpty);
    expect(client.requests.first.url.path, endsWith(':exchangeDebugToken'));
  });
}
