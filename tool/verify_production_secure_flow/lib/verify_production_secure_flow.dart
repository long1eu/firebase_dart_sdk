/// The production verification kit of `secure_flow` and of the loopback and device sign-ins of
/// `firebase_auth_providers_dart`: real browser round trips (and a Facebook device sign-in) that the
/// unit tests, which run against fake providers, cannot make.
///
/// See `tool/verify_production_secure_flow/README.md` for what it needs and how to read its report.
/// `bin/verify_production_secure_flow.dart` is the command line; [runKit] is the part the tests
/// drive with fakes.
///
/// Nothing here prints a credential: client secrets, client tokens, site keys, codes, tokens and the
/// API key are read from the environment and never written out (the one exception is the short
/// user code of the Facebook device sign-in, which the person must read to type it). Lines show lengths, error codes, HTTP statuses
/// and host names.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:secure_flow/secure_flow.dart' show OAuthFlow, SecurePage;

/// The issuer whose discovery document the first check reads.
final Uri googleIssuer = Uri.parse('https://accounts.google.com');

/// The value of `RECAPTCHA_SITE_KEY` or `RECAPTCHA_ENTERPRISE_SITE_KEY` that stands for the key
/// the project itself names (`v1/recaptchaParams`, `v2/recaptchaConfig`).
const String projectKeyValue = 'project';

/// How long a request of the kit's own (the Google code exchange) may take.
const Duration requestTimeout = Duration(seconds: 30);

/// The outcome of a check.
enum Outcome {
  /// What the check looks for happened.
  pass('PASS'),

  /// The code or the service misbehaved; the line says how.
  fail('FAIL'),

  /// The check could not come to a result; the line says what to change.
  inconclusive('INCONCLUSIVE'),

  /// The check did not run: a variable is missing, `--only` left it out, or a check it needs did
  /// not get far enough.
  skipped('SKIPPED');

  const Outcome(this.label);

  /// The word in the report.
  final String label;
}

/// The result of one check.
final class CheckResult {
  /// A result of [id].
  const CheckResult(this.id, this.outcome, this.summary);

  /// The check's id, such as `google-discovery`.
  final String id;

  /// What came out.
  final Outcome outcome;

  /// One line of explanation, without credentials.
  final String summary;

  @override
  String toString() => '${outcome.label.padRight(12)} $id: $summary';
}

/// A check of the kit: its id, the variables it needs, and what the person sees.
final class KitCheck {
  const KitCheck._(this.id, this.variables, this.shows);

  /// The id on the command line (`--only`) and in the report.
  final String id;

  /// The environment variables it needs.
  final List<String> variables;

  /// What the person sees, for the plan: a phrase that follows "runs; ".
  final String shows;
}

/// The checks, in the order they run.
const List<KitCheck> checks = <KitCheck>[
  KitCheck._('google-discovery', <String>[
    'GOOGLE_DESKTOP_CLIENT_ID',
    'GOOGLE_DESKTOP_CLIENT_SECRET',
    'FIREBASE_API_KEY',
    'FIREBASE_TEST_PROJECT_ID',
  ], 'the browser shows one Google sign-in page'),
  KitCheck._('google-discovery-cache', <String>[
    'GOOGLE_DESKTOP_CLIENT_ID',
    'GOOGLE_DESKTOP_CLIENT_SECRET',
    'FIREBASE_API_KEY',
    'FIREBASE_TEST_PROJECT_ID',
  ], 'the browser shows nothing'),
  KitCheck._(
    'github',
    <String>[
      'GITHUB_CLIENT_ID',
      'GITHUB_CLIENT_SECRET',
      'FIREBASE_API_KEY',
      'FIREBASE_TEST_PROJECT_ID',
    ],
    'the browser shows one GitHub sign-in page (and one Google sign-in page when it links to an '
        'existing account)',
  ),
  KitCheck._('recaptcha-v2', <String>[
    'RECAPTCHA_SITE_KEY',
  ], 'the browser shows one reCAPTCHA checkbox page on localhost'),
  KitCheck._(
    'recaptcha-enterprise',
    <String>['RECAPTCHA_ENTERPRISE_SITE_KEY'],
    'the browser shows one reCAPTCHA Enterprise page on localhost (no checkbox)',
  ),
  KitCheck._(
    'facebook-device',
    <String>[
      'FACEBOOK_APP_ID',
      'FACEBOOK_CLIENT_TOKEN',
      'FIREBASE_API_KEY',
      'FIREBASE_TEST_PROJECT_ID',
    ],
    'no browser here: the report shows a code to type on Facebook\'s device page, on any device, '
        'within ten minutes',
  ),
  KitCheck._(
    'apple-no-relay',
    <String>[],
    'nothing: Sign in with Apple without a relay must refuse before anything is shown',
  ),
  KitCheck._(
    'apple-web',
    <String>[
      'APPLE_SERVICES_ID',
      'APPLE_RETURN_URL',
      'FIREBASE_API_KEY',
      'FIREBASE_TEST_PROJECT_ID',
    ],
    'the browser shows one Sign in with Apple page, and your relay hands the answer back',
  ),
];

/// The ids of [checks].
List<String> get checkIds => <String>[for (final KitCheck c in checks) c.id];

/// The kit's inputs, all from the environment.
final class KitConfig {
  /// A configuration from [environment] (empty values count as unset).
  KitConfig.fromEnvironment(Map<String, String> environment)
    : _values = <String, String>{
        for (final MapEntry<String, String> e in environment.entries)
          if (_names.contains(e.key) && e.value.trim().isNotEmpty)
            e.key: e.value.trim(),
      };

  static const Set<String> _names = <String>{
    'FIREBASE_API_KEY',
    'FIREBASE_TEST_PROJECT_ID',
    'GOOGLE_DESKTOP_CLIENT_ID',
    'GOOGLE_DESKTOP_CLIENT_SECRET',
    'GITHUB_CLIENT_ID',
    'GITHUB_CLIENT_SECRET',
    'RECAPTCHA_SITE_KEY',
    'RECAPTCHA_ENTERPRISE_SITE_KEY',
    'FACEBOOK_APP_ID',
    'FACEBOOK_CLIENT_TOKEN',
    'APPLE_SERVICES_ID',
    'APPLE_RETURN_URL',
  };

  final Map<String, String> _values;

  /// The value of [name], or null.
  String? operator [](String name) => _values[name];

  /// The Firebase project id (printed: it is not a credential).
  String? get projectId => _values['FIREBASE_TEST_PROJECT_ID'];

  /// Whether the Firebase variables are both set.
  bool get hasFirebase =>
      _values.containsKey('FIREBASE_API_KEY') &&
      _values.containsKey('FIREBASE_TEST_PROJECT_ID');

  /// The variables [check] needs that are not set; empty when it can run.
  List<String> missingFor(KitCheck check) {
    final List<String> missing = <String>[
      for (final String name in check.variables)
        if (!_values.containsKey(name)) name,
    ];
    final String? key = switch (check.id) {
      'recaptcha-v2' => _values['RECAPTCHA_SITE_KEY'],
      'recaptcha-enterprise' => _values['RECAPTCHA_ENTERPRISE_SITE_KEY'],
      _ => null,
    };
    if (key == projectKeyValue) {
      for (final String name in <String>[
        'FIREBASE_API_KEY',
        'FIREBASE_TEST_PROJECT_ID',
      ]) {
        if (!_values.containsKey(name)) {
          missing.add(name);
        }
      }
    }
    return missing;
  }
}

/// The plan: what the kit will do with [config], one line each. It holds no value of a
/// variable except the project id.
List<String> planLines(KitConfig config, {Set<String>? only}) {
  final List<String> lines = <String>[
    'secure_flow production verification kit',
    '  project id:   ${config.projectId ?? '(FIREBASE_TEST_PROJECT_ID not set)'}',
    '  credentials:  read from the environment; never printed',
  ];
  for (final KitCheck check in checks) {
    final String what;
    if (only != null && !only.contains(check.id)) {
      what = 'skipped (not in --only)';
    } else if (config.missingFor(check) case final List<String> missing
        when missing.isNotEmpty) {
      what = 'skipped (set ${missing.join(', ')})';
    } else {
      what = 'runs; ${check.shows}';
    }
    lines.add('  ${check.id.padRight(23)} $what');
  }
  lines
    ..add(
      '  it will:      sign in to the Firebase project with each provider that runs, then delete each '
      'account the run created (accounts that existed before are left alone); it creates no other '
      'resource, and changes no account that existed before except as the next line says',
    )
    ..add(
      config['GOOGLE_DESKTOP_CLIENT_ID'] != null &&
              config['GOOGLE_DESKTOP_CLIENT_SECRET'] != null
          ? '  existing account: when Firebase answers github that its email already has an account under '
                'other providers (one account per email), it signs in to that account with Google (the '
                'ID token of google-discovery, or one more Google sign-in page), links GitHub to it, '
                'checks the uid and the providers, then unlinks GitHub again if it linked it; that '
                'account is never deleted'
          : '  existing account: when Firebase answers github that its email already has an account under '
                'other providers, the check passes with a note and links nothing (linking needs '
                'GOOGLE_DESKTOP_CLIENT_ID and GOOGLE_DESKTOP_CLIENT_SECRET)',
    )
    ..add(
      '  local files:  the Google discovery document, cached in a new temporary directory that is '
      'deleted at the end',
    );
  return lines;
}

/// Thrown into a running check when the run is cancelled (Ctrl-C).
final class KitInterrupted implements Exception {
  /// The run was cancelled.
  const KitInterrupted();
}

/// A failure the kit describes itself; [message] holds no credential.
final class _KitFailure implements Exception {
  const _KitFailure(this.message);

  final String message;
}

/// One request of the discovery layer, as the kit saw it.
final class DiscoveryRequest {
  /// A request that was [conditional] and answered with [status].
  const DiscoveryRequest({required this.conditional, required this.status});

  /// Whether it carried `If-None-Match` or `If-Modified-Since`.
  final bool conditional;

  /// The HTTP status of the answer.
  final int status;
}

/// An account a check signed in to, to delete at the end of the check if the run created it.
final class _Account {
  _Account(this.check, this.auth, this.uid, {required this.isNew});

  final String check;
  final FirebaseUserAuth auth;
  final String uid;
  final bool isNew;
}

/// A Google sign-in of the run: the ID token, the token endpoint it was exchanged at, and how the
/// discovery document came.
typedef _GoogleSignIn = ({String idToken, Uri tokenEndpoint, String fetched});

/// Runs the checks of [config] that [only] selects (all when null) and returns their results, in
/// the order of [checks]. Lines go to [out] as each check ends.
///
/// The seams are for tests and default to the real thing: [client] for Firebase and the code
/// exchanges (closed at the end only when the kit made it), [discoveryGet] for the discovery
/// document (`dart:io`), [oauthPresenter] and [recaptchaPresenter] for the browser parts (the
/// best presenter of the environment), [facebookPost] for the Graph API of the Facebook device
/// sign-in (`dart:io`), [deviceCodePresenter] for its code (a line of [out]), [flowTimeout] for
/// each browser round trip (the device sign-in waits `facebookDeviceDefaultTimeout`), and
/// [temporaryRoot] for the directory of the discovery cache. When [cancel] completes, the running
/// check stops with [KitInterrupted], the rest are not run, and the clean-up still runs; the
/// results so far are returned.
///
/// Every account a check created is deleted when the check ends (`accounts:delete` with its ID
/// token), so that the next check does not find it; whatever is left is deleted at the end. The
/// temporary directory is removed at the end.
Future<List<CheckResult>> runKit(
  KitConfig config, {
  Set<String>? only,
  http.Client? client,
  OidcHttpGet? discoveryGet,
  SecurePresenter? oauthPresenter,
  SecurePresenter? recaptchaPresenter,
  DeviceHttpPost? facebookPost,
  SecurePresenter? deviceCodePresenter,
  Duration flowTimeout = const Duration(minutes: 5),
  Directory? temporaryRoot,
  Future<void>? cancel,
  void Function(String line) out = print,
}) async {
  final _Run run = _Run(
    config: config,
    client: client ?? http.Client(),
    ownsClient: client == null,
    discoveryGet: discoveryGet ?? ioDiscoveryGet,
    oauthPresenter: oauthPresenter,
    recaptchaPresenter: recaptchaPresenter,
    facebookPost: facebookPost,
    deviceCodePresenter: deviceCodePresenter,
    flowTimeout: flowTimeout,
    temporaryRoot: temporaryRoot ?? Directory.systemTemp,
    cancel: cancel,
    out: out,
  );
  final List<CheckResult> results = <CheckResult>[];
  void report(CheckResult result) {
    results.add(result);
    out('${results.length}. $result');
  }

  try {
    for (final KitCheck check in checks) {
      if (run.interrupted) {
        break;
      }
      if (only != null && !only.contains(check.id)) {
        report(
          CheckResult(check.id, Outcome.skipped, 'not selected by --only'),
        );
        continue;
      }
      final List<String> missing = config.missingFor(check);
      if (missing.isNotEmpty) {
        report(
          CheckResult(check.id, Outcome.skipped, 'set ${missing.join(', ')}'),
        );
        continue;
      }
      try {
        report(await run.check(check.id));
      } on KitInterrupted {
        run.interrupted = true;
      } finally {
        await run.deleteAccounts();
      }
    }
  } finally {
    await run.cleanUp();
  }
  final Map<Outcome, int> counts = <Outcome, int>{
    for (final Outcome o in Outcome.values)
      o: results.where((CheckResult r) => r.outcome == o).length,
  };
  out(
    'Summary: ${Outcome.values.map((Outcome o) => '${counts[o]} ${o.label}').join(', ')}'
    '${run.interrupted ? ' (interrupted)' : ''}'
    '${run.cleanUpFailed ? '; the clean-up did not finish, see above' : ''}',
  );
  return results;
}

/// The state of one run of the kit.
final class _Run {
  _Run({
    required this.config,
    required this.client,
    required this.ownsClient,
    required OidcHttpGet discoveryGet,
    required this.oauthPresenter,
    required this.recaptchaPresenter,
    required this.facebookPost,
    required this.deviceCodePresenter,
    required this.flowTimeout,
    required this.temporaryRoot,
    required this.cancel,
    required this.out,
  }) : _discoveryGet = discoveryGet {
    cancel?.then<void>(
      (_) => interrupted = true,
      onError: (Object _) => interrupted = true,
    );
  }

  final KitConfig config;
  final http.Client client;
  final bool ownsClient;
  final OidcHttpGet _discoveryGet;
  final SecurePresenter? oauthPresenter;
  final SecurePresenter? recaptchaPresenter;
  final DeviceHttpPost? facebookPost;
  final SecurePresenter? deviceCodePresenter;
  final Duration flowTimeout;
  final Directory temporaryRoot;
  final Future<void>? cancel;
  final void Function(String line) out;

  bool interrupted = false;
  bool cleanUpFailed = false;
  Directory? _directory;
  final List<FirebaseUserAuth> _auths = <FirebaseUserAuth>[];
  final List<_Account> _accounts = <_Account>[];

  /// The uids of accounts that existed before the run: never deleted, whatever another sign-in says.
  final Set<String> _kept = <String>{};

  /// The requests of the discovery layer since the last [discoveryLog] clear.
  final List<DiscoveryRequest> discoveryLog = <DiscoveryRequest>[];

  /// The private temporary directory, made on first use.
  Directory get directory =>
      _directory ??= temporaryRoot.createTempSync('secure_flow_kit_');

  String get cachePath =>
      '${directory.path}${Platform.pathSeparator}oidc_configuration.json';

  /// The discovery layer, recording each request in [discoveryLog].
  Future<OidcHttpResponse> recordingGet(
    Uri url,
    Map<String, String> headers,
    Future<void> abort,
  ) async {
    final OidcHttpResponse response = await _discoveryGet(url, headers, abort);
    discoveryLog.add(
      DiscoveryRequest(
        conditional:
            headers.containsKey('if-none-match') ||
            headers.containsKey('if-modified-since'),
        status: response.statusCode,
      ),
    );
    return response;
  }

  /// [action], or [KitInterrupted] as soon as [cancel] completes.
  Future<T> guard<T>(Future<T> action) {
    final Future<void>? stop = cancel;
    if (stop == null) {
      return action;
    }
    return Future.any<T>(<Future<T>>[
      action,
      stop.then<T>(
        (_) => throw const KitInterrupted(),
        onError: (Object _) => throw const KitInterrupted(),
      ),
    ]);
  }

  /// A new Auth client of the project, closed at the end of the run.
  FirebaseUserAuth newAuth({RecaptchaEnterpriseVerification? enterprise}) {
    final FirebaseUserAuth auth = FirebaseUserAuth(
      apiKey: config['FIREBASE_API_KEY']!,
      httpClient: client,
      recaptchaEnterprise: enterprise,
    );
    _auths.add(auth);
    return auth;
  }

  /// Remembers the account of [credential] for the clean-up (deleted when the backend says it is
  /// new, or when [created]), and returns how to describe it. Checks that the Firebase ID token is
  /// for the configured project.
  Future<String> signedIn(
    String check,
    FirebaseUserAuth auth,
    UserCredential credential, {
    bool created = false,
  }) async {
    final bool isNew =
        created || (credential.additionalUserInfo?.isNewUser ?? false);
    if (!isNew) {
      _kept.add(credential.uid);
    }
    _accounts.add(_Account(check, auth, credential.uid, isNew: isNew));
    final String token = (await auth.getAccessToken(forceRefresh: false)).token;
    final Object? audience = jwtClaims(token)?['aud'];
    if (audience != config.projectId) {
      throw const _KitFailure(
        'signed in, but the Firebase ID token is for another project than FIREBASE_TEST_PROJECT_ID: '
        'the API key belongs to another project',
      );
    }
    return 'Firebase uid of ${credential.uid.length} characters, '
        '${isNew ? 'a new account' : 'an account that existed before (it is kept)'}';
  }

  /// Deletes the accounts the last check created.
  Future<void> deleteAccounts() async {
    final List<_Account> accounts = List<_Account>.of(_accounts);
    _accounts.clear();
    for (final _Account account in accounts) {
      if (!account.isNew || _kept.contains(account.uid)) {
        out(
          '   clean-up: the ${account.check} account existed before the run; left in place',
        );
        continue;
      }
      try {
        await account.auth.deleteCurrentUser().timeout(requestTimeout);
        out('   clean-up: deleted the account ${account.check} created');
      } on Object catch (error) {
        cleanUpFailed = true;
        out(
          '   clean-up: could not delete the account ${account.check} created (${describe(error)}): '
          'delete uid ${account.uid} in the Firebase console (Authentication, Users)',
        );
      }
    }
  }

  /// Closes the clients and removes the temporary directory. Never throws.
  Future<void> cleanUp() async {
    await deleteAccounts();
    for (final FirebaseUserAuth auth in _auths) {
      try {
        await auth.dispose().timeout(const Duration(seconds: 10));
      } on Object catch (error) {
        out('   clean-up: an Auth client did not close (${describe(error)})');
      }
    }
    if (ownsClient) {
      client.close();
    }
    final Directory? directory = _directory;
    if (directory != null) {
      try {
        directory.deleteSync(recursive: true);
        out('   clean-up: removed the temporary cache directory');
      } on Object catch (error) {
        cleanUpFailed = true;
        out(
          '   clean-up: could not remove ${directory.path} (${describe(error)}); remove it by hand',
        );
      }
    }
  }

  Future<CheckResult> check(String id) async {
    try {
      final CheckResult result = await guard(switch (id) {
        'google-discovery' => _googleDiscovery(),
        'google-discovery-cache' => _googleDiscoveryCache(),
        'github' => _github(),
        'recaptcha-v2' => _recaptchaV2(),
        'recaptcha-enterprise' => _recaptchaEnterprise(),
        'facebook-device' => _facebookDevice(),
        'apple-no-relay' => _appleNoRelay(),
        'apple-web' => _appleWeb(),
        _ => throw ArgumentError.value(id, 'id', 'unknown check'),
      });
      return result;
    } on KitInterrupted {
      rethrow;
    } on SecureFlowCancelled {
      throw const KitInterrupted();
    } on _KitFailure catch (failure) {
      return CheckResult(id, Outcome.fail, failure.message);
    } on Object catch (error) {
      if (interrupted) {
        throw const KitInterrupted();
      }
      return CheckResult(id, Outcome.fail, '${describe(error)}${hint(error)}');
    }
  }

  // --- google-discovery -------------------------------------------------------------------------

  Future<CheckResult> _googleDiscovery() async {
    const String id = 'google-discovery';
    final _GoogleSignIn google = await _googleSignIn();
    final FirebaseUserAuth auth = newAuth();
    final UserCredential credential = await auth.signInWithCredential(
      GoogleAuthProvider.credential(idToken: google.idToken),
    );
    final String account = await signedIn(id, auth, credential);
    return CheckResult(
      id,
      Outcome.pass,
      'discovery document ${google.fetched}; code exchanged at '
      '${google.tokenEndpoint.host}${google.tokenEndpoint.path} '
      '(the document\'s token_endpoint) with PKCE; the ID token carries the nonce sent; '
      'signInWithIdp: $account',
    );
  }

  /// The Google ID token of the last [_googleSignIn] of the run, for the `github` check.
  String? _googleIdToken;

  /// One browser sign-in with Google through `OAuthFlow.discovery`, and the code exchange; keeps
  /// the ID token in [_googleIdToken].
  Future<_GoogleSignIn> _googleSignIn() async {
    final String clientId = config['GOOGLE_DESKTOP_CLIENT_ID']!;
    final String clientSecret = config['GOOGLE_DESKTOP_CLIENT_SECRET']!;
    final String state = randomString(32);
    final String codeVerifier = randomString(64);
    final String rawNonce = randomString(32);
    final String hashedNonce = sha256Hex(rawNonce);
    discoveryLog.clear();
    final OidcDiscovery discovery = OidcDiscovery(
      cache: FileOidcConfigurationCache(cachePath),
      httpGet: recordingGet,
    );
    Uri? tokenEndpoint;
    final OAuthFlow flow = OAuthFlow.discovery(
      providerId: GoogleAuthProvider.PROVIDER_ID,
      issuer: googleIssuer,
      discovery: discovery,
      state: state,
      rawNonce: rawNonce,
      hashedNonce: hashedNonce,
      authorizationUrl: (OidcConfiguration configuration, String redirectUri) =>
          configuration.authorizationEndpoint.replace(
            queryParameters: <String, String>{
              ...configuration.authorizationEndpoint.queryParameters,
              'client_id': clientId,
              'redirect_uri': redirectUri,
              'response_type': 'code',
              'scope': 'openid email',
              'state': state,
              'code_challenge': codeChallenge(codeVerifier),
              'code_challenge_method': 'S256',
              'nonce': hashedNonce,
              'prompt': 'select_account',
            },
          ),
      donePage: _donePage,
    );
    final String idToken = await flow
        .map((OAuthResult result) async {
          if (result is! OAuthRedirect) {
            throw const _KitFailure(
              'the flow returned the tokens of a provider app, not a redirect',
            );
          }
          final OidcConfiguration? configuration = result.configuration;
          if (configuration == null) {
            throw const _KitFailure(
              'the redirect carries no discovery document',
            );
          }
          tokenEndpoint = configuration.tokenEndpoint;
          return exchangeGoogleCode(
            client,
            result,
            configuration.tokenEndpoint,
            clientId: clientId,
            clientSecret: clientSecret,
            codeVerifier: codeVerifier,
            hashedNonce: hashedNonce,
          );
        })
        .run(presenter: oauthPresenter, timeout: flowTimeout, cancel: cancel);
    _googleIdToken = idToken;
    return (
      idToken: idToken,
      tokenEndpoint: tokenEndpoint!,
      fetched: _describeFirstFetch(discoveryLog),
    );
  }

  static String _describeFirstFetch(List<DiscoveryRequest> log) {
    if (log.isEmpty) {
      return 'from the cache (no request)';
    }
    final DiscoveryRequest first = log.first;
    return 'fetched (HTTP ${first.status}${first.conditional ? ', conditional' : ''})';
  }

  Future<CheckResult> _googleDiscoveryCache() async {
    const String id = 'google-discovery-cache';
    final Directory? directory = _directory;
    if (directory == null || !File(cachePath).existsSync()) {
      return const CheckResult(
        id,
        Outcome.skipped,
        'no cached document: google-discovery must fetch it in the same run',
      );
    }
    final FileOidcConfigurationCache cache = FileOidcConfigurationCache(
      cachePath,
    );
    final String? cacheControl = (await cache.read(
      googleIssuer,
    ))?.headers['cache-control'];
    discoveryLog.clear();
    // A new OidcDiscovery on the same file: what a second run of the program does.
    await OidcDiscovery(
      cache: cache,
      httpGet: recordingGet,
    ).fetch(googleIssuer, cancel: cancel);
    return cacheVerdict(id, discoveryLog, cacheControl: cacheControl);
  }

  // --- github -----------------------------------------------------------------------------------

  Future<CheckResult> _github() async {
    const String id = 'github';
    final FirebaseUserAuth auth = newAuth();
    // signInWithOAuthLoopback in two steps, so that the GitHub credential is at hand when Firebase
    // answers that the account exists.
    final OAuthLoopbackResult authorization = await authorizeWithOAuthLoopback(
      OAuthLoopbackProvider.github(
        clientId: config['GITHUB_CLIENT_ID']!,
        clientSecret: config['GITHUB_CLIENT_SECRET']!,
      ),
      presenter: oauthPresenter,
      timeout: flowTimeout,
      httpClient: client,
    );
    final UserCredential credential;
    try {
      credential = await auth.signInWithCredential(authorization.credential);
    } on FirebaseAuthException catch (error) {
      if (error.code == 'account-exists-with-different-credential') {
        return _githubToExistingAccount(id, authorization.credential, error);
      }
      rethrow;
    }
    final String account = await signedIn(id, auth, credential);
    return CheckResult(
      id,
      Outcome.pass,
      'GitHub loopback sign-in (redirect http://127.0.0.1:<port>, PKCE, client secret) and '
      'signInWithIdp with the access token: $account',
    );
  }

  /// Firebase answered the GitHub sign-in with `account-exists-with-different-credential`
  /// ([error]): the project keeps one account per email, and the account of the email uses other
  /// providers. With the Google client, the kit signs in to that account with Google, links
  /// [github] to it, checks the result, and unlinks GitHub again. It never deletes that account.
  Future<CheckResult> _githubToExistingAccount(
    String id,
    OAuthCredential github,
    FirebaseAuthException error,
  ) async {
    if (config['GOOGLE_DESKTOP_CLIENT_ID'] == null ||
        config['GOOGLE_DESKTOP_CLIENT_SECRET'] == null) {
      return CheckResult(
        id,
        Outcome.pass,
        'GitHub credential accepted by Firebase (the account exists with another provider); linking '
        'needs the google check\'s credentials (GOOGLE_DESKTOP_CLIENT_ID, '
        'GOOGLE_DESKTOP_CLIENT_SECRET)',
      );
    }
    final String? email = error.email;
    if (email == null) {
      return CheckResult(
        id,
        Outcome.inconclusive,
        'GitHub signed in, but Firebase answered account-exists-with-different-credential without '
        'naming the email, so the kit cannot tell which account to link to',
      );
    }
    // The ID token of google-discovery when it got one in this run, else one more browser sign-in.
    final String googleIdToken =
        _googleIdToken ?? (await _googleSignIn()).idToken;
    final Object? googleEmail = jwtClaims(googleIdToken)?['email'];
    if (googleEmail is! String ||
        googleEmail.toLowerCase() != email.toLowerCase()) {
      return CheckResult(
        id,
        Outcome.inconclusive,
        'GitHub signed in, and the project has an account with that email under other providers; '
        'the Google sign-in was with another email, so nothing was linked: sign in to Google with '
        'the account of the same email and run the check again',
      );
    }
    final FirebaseUserAuth auth = newAuth();
    final UserCredential google = await auth.signInWithCredential(
      GoogleAuthProvider.credential(idToken: googleIdToken),
    );
    await signedIn(id, auth, google);
    if (google.additionalUserInfo?.isNewUser ?? false) {
      return CheckResult(
        id,
        Outcome.inconclusive,
        'GitHub signed in, but the Google sign-in created a new account (deleted again) instead of '
        'landing on the account of that email: that account does not use Google, so nothing was '
        'linked',
      );
    }
    final String uid = google.uid;
    final bool hadGithub = _hasProvider(auth, GithubAuthProvider.PROVIDER_ID);
    bool linked = false;
    bool unlinked = true;
    CheckResult result;
    try {
      final UserCredential link = await auth.linkWithCredential(github);
      linked = true;
      if (link.uid != uid) {
        result = CheckResult(
          id,
          Outcome.fail,
          'linkWithIdp returned another uid (${link.uid}) than the existing account ($uid)',
        );
      } else if (!_hasProvider(auth, GithubAuthProvider.PROVIDER_ID)) {
        result = CheckResult(
          id,
          Outcome.fail,
          'linkWithIdp went through, but github.com is not among the providers of the account $uid',
        );
      } else {
        result = CheckResult(
          id,
          Outcome.pass,
          'GitHub sign-in linked to the existing account $uid, then unlinked',
        );
      }
    } on FirebaseAuthException catch (linkError) {
      // A link the backend made although the client then failed is still the run's to undo.
      try {
        await auth.reload().timeout(requestTimeout);
      } on Object {
        // The providers stay as last read.
      }
      linked = !hadGithub && _hasProvider(auth, GithubAuthProvider.PROVIDER_ID);
      result = linkError.code == 'provider-already-linked'
          ? CheckResult(
              id,
              Outcome.inconclusive,
              'GitHub signed in, but the existing account $uid has another GitHub identity linked '
              'already (provider-already-linked); nothing was changed',
            )
          : CheckResult(
              id,
              Outcome.fail,
              'linking GitHub to the existing account $uid failed: ${describe(linkError)}',
            );
    } finally {
      // Only a link this run made is undone.
      if (linked) {
        unlinked = await _unlinkGithub(auth, uid);
      }
    }
    if (!unlinked) {
      return CheckResult(
        id,
        Outcome.fail,
        'GitHub sign-in linked to the existing account $uid, but unlinking it again failed: '
        'see the clean-up line',
      );
    }
    return result;
  }

  static bool _hasProvider(FirebaseUserAuth auth, String providerId) =>
      auth.currentUser?.providerData.any(
        (UserInfo info) => info.providerId == providerId,
      ) ??
      false;

  /// Removes github.com from the account [uid] that [auth] is signed in to (`accounts:update`
  /// with `deleteProvider`); false when that failed.
  Future<bool> _unlinkGithub(FirebaseUserAuth auth, String uid) async {
    try {
      await auth.unlink(GithubAuthProvider.PROVIDER_ID).timeout(requestTimeout);
      out('   clean-up: unlinked github.com from the existing account $uid');
      return true;
    } on Object catch (error) {
      cleanUpFailed = true;
      out(
        '   clean-up: could not unlink github.com from the account $uid (${describe(error)}): '
        'remove its GitHub provider in the Firebase console (Authentication, Users)',
      );
      return false;
    }
  }

  // --- facebook-device --------------------------------------------------------------------------

  /// Facebook Login for Devices (`FacebookDeviceFlow`) and a Firebase sign-in with its access
  /// token (`signInWithFacebookDevice`). The code goes to [out]: the person types it on another
  /// device.
  Future<CheckResult> _facebookDevice() async {
    const String id = 'facebook-device';
    final FacebookDeviceFlow flow = FacebookDeviceFlow(
      clientAccessToken:
          '${config['FACEBOOK_APP_ID']}|${config['FACEBOOK_CLIENT_TOKEN']}',
      post: facebookPost,
    );
    final FirebaseUserAuth auth = newAuth();
    final UserCredential credential = await auth.signInWithFacebookDevice(
      flow,
      presenter:
          deviceCodePresenter ??
          DeviceCodeCallbackPresenter(
            (DeviceCode code) => out(
              '   $id: $code It expires in ${code.expiresIn.inSeconds} seconds.',
            ),
          ),
      // Not flowTimeout: the device sign-in waits as long as signInWithFacebookDevice does by
      // default, so that the code's own expiry (420 seconds at Facebook) ends it first.
      timeout: facebookDeviceDefaultTimeout,
      cancel: cancel,
    );
    final String account = await signedIn(id, auth, credential);
    return CheckResult(
      id,
      Outcome.pass,
      'Facebook Login for Devices (Graph API $facebookGraphApiVersion) gave an access token; '
      'signInWithIdp: $account',
    );
  }

  // --- apple-web --------------------------------------------------------------------------------

  /// Sign in with Apple without a relay or a provider app: `canSignInWithApple` is false, and
  /// `authorizeWithApple` throws `operation-not-supported-in-this-environment` without showing
  /// anything. Needs no variable and contacts nothing.
  Future<CheckResult> _appleNoRelay() async {
    const String id = 'apple-no-relay';
    final List<Uri> shown = <Uri>[];
    final CallbackPresenter recorder = CallbackPresenter(shown.add);
    if (canSignInWithApple(presenter: recorder)) {
      throw const _KitFailure('canSignInWithApple is true without a relay');
    }
    try {
      await authorizeWithApple(presenter: recorder);
    } on FirebaseAuthException catch (e) {
      if (e.code == 'operation-not-supported-in-this-environment' &&
          shown.isEmpty) {
        return const CheckResult(
          id,
          Outcome.pass,
          'canSignInWithApple is false and authorizeWithApple refused with '
          'operation-not-supported-in-this-environment; nothing was shown',
        );
      }
      throw _KitFailure(
        '${e.code}${shown.isEmpty ? '' : ', and a URL was shown'}',
      );
    }
    throw const _KitFailure(
      'without a relay, authorizeWithApple did not refuse to run',
    );
  }

  /// Sign in with Apple through the relay at `APPLE_RETURN_URL` (`AppleWebFlow`), then
  /// `signInWithIdp` with the ID token and the raw nonce, then `revokeToken` with the relay's code
  /// and `redirectUri`.
  Future<CheckResult> _appleWeb() async {
    const String id = 'apple-web';
    final AppleRelay relay;
    try {
      relay = AppleRelay(
        servicesId: config['APPLE_SERVICES_ID']!,
        returnUrl: Uri.parse(config['APPLE_RETURN_URL']!),
      );
    } on ArgumentError {
      throw const _KitFailure(
        'APPLE_SERVICES_ID or APPLE_RETURN_URL is not valid (an https URL on a domain)',
      );
    }
    final AppleSignInResult apple = await authorizeWithApple(
      relay: relay,
      presenter: oauthPresenter,
      timeout: flowTimeout,
      cancel: cancel,
    );
    final Map<String, Object?> claims =
        jwtClaims(apple.idToken) ?? const <String, Object?>{};
    final FirebaseUserAuth auth = newAuth();
    final UserCredential credential;
    try {
      credential = await auth.signInWithCredential(apple.credential);
    } on FirebaseAuthException catch (e) {
      if (e.code == 'invalid-credential') {
        throw _KitFailure(
          'invalid-credential: the Apple provider\'s Services ID in Firebase is not APPLE_SERVICES_ID, '
          'or the provider is off',
        );
      }
      rethrow;
    }
    final String account = await signedIn(id, auth, credential);
    final String details =
        'aud is the Services ID and the nonce matched; email ${claims['email'] == null ? 'absent' : 'present'}; '
        '${apple.user == null ? 'not the first authorization (no user)' : 'first authorization (user sent)'}';
    final String? code = apple.authorizationCode;
    if (code == null) {
      return CheckResult(
        id,
        Outcome.inconclusive,
        '$details; signInWithIdp: $account; Apple sent no code, so revokeToken was not tried',
      );
    }
    try {
      await auth.revokeToken(code, redirectUri: apple.redirectUri);
    } on FirebaseAuthException catch (e) {
      return CheckResult(
        id,
        Outcome.fail,
        '$details; signInWithIdp: $account; revokeToken with redirectUri: ${describe(e)} (check '
        'the OAuth code flow configuration of the Apple provider: team ID, key ID, private key)',
      );
    }
    return CheckResult(
      id,
      Outcome.pass,
      '$details; signInWithIdp: $account; revokeToken with the relay\'s code and redirectUri passed',
    );
  }

  // --- recaptcha-v2 -----------------------------------------------------------------------------

  Future<CheckResult> _recaptchaV2() async {
    const String id = 'recaptcha-v2';
    String siteKey = config['RECAPTCHA_SITE_KEY']!;
    final String keyNote;
    if (siteKey == projectKeyValue) {
      siteKey = await newAuth().getRecaptchaSiteKey();
      keyNote = 'the project\'s own key (v1/recaptchaParams)';
    } else if (config.hasFirebase) {
      String? projectKey;
      try {
        projectKey = await newAuth().getRecaptchaSiteKey();
      } on FirebaseAuthException {
        projectKey = null;
      }
      keyNote = projectKey == null
          ? 'RECAPTCHA_SITE_KEY (the project\'s key could not be read to compare)'
          : projectKey == siteKey
          ? 'RECAPTCHA_SITE_KEY, which is the project\'s own key'
          : 'RECAPTCHA_SITE_KEY, which is not the project\'s key (Firebase verifies tokens of its '
                'own key only; set RECAPTCHA_SITE_KEY=project to try that one)';
    } else {
      keyNote = 'RECAPTCHA_SITE_KEY';
    }
    final AppVerification verification = AppVerification.recaptchaV2Loopback(
      presenter: recaptchaPresenter,
      timeout: flowTimeout,
    );
    final RecaptchaV2TokenSource source =
        (verification as RecaptchaV2Verification).token;
    final String token = await Future<String>.sync(
      () => source(
        RecaptchaV2Request(
          siteKey: siteKey,
          action: RecaptchaAction.sendVerificationCode,
        ),
      ),
    );
    if (token.isEmpty) {
      return const CheckResult(
        id,
        Outcome.fail,
        'the page posted back an empty token',
      );
    }
    return CheckResult(
      id,
      Outcome.pass,
      'Google issued a token on localhost (${token.length} characters) for $keyNote. Whether Firebase '
      'accepts it was not checked: only accounts:sendVerificationCode takes a v2 token, and it sends '
      'an SMS (a test phone number needs no proof, so it would prove nothing)',
    );
  }

  // --- recaptcha-enterprise ---------------------------------------------------------------------

  Future<CheckResult> _recaptchaEnterprise() async {
    const String id = 'recaptcha-enterprise';
    String siteKey = config['RECAPTCHA_ENTERPRISE_SITE_KEY']!;
    int tokens = 0;
    int lastLength = 0;
    Future<String> enterpriseToken(
      String key,
      String action,
      String? language,
    ) async {
      final String token =
          await RecaptchaFlow.enterprise(
            siteKey: key,
            action: action,
            languageCode: language,
          ).run(
            presenter: recaptchaPresenter,
            timeout: flowTimeout,
            cancel: cancel,
          );
      tokens += 1;
      lastLength = token.length;
      return token;
    }

    String firebaseNote =
        'set FIREBASE_API_KEY and FIREBASE_TEST_PROJECT_ID to have Firebase check it';
    if (config.hasFirebase) {
      final FirebaseUserAuth auth = newAuth(
        enterprise: RecaptchaEnterpriseVerification(
          (RecaptchaEnterpriseRequest request) => enterpriseToken(
            request.siteKey ?? siteKey,
            request.action.value,
            request.languageCode,
          ),
        ),
      );
      final RecaptchaConfig recaptcha = await auth.initializeRecaptchaConfig();
      final String? projectKey = recaptcha.siteKey;
      if (siteKey == projectKeyValue) {
        if (projectKey == null) {
          return const CheckResult(
            id,
            Outcome.skipped,
            'RECAPTCHA_ENTERPRISE_SITE_KEY=project, but the project has no reCAPTCHA Enterprise key '
            '(v2/recaptchaConfig names none)',
          );
        }
        siteKey = projectKey;
      }
      final RecaptchaEnforcementState? state = recaptcha.enforcementState(
        RecaptchaProvider.emailPassword,
      );
      if (projectKey != siteKey) {
        firebaseNote = projectKey == null
            ? 'the project has no reCAPTCHA Enterprise key'
            : 'RECAPTCHA_ENTERPRISE_SITE_KEY is not the project\'s Enterprise key (set it to '
                  '"project" to use that one)';
      } else if (state != RecaptchaEnforcementState.enforce &&
          state != RecaptchaEnforcementState.audit) {
        firebaseNote =
            'email and password is not protected by reCAPTCHA Enterprise in the project '
            '(${state?.value ?? 'not named'}); set it to ENFORCE to have Firebase check a token';
      } else {
        return _enterpriseSignUp(id, auth, state!, () => (tokens, lastLength));
      }
    }
    final String token = await enterpriseToken(
      siteKey,
      RecaptchaAction.signUpPassword.value,
      null,
    );
    return CheckResult(
      id,
      Outcome.pass,
      'Google issued an Enterprise token on localhost (${token.length} characters). Whether Firebase '
      'accepts it was not checked: $firebaseNote',
    );
  }

  /// A password sign-up of a new random account, which the client sends with a token of its
  /// Enterprise source because [state] protects email and password.
  Future<CheckResult> _enterpriseSignUp(
    String id,
    FirebaseUserAuth auth,
    RecaptchaEnforcementState state,
    (int, int) Function() tokens,
  ) async {
    final UserCredential credential;
    try {
      credential = await auth.createUserWithEmailAndPassword(
        email: 'secure-flow-kit-${randomString(12).toLowerCase()}@example.com',
        password: randomString(24),
      );
    } on FirebaseAuthException catch (error) {
      final (int count, _) = tokens();
      if (error.code == 'operation-not-allowed') {
        return CheckResult(
          id,
          Outcome.inconclusive,
          '$count token(s) issued, but Email/Password sign-in is not enabled in the project '
          '(operation-not-allowed): enable it, or set the protection of email and password to OFF '
          'to check the token alone',
        );
      }
      return CheckResult(
        id,
        Outcome.fail,
        '$count token(s) issued on localhost; Firebase refused the sign-up under ${state.value}: '
        '${describe(error)}',
      );
    }
    final (int count, int length) = tokens();
    // A sign-up with a new random address: the account is the run's own.
    final String account = await signedIn(id, auth, credential, created: true);
    if (count == 0) {
      return CheckResult(
        id,
        Outcome.fail,
        'the sign-up went through without asking for a token under ${state.value}: $account',
      );
    }
    return CheckResult(
      id,
      Outcome.pass,
      'Google issued an Enterprise token on localhost ($length characters, $count asked for) and '
      '${state == RecaptchaEnforcementState.enforce ? 'Firebase accepted it: a password sign-up under ENFORCE went through' : 'the sign-up went through under AUDIT, which does not refuse a bad token: Firebase acceptance is not proven'}; '
      '$account',
    );
  }
}

const SecurePage _donePage = SecurePage.message(
  title: 'Signed in',
  text: 'The kit continues in the terminal. You can close this window.',
);

/// What the second discovery fetch on the same cache file shows, from its requests [log].
CheckResult cacheVerdict(
  String id,
  List<DiscoveryRequest> log, {
  String? cacheControl,
}) {
  final String headers = cacheControl == null
      ? 'no Cache-Control'
      : 'Cache-Control: $cacheControl';
  if (log.isEmpty) {
    return CheckResult(
      id,
      Outcome.pass,
      'fresh from the cache file, without a request ($headers)',
    );
  }
  if (log.length == 1 && log.single.conditional && log.single.status == 304) {
    return CheckResult(
      id,
      Outcome.pass,
      'revalidated with one conditional GET: HTTP 304, the cached document was kept ($headers)',
    );
  }
  if (log.length == 1 && log.single.conditional && log.single.status == 200) {
    return CheckResult(
      id,
      Outcome.inconclusive,
      'revalidated with one conditional GET, but the answer was HTTP 200 and replaced the document '
      '(it changed, or the server ignores the validators); run the kit again ($headers)',
    );
  }
  return CheckResult(
    id,
    Outcome.fail,
    'the second fetch sent ${log.length} request(s) '
    '(${log.map((DiscoveryRequest r) => '${r.conditional ? 'conditional' : 'unconditional'} HTTP ${r.status}').join(', ')}): '
    'the cached document was not used ($headers)',
  );
}

/// Exchanges the code of [redirect] at [tokenEndpoint] (RFC 6749 section 4.1.3, with PKCE and the
/// client secret of a Google Desktop client) and returns the ID token, after checking that its
/// `nonce` claim is [hashedNonce], its `aud` is [clientId] and its `iss` is Google. The signature
/// is not checked here: Firebase checks it at sign-in.
Future<String> exchangeGoogleCode(
  http.Client client,
  OAuthRedirect redirect,
  Uri tokenEndpoint, {
  required String clientId,
  required String clientSecret,
  required String codeVerifier,
  required String hashedNonce,
}) async {
  final String? error = redirect.parameters['error'];
  if (error != null) {
    throw _KitFailure('Google answered the sign-in with error ${_code(error)}');
  }
  final String? code = redirect.parameters['code'];
  if (code == null || code.isEmpty) {
    throw const _KitFailure('the redirect carried no code');
  }
  final http.Response response;
  try {
    response = await client
        .post(
          tokenEndpoint,
          headers: <String, String>{'accept': 'application/json'},
          body: <String, String>{
            'grant_type': 'authorization_code',
            'code': code,
            'redirect_uri': redirect.redirectUri,
            'client_id': clientId,
            'client_secret': clientSecret,
            'code_verifier': codeVerifier,
          },
        )
        .timeout(requestTimeout);
  } on TimeoutException {
    throw const _KitFailure('the token endpoint did not answer in 30 seconds');
  } on Exception catch (e) {
    throw _KitFailure('the code exchange failed (${e.runtimeType})');
  }
  Object? body;
  try {
    body = jsonDecode(response.body);
  } on FormatException {
    body = null;
  }
  if (response.statusCode != 200 || body is! Map<String, Object?>) {
    final Object? oauthError = body is Map<String, Object?>
        ? body['error']
        : null;
    throw _KitFailure(
      'the token endpoint answered HTTP ${response.statusCode}'
      '${oauthError is String ? ' (${_code(oauthError)})' : ''}',
    );
  }
  final Object? idToken = body['id_token'];
  if (idToken is! String || idToken.isEmpty) {
    throw const _KitFailure('the token endpoint returned no ID token');
  }
  final Map<String, Object?>? claims = jwtClaims(idToken);
  if (claims == null) {
    throw const _KitFailure('the ID token is not a JWT');
  }
  final Object? nonce = claims['nonce'];
  if (nonce is! String || !_constantTimeEquals(nonce, hashedNonce)) {
    throw _KitFailure(
      nonce == null
          ? 'the ID token carries no nonce'
          : 'the ID token carries another nonce than the one sent',
    );
  }
  if (claims['aud'] != clientId) {
    throw const _KitFailure(
      'the ID token is for another client than GOOGLE_DESKTOP_CLIENT_ID',
    );
  }
  final Object? issuer = claims['iss'];
  if (issuer != 'https://accounts.google.com' &&
      issuer != 'accounts.google.com') {
    throw const _KitFailure('the ID token has another issuer than Google');
  }
  return idToken;
}

/// The text of [error] that is safe to print: codes, statuses and reasons, never a message that
/// could quote a server's answer.
String describe(Object error) {
  return switch (error) {
    FirebaseAuthException() => <String>[
      error.code,
      if (error.serverCode != null && error.serverCode != error.code)
        'server ${error.serverCode}',
      if (error.httpStatus != null) 'HTTP ${error.httpStatus}',
      if (error.cause case final FacebookDeviceFailure failure)
        _describeFacebook(failure),
    ].join(', '),
    FacebookDeviceFailure() => _describeFacebook(error),
    OidcDiscoveryException() =>
      'discovery failed: ${error.reason.name}'
          '${error.statusCode == null ? '' : ' (HTTP ${error.statusCode})'}',
    SecureFlowTimeout() =>
      'no answer within ${error.timeout.inSeconds} seconds'
          '${error.hint == null ? '' : ' (${error.hint})'}',
    SecureFlowNoPresenter() =>
      'no browser to show the page in (SecureFlowNoPresenter): run the kit on a machine with a desktop',
    SecureFlowRefused() => 'the presenter was refused (SecureFlowRefused)',
    RecaptchaFailure() => 'reCAPTCHA failed: ${error.reason.name}',
    _KitFailure() => error.message,
    TimeoutException() => 'timed out',
    ArgumentError() => 'ArgumentError (${error.name})',
    _ => error.runtimeType.toString(),
  };
}

String _describeFacebook(FacebookDeviceFailure failure) => <String>[
  'Facebook ${failure.reason.name}',
  if (failure.statusCode != null) 'HTTP ${failure.statusCode}',
  if (failure.errorCode != null) 'error ${failure.errorCode}',
  if (failure.errorSubcode != null) 'subcode ${failure.errorSubcode}',
].join(' ');

/// What to look at for [error], or an empty string.
String hint(Object error) {
  final String? code = error is FirebaseAuthException ? error.code : null;
  if (error is SecureFlowTimeout || code == 'timeout') {
    return '. If the page said "Invalid domain for site key", add localhost to the key\'s domains; '
        'if it said "redirect_uri_mismatch" or "not associated with this application", see the '
        'checklist of the README; for facebook-device, enter the code on Facebook\'s device page '
        'before it expires';
  }
  return switch (code) {
    'invalid-credential' =>
      '. The token endpoint or Firebase refused the credential: check the client id and secret, and '
          'that the same client is set for the provider in the Firebase console',
    'operation-not-allowed' =>
      '. The provider is not enabled in Firebase Authentication',
    'invalid-api-key' ||
    'api-key-not-valid' => '. Check FIREBASE_API_KEY and its API restrictions',
    'invalid-oauth-response'
        when error is FirebaseAuthException &&
            error.cause is FacebookDeviceFailure &&
            (error.cause! as FacebookDeviceFailure).reason ==
                FacebookDeviceFailureReason.deviceLoginDisabled =>
      '. Turn on Facebook Login, Settings, Login from Devices in the Meta app dashboard',
    'invalid-oauth-response'
        when error is FirebaseAuthException &&
            error.cause is FacebookDeviceFailure =>
      '. Facebook refused the device sign-in: check FACEBOOK_APP_ID, FACEBOOK_CLIENT_TOKEN (the '
          'client token of App settings, Advanced, not the app secret) and that Facebook Login, '
          'Settings, Login from Devices is Yes',
    _ when error is ArgumentError && error.name == 'clientAccessToken' =>
      '. FACEBOOK_APP_ID must be the app id (digits) and FACEBOOK_CLIENT_TOKEN the client token',
    _ => '',
  };
}

/// The claims of [jwt], unverified, or null when it is not a JWT.
Map<String, Object?>? jwtClaims(String jwt) {
  final List<String> parts = jwt.split('.');
  if (parts.length != 3) {
    return null;
  }
  try {
    final Object? claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    return claims is Map<String, Object?> ? claims : null;
  } on FormatException {
    return null;
  }
}

final Random _random = Random.secure();
const String _alphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';

/// [length] random characters of RFC 3986's unreserved set.
String randomString(int length) => String.fromCharCodes(<int>[
  for (int i = 0; i < length; i++)
    _alphabet.codeUnitAt(_random.nextInt(_alphabet.length)),
]);

/// The SHA-256 of [value] in hex: the nonce sent to Google.
String sha256Hex(String value) => sha256.convert(utf8.encode(value)).toString();

/// The S256 code challenge of RFC 7636.
String codeChallenge(String verifier) => base64Url
    .encode(sha256.convert(ascii.encode(verifier)).bytes)
    .replaceAll('=', '');

bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  int difference = 0;
  for (int i = 0; i < a.length; i++) {
    difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return difference == 0;
}

/// [text] when it looks like an OAuth error code, else `(not shown)`.
String _code(String text) =>
    text.length <= 64 && RegExp(r'^[\w.\-]+$').hasMatch(text)
    ? text
    : '(not shown)';

/// The discovery layer of the kit: one GET with `dart:io` (certificates checked, redirects not
/// followed), closed when [abort] completes. The same as `secure_flow`'s default, which is not
/// exported, so that the kit can record each request.
Future<OidcHttpResponse> ioDiscoveryGet(
  Uri url,
  Map<String, String> headers,
  Future<void> abort,
) async {
  final HttpClient client = HttpClient();
  unawaited(abort.then<void>((_) => client.close(force: true)));
  final HttpClientRequest request = await client.getUrl(url);
  request.followRedirects = false;
  headers.forEach(request.headers.set);
  final HttpClientResponse response = await request.close();
  final Map<String, String> values = <String, String>{};
  response.headers.forEach((String name, List<String> list) {
    values[name] = list.join(', ');
  });
  return OidcHttpResponse(
    statusCode: response.statusCode,
    headers: values,
    body: response,
  );
}
