// The kit against fakes of Google, GitHub, reCAPTCHA and Firebase Auth: which outcome each answer
// gives, what is cleaned up, and that nothing secret is printed. No request leaves the process.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:secure_flow/secure_flow.dart' show RecaptchaKind;
import 'package:secure_flow/src/loopback_settings.dart';
import 'package:test/test.dart';
import 'package:verify_production_secure_flow/verify_production_secure_flow.dart';

import 'fakes.dart';

/// One run of the kit against the fakes.
final class Harness {
  Harness({Map<String, String>? environment, FakeDiscovery? discovery})
    : environment = environment ?? fullEnvironment(),
      discovery = discovery ?? FakeDiscovery() {
    services = FakeServices(browser);
  }

  final Map<String, String> environment;
  final FakeDiscovery discovery;
  final FakeBrowser browser = FakeBrowser();
  final FakeRecaptcha recaptcha = FakeRecaptcha();
  final FakeGraph graph = FakeGraph();
  late final FakeServices services;
  final List<String> lines = <String>[];
  late final Directory root = Directory.systemTemp.createTempSync(
    'secure_flow_kit_test_',
  );

  /// The loopback servers of the run take an answer at once, not 3 seconds after the launch:
  /// the setting is in the zone of this run only.
  Future<List<CheckResult>> run({
    Set<String>? only,
    Future<void>? cancel,
    Duration flowTimeout = const Duration(seconds: 20),
  }) => const LoopbackSettings(launchHold: Duration.zero).run(
    () => runKit(
      KitConfig.fromEnvironment(environment),
      only: only,
      client: services.client,
      discoveryGet: discovery.get,
      oauthPresenter: browser.presenter,
      recaptchaPresenter: recaptcha,
      facebookPost: graph.post,
      flowTimeout: flowTimeout,
      temporaryRoot: root,
      cancel: cancel,
      out: lines.add,
    ),
  );

  String get output => lines.join('\n');

  void dispose() {
    services.client.close();
    root.deleteSync(recursive: true);
  }
}

Map<String, Outcome> outcomes(List<CheckResult> results) => <String, Outcome>{
  for (final CheckResult r in results) r.id: r.outcome,
};

void main() {
  late Harness harness;
  Harness? created;

  tearDown(() {
    created?.dispose();
    created = null;
  });

  test('every check passes against well-behaved services', () async {
    harness = created = Harness();
    final List<CheckResult> results = await harness.run();

    expect(outcomes(results), <String, Outcome>{
      'google-discovery': Outcome.pass,
      'google-discovery-cache': Outcome.pass,
      'github': Outcome.pass,
      'recaptcha-v2': Outcome.pass,
      'recaptcha-enterprise': Outcome.pass,
      'facebook-device': Outcome.pass,
      'apple-no-relay': Outcome.pass,
      'apple-web': Outcome.pass,
    }, reason: harness.output);
    expect(results[0].summary, contains('oauth2.googleapis.com/token'));
    expect(results[0].summary, contains('a new account'));
    expect(results[1].summary, contains('fresh from the cache file'));
    expect(results[3].summary, contains('not the project\'s key'));
    expect(results[3].summary, contains('sends an SMS'));
    expect(results[4].summary, contains('Firebase accepted it'));
    expect(
      results[7].summary,
      contains(
        'revokeTokenWithAuthorizationCode with the relay\'s code and redirectUri passed',
      ),
    );
    // Each browser page was answered with the kit's done page.
    expect(harness.browser.pages, <int>[200, 200, 200]);
  });

  test(
    'the Google request: discovery, PKCE and a nonce; the exchange at the document\'s endpoint',
    () async {
      harness = created = Harness();
      await harness.run(only: <String>{'google-discovery'});

      final Uri authorization = harness.browser.shown.single;
      expect(authorization.host, 'accounts.google.com');
      expect(authorization.path, '/o/oauth2/v2/auth');
      final Map<String, String> query = authorization.queryParameters;
      expect(query['client_id'], googleClientId);
      expect(query['code_challenge_method'], 'S256');
      expect(query['scope'], 'openid email');
      expect(
        query['redirect_uri'],
        matches(RegExp(r'^http://127\.0\.0\.1:\d+$')),
      );
      expect(query['nonce'], hasLength(64));

      final Map<String, Object?> form = harness.services
          .bodiesOf('token')
          .single;
      expect(form['code'], 'the-google-code');
      expect(form['client_secret'], googleSecret);
      expect(form['redirect_uri'], query['redirect_uri']);
      final String verifier = form['code_verifier']! as String;
      expect(
        base64Url
            .encode(sha256.convert(ascii.encode(verifier)).bytes)
            .replaceAll('=', ''),
        query['code_challenge'],
      );
      // signInWithIdp with the Google ID token, then the account was deleted with its ID token.
      final Map<String, Object?> idp = harness.services
          .bodiesOf('accounts:signInWithIdp')
          .single;
      expect(idp['postBody'], contains('providerId=google.com'));
      expect(
        harness.services.bodiesOf('accounts:delete').single['idToken'],
        isA<String>(),
      );
      // The first fetch was one unconditional GET.
      expect(harness.discovery.requests, hasLength(1));
    },
  );

  // The nonce is the right one in both: only the strict reading of
  // package:secure_flow/crypto.dart refuses them.
  for (final (String name, String Function(String) spoil)
      in <(String, String Function(String))>[
        ('padded base64', padded),
        ('a header that is no JSON object', withStringHeader),
      ]) {
    test('an ID token that cannot be read ($name) fails before Firebase '
        'although it carries the nonce', () async {
      harness = created = Harness();
      harness.services.spoilIdToken = spoil;
      final List<CheckResult> results = await harness.run(
        only: <String>{'google-discovery'},
      );

      expect(results[0].outcome, Outcome.fail);
      expect(results[0].summary, contains('not a JWT'));
      expect(
        harness.services.methods,
        isNot(contains('accounts:signInWithIdp')),
      );
    });
  }

  test(
    'an ID token with another nonce fails before Firebase; the cache check still runs',
    () async {
      harness = created = Harness();
      harness.services.nonceClaim = (Uri _) => 'f' * 64;
      final List<CheckResult> results = await harness.run(
        only: <String>{'google-discovery', 'google-discovery-cache'},
      );

      expect(results[0].outcome, Outcome.fail);
      expect(results[0].summary, contains('another nonce'));
      expect(
        harness.services.methods,
        isNot(contains('accounts:signInWithIdp')),
      );
      expect(results[1].outcome, Outcome.pass);
      // The browser was told that the sign-in failed.
      expect(harness.browser.pages.single, isNot(200));
    },
  );

  test(
    'a stale cached document is revalidated: a 304 passes and is named',
    () async {
      harness = created = Harness(
        discovery: FakeDiscovery(
          headers: <String, String>{
            'cache-control': 'no-cache',
            'etag': '"v1"',
          },
          notModified: true,
        ),
      );
      final List<CheckResult> results = await harness.run(
        only: <String>{'google-discovery', 'google-discovery-cache'},
      );

      expect(outcomes(results)['google-discovery-cache'], Outcome.pass);
      expect(results[1].summary, contains('HTTP 304'));
      expect(harness.discovery.requests.last['if-none-match'], '"v1"');
    },
  );

  group('cacheVerdict', () {
    test('no request passes', () {
      expect(
        cacheVerdict('c', const <DiscoveryRequest>[]).outcome,
        Outcome.pass,
      );
    });

    test('a 200 to a conditional request is inconclusive', () {
      expect(
        cacheVerdict('c', const <DiscoveryRequest>[
          DiscoveryRequest(conditional: true, status: 200),
        ]).outcome,
        Outcome.inconclusive,
      );
    });

    test('an unconditional request fails: the cache was not read', () {
      final CheckResult result = cacheVerdict('c', const <DiscoveryRequest>[
        DiscoveryRequest(conditional: false, status: 200),
      ]);
      expect(result.outcome, Outcome.fail);
      expect(result.summary, contains('unconditional HTTP 200'));
    });
  });

  test(
    'the cache check alone is skipped: there is no cached document',
    () async {
      harness = created = Harness();
      final List<CheckResult> results = await harness.run(
        only: <String>{'google-discovery-cache'},
      );
      expect(results[1].outcome, Outcome.skipped);
      expect(results[1].summary, contains('google-discovery must fetch it'));
      expect(harness.discovery.requests, isEmpty);
    },
  );

  test('an account that existed before is not deleted', () async {
    harness = created = Harness();
    harness.services.isNewUser = false;
    final List<CheckResult> results = await harness.run(
      only: <String>{'google-discovery', 'github'},
    );

    expect(results[0].outcome, Outcome.pass);
    expect(results[0].summary, contains('existed before'));
    expect(harness.services.methods, isNot(contains('accounts:delete')));
    expect(harness.output, contains('left in place'));
  });

  test(
    'GitHub: the loopback sign-in, signInWithIdp with the access token, then the account is deleted',
    () async {
      harness = created = Harness();
      final List<CheckResult> results = await harness.run(
        only: <String>{'github'},
      );

      expect(results[2].outcome, Outcome.pass, reason: harness.output);
      final Uri authorization = harness.browser.shown.single;
      expect(authorization.host, 'github.com');
      expect(authorization.queryParameters['client_id'], githubClientId);
      expect(
        harness.services.bodiesOf('access_token').single['client_secret'],
        githubSecret,
      );
      expect(
        harness.services.bodiesOf('accounts:signInWithIdp').single['postBody'],
        contains('providerId=github.com'),
      );
      expect(harness.services.methods, contains('accounts:delete'));
    },
  );

  group('GitHub: the email has an account under other providers', () {
    const List<String> before = <String>['google.com', 'password', 'oidc.corp'];

    List<String> providersOfIdp(Harness harness) => <String>[
      for (final Map<String, Object?> body in harness.services.bodiesOf(
        'accounts:signInWithIdp',
      ))
        '${Uri.splitQueryString(body['postBody']! as String)['providerId']}'
            '${body.containsKey('idToken') ? ' (link)' : ''}',
    ];

    test(
      'with the Google check in the same run: its ID token signs in, GitHub is linked, then unlinked',
      () async {
        harness = created = Harness();
        final FakeAccount account = harness.services.existing = FakeAccount();
        final List<CheckResult> results = await harness.run(
          only: <String>{'google-discovery', 'github'},
        );

        expect(results[2].outcome, Outcome.pass, reason: harness.output);
        expect(
          results[2].summary,
          'GitHub sign-in linked to the existing account ${account.uid}, then unlinked',
        );
        // The Google ID token of google-discovery was reused: no second Google page.
        expect(
          <String>[for (final Uri u in harness.browser.shown) u.host],
          <String>['accounts.google.com', 'github.com'],
        );
        expect(providersOfIdp(harness), <String>[
          'google.com',
          'github.com',
          'google.com',
          'github.com (link)',
        ]);
        expect(
          harness.services.bodiesOf('accounts:update').single['deleteProvider'],
          <String>['github.com'],
        );
        expect(account.providers, unorderedEquals(before));
        expect(harness.services.deletedUids, isEmpty);
        expect(harness.output, contains('unlinked github.com'));
      },
    );

    test(
      'with the Google credentials but github alone: one more Google sign-in, then link and unlink',
      () async {
        harness = created = Harness();
        final FakeAccount account = harness.services.existing = FakeAccount();
        final List<CheckResult> results = await harness.run(
          only: <String>{'github'},
        );

        expect(results[2].outcome, Outcome.pass, reason: harness.output);
        expect(results[2].summary, contains(account.uid));
        expect(
          <String>[for (final Uri u in harness.browser.shown) u.host],
          <String>['github.com', 'accounts.google.com'],
        );
        expect(harness.services.bodiesOf('accounts:update'), hasLength(1));
        expect(account.providers, unorderedEquals(before));
        expect(harness.services.deletedUids, isEmpty);
      },
    );

    test(
      'without the Google credentials: a PASS with a note, no uid, nothing linked',
      () async {
        harness = created = Harness(
          environment: <String, String>{...fullEnvironment()}
            ..remove('GOOGLE_DESKTOP_CLIENT_SECRET'),
        );
        final FakeAccount account = harness.services.existing = FakeAccount();
        final List<CheckResult> results = await harness.run(
          only: <String>{'github'},
        );

        expect(results[2].outcome, Outcome.pass, reason: harness.output);
        expect(
          results[2].summary,
          startsWith(
            'GitHub credential accepted by Firebase (the account exists with another provider); '
            'linking needs the google check\'s credentials',
          ),
        );
        expect(results[2].summary, isNot(contains(account.uid)));
        expect(providersOfIdp(harness), <String>['github.com']);
        expect(harness.services.methods, isNot(contains('accounts:update')));
        expect(harness.services.methods, isNot(contains('accounts:delete')));
        expect(account.providers, unorderedEquals(before));
      },
    );

    test(
      'GitHub already linked: signInWithIdp lands on the account, which is neither unlinked nor deleted',
      () async {
        harness = created = Harness();
        final FakeAccount account = harness.services.existing = FakeAccount(
          providers: <String>[...before, 'github.com'],
        );
        final List<CheckResult> results = await harness.run(
          only: <String>{'github'},
        );

        expect(results[2].outcome, Outcome.pass, reason: harness.output);
        expect(results[2].summary, contains('existed before'));
        expect(providersOfIdp(harness), <String>['github.com']);
        expect(harness.services.methods, isNot(contains('accounts:update')));
        expect(harness.services.deletedUids, isEmpty);
        expect(account.providers, contains('github.com'));
      },
    );

    test(
      'a link the run did not make is never undone: GitHub linked before stays linked',
      () async {
        harness = created = Harness();
        final FakeAccount account = harness.services.existing = FakeAccount(
          providers: <String>[...before, 'github.com'],
        );
        // Another GitHub identity of the same email: Firebase asks for confirmation although the
        // account has a GitHub provider already.
        harness.services.needConfirmationFor = <String>{'github.com'};
        final List<CheckResult> results = await harness.run(
          only: <String>{'github'},
        );

        expect(
          results[2].outcome,
          Outcome.inconclusive,
          reason: harness.output,
        );
        expect(results[2].summary, contains('provider-already-linked'));
        expect(harness.services.methods, isNot(contains('accounts:update')));
        expect(account.providers, contains('github.com'));
        expect(harness.services.deletedUids, isEmpty);
      },
    );

    test('a Google sign-in with another email links nothing', () async {
      harness = created = Harness();
      final FakeAccount account = harness.services.existing = FakeAccount(
        email: 'someone-else@example.com',
      );
      final List<CheckResult> results = await harness.run(
        only: <String>{'github'},
      );

      expect(results[2].outcome, Outcome.inconclusive, reason: harness.output);
      expect(results[2].summary, contains('another email'));
      expect(providersOfIdp(harness), <String>['github.com']);
      expect(account.providers, unorderedEquals(before));
      expect(harness.output, isNot(contains('example.com')));
    });

    test(
      'the existing account is never deleted, by any check of a full run',
      () async {
        harness = created = Harness();
        final FakeAccount account = harness.services.existing = FakeAccount();
        final List<CheckResult> results = await harness.run();

        expect(outcomes(results)['google-discovery'], Outcome.pass);
        expect(
          outcomes(results)['github'],
          Outcome.pass,
          reason: harness.output,
        );
        expect(results[0].summary, contains('existed before'));
        expect(harness.services.deletedUids, isNot(contains(account.uid)));
        // The Enterprise sign-up created its own account, which is deleted.
        expect(harness.services.deletedUids, hasLength(1));
        expect(account.providers, unorderedEquals(before));
      },
    );
  });

  test(
    'GitHub: another error of Firebase is a FAIL with its code only',
    () async {
      harness = created = Harness();
      harness.services.signInWithIdpAnswer = http.Response(
        jsonEncode(<String, Object?>{
          'error': <String, Object?>{
            'code': 400,
            'message': 'INVALID_IDP_RESPONSE : the token of person@example.com',
          },
        }),
        400,
        headers: <String, String>{'content-type': 'application/json'},
      );
      final List<CheckResult> results = await harness.run(
        only: <String>{'github'},
      );
      expect(results[2].outcome, Outcome.fail);
      expect(results[2].summary, startsWith('invalid-credential'));
      expect(harness.output, isNot(contains('person@example.com')));
    },
  );

  test(
    'reCAPTCHA v2 with RECAPTCHA_SITE_KEY=project uses the project\'s key',
    () async {
      harness = created = Harness(
        environment: <String, String>{
          ...fullEnvironment(),
          'RECAPTCHA_SITE_KEY': 'project',
        },
      );
      final List<CheckResult> results = await harness.run(
        only: <String>{'recaptcha-v2'},
      );

      expect(results[3].outcome, Outcome.pass, reason: harness.output);
      expect(results[3].summary, contains('the project\'s own key'));
      expect(harness.recaptcha.requests.single.siteKey, projectSiteKey);
      expect(harness.recaptcha.requests.single.kind, RecaptchaKind.v2);
    },
  );

  test(
    'reCAPTCHA Enterprise: the sign-up carries the token; the account is deleted',
    () async {
      harness = created = Harness();
      final List<CheckResult> results = await harness.run(
        only: <String>{'recaptcha-enterprise'},
      );

      expect(results[4].outcome, Outcome.pass, reason: harness.output);
      expect(harness.recaptcha.requests.single.siteKey, enterpriseKey);
      expect(
        harness.recaptcha.requests.single.action,
        'signUpPassword',
      );
      final Map<String, Object?> signUp = harness.services
          .bodiesOf('accounts:signUp')
          .single;
      expect(signUp['captchaResponse'], recaptchaToken);
      expect(signUp['recaptchaVersion'], 'RECAPTCHA_ENTERPRISE');
      expect(harness.services.methods, contains('accounts:delete'));
    },
  );

  test(
    'reCAPTCHA Enterprise without protection of email and password: the token alone',
    () async {
      harness = created = Harness();
      harness.services.recaptchaConfig = <String, Object?>{
        'recaptchaKey': 'projects/$projectId/keys/$enterpriseKey',
      };
      final List<CheckResult> results = await harness.run(
        only: <String>{'recaptcha-enterprise'},
      );

      expect(results[4].outcome, Outcome.pass);
      expect(results[4].summary, contains('was not checked'));
      expect(harness.services.methods, isNot(contains('accounts:signUp')));
      expect(harness.recaptcha.requests, hasLength(1));
    },
  );

  group('Facebook device sign-in', () {
    test(
      'the code goes to the report; signInWithIdp with the access token; the account is deleted',
      () async {
        harness = created = Harness();
        final List<CheckResult> results = await harness.run(
          only: <String>{'facebook-device'},
        );

        expect(results[5].outcome, Outcome.pass, reason: harness.output);
        expect(results[5].summary, contains('Graph API v'));
        expect(results[5].summary, contains('a new account'));
        final (String path, Map<String, String> form) =
            harness.graph.requests.first;
        expect(path, endsWith('/device/login'));
        expect(form['access_token'], '$facebookAppId|$facebookClientToken');
        expect(form['scope'], 'public_profile');
        expect(
          Uri.splitQueryString(
            harness.services
                    .bodiesOf('accounts:signInWithIdp')
                    .single['postBody']!
                as String,
          ),
          <String, String>{
            'access_token': facebookAccessToken,
            'providerId': 'facebook.com',
          },
        );
        expect(harness.services.methods, contains('accounts:delete'));
        expect(
          harness.output,
          contains(
            'facebook-device: Open https://www.facebook.com/device on any device and enter the '
            'code $facebookUserCode. Enter a code only if you asked for it yourself, just now. '
            'It expires in 420 seconds.',
          ),
        );
        for (final String secret in secrets) {
          expect(harness.output, isNot(contains(secret)));
        }
      },
    );

    test(
      'Facebook refuses: FAIL with the numeric codes and a hint, nothing of the answer',
      () async {
        harness = created = Harness();
        harness.graph.loginAnswer = (
          400,
          <String, Object?>{
            'error': <String, Object?>{
              'message': 'Invalid OAuth access token $facebookClientToken',
              'type': 'OAuthException',
              'code': 190,
            },
          },
        );
        final List<CheckResult> results = await harness.run(
          only: <String>{'facebook-device'},
        );

        expect(results[5].outcome, Outcome.fail);
        expect(
          results[5].summary,
          startsWith(
            'invalid-oauth-response, Facebook refused HTTP 400 error 190',
          ),
        );
        expect(results[5].summary, contains('Login from Devices'));
        expect(harness.output, isNot(contains('Invalid OAuth')));
        expect(harness.output, isNot(contains(facebookClientToken)));
        expect(
          harness.services.methods,
          isNot(contains('accounts:signInWithIdp')),
        );
      },
    );

    test(
      'Login from Devices off (code 3): FAIL that names the setting',
      () async {
        harness = created = Harness();
        harness.graph.loginAnswer = (
          400,
          <String, Object?>{
            'error': <String, Object?>{
              'message': 'Invalid API method',
              'code': 3,
            },
          },
        );
        final List<CheckResult> results = await harness.run(
          only: <String>{'facebook-device'},
        );

        expect(results[5].outcome, Outcome.fail);
        expect(
          results[5].summary,
          startsWith(
            'invalid-oauth-response, Facebook deviceLoginDisabled HTTP 400 error 3',
          ),
        );
        expect(
          results[5].summary,
          contains('Turn on Facebook Login, Settings, Login from Devices'),
        );
      },
    );

    test('a malformed FACEBOOK_APP_ID is refused before any request', () async {
      harness = created = Harness(
        environment: <String, String>{
          ...fullEnvironment(),
          'FACEBOOK_APP_ID': 'my-app',
        },
      );
      final List<CheckResult> results = await harness.run(
        only: <String>{'facebook-device'},
      );

      expect(results[5].outcome, Outcome.fail);
      expect(
        results[5].summary,
        startsWith('ArgumentError (clientAccessToken)'),
      );
      expect(
        results[5].summary,
        contains('FACEBOOK_APP_ID must be the app id'),
      );
      expect(harness.graph.requests, isEmpty);
      expect(harness.output, isNot(contains(facebookClientToken)));
    });
  });

  test(
    'apple-web: no relay refuses first; then the relay\'s token, the raw nonce and revokeTokenWithAuthorizationCode with redirectUri',
    () async {
      harness = created = Harness();
      final List<CheckResult> results = await harness.run(
        only: <String>{'apple-web'},
      );
      expect(results.last.outcome, Outcome.pass, reason: harness.output);
      final Uri authorization = harness.browser.shown.single;
      expect(authorization.host, 'appleid.apple.com');
      expect(authorization.queryParameters['client_id'], appleServicesId);
      expect(authorization.queryParameters['redirect_uri'], appleReturnUrl);
      expect(authorization.queryParameters['response_mode'], 'form_post');
      final Map<String, String> idp = Uri.splitQueryString(
        harness.services.bodiesOf('accounts:signInWithIdp').single['postBody']!
            as String,
      );
      expect(idp['providerId'], 'apple.com');
      expect(
        sha256.convert(utf8.encode(idp['nonce']!)).toString(),
        authorization.queryParameters['nonce'],
      );
      final Map<String, Object?> revoke = harness.services
          .bodiesOf('accounts:revokeToken')
          .single;
      expect(revoke['token'], appleCode);
      expect(revoke['tokenType'], '3');
      expect(revoke['redirectUri'], appleReturnUrl);
      expect(harness.output, isNot(contains(appleCode)));
    },
  );

  test(
    'checks without their variables are skipped and say which ones',
    () async {
      harness = created = Harness(
        environment: <String, String>{'RECAPTCHA_SITE_KEY': siteKey},
      );
      final List<CheckResult> results = await harness.run();

      expect(outcomes(results), <String, Outcome>{
        'google-discovery': Outcome.skipped,
        'google-discovery-cache': Outcome.skipped,
        'github': Outcome.skipped,
        'recaptcha-v2': Outcome.pass,
        'recaptcha-enterprise': Outcome.skipped,
        'facebook-device': Outcome.skipped,
        'apple-no-relay': Outcome.pass,
        'apple-web': Outcome.skipped,
      });
      expect(results[2].summary, contains('GITHUB_CLIENT_SECRET'));
      // Without Firebase, the v2 check does not ask for the project's key.
      expect(harness.services.requests, isEmpty);
    },
  );

  test(
    'nothing secret is printed, and the temporary directory is removed',
    () async {
      harness = created = Harness();
      await harness.run();
      final String printed = <String>[
        ...planLines(KitConfig.fromEnvironment(harness.environment)),
        harness.output,
      ].join('\n');
      for (final String secret in secrets) {
        expect(printed, isNot(contains(secret)));
      }
      expect(harness.root.listSync(), isEmpty);
      expect(harness.output, contains('removed the temporary cache directory'));
    },
  );

  test(
    'a cancel stops the waiting sign-in, skips the rest and cleans up',
    () async {
      harness = created = Harness();
      harness.browser.answers = false;
      final Completer<void> cancel = Completer<void>();
      final Stopwatch watch = Stopwatch()..start();
      final Future<List<CheckResult>> run = harness.run(cancel: cancel.future);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      cancel.complete();
      final List<CheckResult> results = await run;

      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(results, isEmpty);
      expect(harness.output, contains('(interrupted)'));
      expect(harness.root.listSync(), isEmpty);
    },
  );

  test(
    'a run ends: nothing it opened keeps the process alive afterwards',
    () async {
      harness = created = Harness();
      final ReceivePort exit = ReceivePort();
      final ReceivePort errors = ReceivePort();
      final List<Object?> failures = <Object?>[];
      errors.listen(failures.add);
      addTearDown(() {
        exit.close();
        errors.close();
      });
      final Stopwatch watch = Stopwatch()..start();
      await Isolate.spawn(
        _runKitAgainstFakes,
        harness.root.path,
        onExit: exit.sendPort,
        onError: errors.sendPort,
      );
      await exit.first.timeout(const Duration(seconds: 60));
      expect(failures, isEmpty);
      // The loopback servers, the discovery fetches, the Auth clients and their timers are all closed:
      // the isolate does not wait for the five-minute flow timeout or a 30-second request timeout.
      expect(watch.elapsed, lessThan(const Duration(seconds: 15)));
    },
  );
}

/// Runs every check in its own isolate, which ends only when the kit left nothing open.
Future<void> _runKitAgainstFakes(String root) async {
  final FakeBrowser browser = FakeBrowser();
  final FakeServices services = FakeServices(browser);
  // As in Harness.run: the fake browser answers at once, and the test bounds the whole run.
  final List<CheckResult> results =
      await const LoopbackSettings(launchHold: Duration.zero).run(
        () => runKit(
          KitConfig.fromEnvironment(fullEnvironment()),
          client: services.client,
          discoveryGet: FakeDiscovery().get,
          oauthPresenter: browser.presenter,
          recaptchaPresenter: FakeRecaptcha(),
          facebookPost: FakeGraph().post,
          temporaryRoot: Directory(root),
          out: (String _) {},
        ),
      );
  if (results.any((CheckResult r) => r.outcome != Outcome.pass)) {
    throw StateError('a check did not pass: $results');
  }
  services.client.close();
}
