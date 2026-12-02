// Fakes for the kit: Google, GitHub and Firebase Auth behind one MockClient, the discovery layer,
// a browser that follows the OAuth redirect itself, and a reCAPTCHA presenter that returns a
// token. No request leaves the process; the only sockets are the kit's own loopback servers.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:secure_flow/secure_flow.dart'
    show RecaptchaPresenter, RecaptchaRequest;

const String projectId = 'demo-kit';
const String apiKey = 'AIzaFakeKitKey0123456789';
const String googleClientId = 'google-client.apps.googleusercontent.com';
const String googleSecret = 'GOCSPX-google-secret-value';
const String githubClientId = 'Iv1.github-client';
const String githubSecret = 'github-secret-value-0123456789';
const String siteKey = '6LcFakeV2SiteKey_for_the_kit_tests000001';
const String projectSiteKey = '6LcProjectV2SiteKey_of_the_fake_project01';
const String enterpriseKey = '6LeFakeEnterpriseKey_for_the_kit_tests01';
const String recaptchaToken = 'recaptcha-token-value-from-the-fake-page';
const String facebookAppId = '1234567890123';
const String facebookClientToken = 'fbclienttoken0123456789abcdef0000';
const String facebookDeviceCode = 'the-facebook-device-code-0123';
const String facebookUserCode = 'A1NWZ9';
const String facebookAccessToken = 'EAAB-facebook-user-access-token';
const String appleServicesId = 'com.example.kit.web';
const String appleReturnUrl = 'https://apple-relay.example.com/apple';
const String appleCode = 'the-apple-authorization-code';

/// Every value the kit must never print.
const List<String> secrets = <String>[
  apiKey,
  googleSecret,
  githubSecret,
  siteKey,
  projectSiteKey,
  enterpriseKey,
  recaptchaToken,
  'the-google-code',
  'the-github-code',
  'gho_github_access_token',
  facebookClientToken,
  facebookDeviceCode,
  facebookAccessToken,
  appleCode,
];

/// The environment of a run with every check configured.
Map<String, String> fullEnvironment() => <String, String>{
  'FIREBASE_API_KEY': apiKey,
  'FIREBASE_TEST_PROJECT_ID': projectId,
  'GOOGLE_DESKTOP_CLIENT_ID': googleClientId,
  'GOOGLE_DESKTOP_CLIENT_SECRET': googleSecret,
  'GITHUB_CLIENT_ID': githubClientId,
  'GITHUB_CLIENT_SECRET': githubSecret,
  'RECAPTCHA_SITE_KEY': siteKey,
  'RECAPTCHA_ENTERPRISE_SITE_KEY': enterpriseKey,
  'FACEBOOK_APP_ID': facebookAppId,
  'FACEBOOK_CLIENT_TOKEN': facebookClientToken,
  'APPLE_SERVICES_ID': appleServicesId,
  'APPLE_RETURN_URL': appleReturnUrl,
};

String _part(Object json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// An unsigned JWT with [claims].
String jwt(Map<String, Object?> claims) =>
    '${_part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.${_part(claims)}.sig';

/// [token] with its payload padded with `=`, as base64 (not base64url of a JWT) writes it. The
/// claims are the same ones; a `pad` claim makes the length need padding.
String padded(String token) {
  final List<String> parts = token.split('.');
  final Map<String, Object?> claims =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))))
          as Map<String, Object?>;
  for (int i = 0; ; i++) {
    final String payload = base64Url.encode(
      utf8.encode(jsonEncode(<String, Object?>{...claims, 'pad': 'x' * i})),
    );
    if (payload.endsWith('=')) {
      return '${parts[0]}.$payload.${parts[2]}';
    }
  }
}

/// [token] with a header that is JSON but not an object.
String withStringHeader(String token) {
  final List<String> parts = token.split('.');
  return '${_part('RS256')}.${parts[1]}.${parts[2]}';
}

/// The discovery document of Google, as the fake serves it.
const Map<String, Object?> googleDocument = <String, Object?>{
  'issuer': 'https://accounts.google.com',
  'authorization_endpoint': 'https://accounts.google.com/o/oauth2/v2/auth',
  'token_endpoint': 'https://oauth2.googleapis.com/token',
  'jwks_uri': 'https://www.googleapis.com/oauth2/v3/certs',
};

/// The discovery endpoint: answers with [headers] (Google's by default: an hour of freshness, no
/// ETag), and 304 to a conditional request when [notModified] is set.
final class FakeDiscovery {
  FakeDiscovery({Map<String, String>? headers, this.notModified = false})
    : headers =
          headers ??
          <String, String>{
            'cache-control': 'public, max-age=3600',
            'content-type': 'application/json; charset=utf-8',
          };

  final Map<String, String> headers;
  final bool notModified;
  final List<Map<String, String>> requests = <Map<String, String>>[];

  Future<OidcHttpResponse> get(
    Uri url,
    Map<String, String> requestHeaders,
    Future<void> abort,
  ) async {
    requests.add(requestHeaders);
    final bool conditional =
        requestHeaders.containsKey('if-none-match') ||
        requestHeaders.containsKey('if-modified-since');
    if (conditional && notModified) {
      return OidcHttpResponse(
        statusCode: 304,
        headers: <String, String>{'cache-control': headers['cache-control']!},
        body: const Stream<List<int>>.empty(),
      );
    }
    return OidcHttpResponse(
      statusCode: 200,
      headers: headers,
      body: Stream<List<int>>.value(utf8.encode(jsonEncode(googleDocument))),
    );
  }
}

/// A browser that follows each authorization URL itself: it answers the redirect with a code and
/// the state of the request, as Google and GitHub do after the person signs in.
final class FakeBrowser {
  /// The authorization URLs shown, in order.
  final List<Uri> shown = <Uri>[];

  /// The query of the redirect, from the authorization URL. By default a code and the state.
  Map<String, String> Function(Uri authorization) redirect = (Uri a) =>
      <String, String>{
        'code': a.host == 'github.com' ? 'the-github-code' : 'the-google-code',
        'state': a.queryParameters['state']!,
      };

  /// When false, the browser shows the page and never answers.
  bool answers = true;

  /// The status of each redirect page the loopback server answered.
  final List<int> pages = <int>[];

  late final CallbackPresenter presenter = CallbackPresenter(_show);

  void _show(Uri launch) => unawaited(_open(launch));

  /// Fetches the launch address the presenter is shown, once, as a browser does; the loopback
  /// server answers with a redirect to the authorization URL.
  Future<void> _open(Uri launch) async {
    final Uri url;
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.getUrl(launch);
      request.followRedirects = false;
      final HttpClientResponse response = await request.close();
      await response.drain<void>();
      url = Uri.parse(response.headers.value(HttpHeaders.locationHeader)!);
    } finally {
      client.close(force: true);
    }
    shown.add(url);
    if (answers) {
      await _follow(url);
    }
  }

  Future<void> _follow(Uri url) async {
    if (url.host == 'appleid.apple.com') {
      return _appleAndRelay(url);
    }
    final Uri target = Uri.parse(
      url.queryParameters['redirect_uri']!,
    ).replace(queryParameters: redirect(url));
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.getUrl(target);
      final HttpClientResponse response = await request.close();
      await response.drain<void>();
      pages.add(response.statusCode);
    } on Object {
      pages.add(-1);
    } finally {
      client.close(force: true);
    }
  }

  /// Apple and the relay: the form the relay's page posts to the listener named in the state, with
  /// an ID token for the Services ID that carries the nonce of the request.
  Future<void> _appleAndRelay(Uri url) async {
    final List<String> state = url.queryParameters['state']!.split('.');
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final String idToken = jwt(<String, Object?>{
      'iss': 'https://appleid.apple.com',
      'aud': url.queryParameters['client_id'],
      'sub': 'apple-user',
      'exp': now + 600,
      'nonce': url.queryParameters['nonce'],
      'email': 'apple-user@privaterelay.example',
    });
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.postUrl(
        Uri.parse('http://127.0.0.1:${state[0]}/${state[1]}'),
      );
      request.headers
        ..contentType = ContentType('application', 'x-www-form-urlencoded')
        ..set('origin', Uri.parse(appleReturnUrl).origin);
      request.write(
        Uri(
          queryParameters: <String, String>{
            'state': state[2],
            'id_token': idToken,
            'code': appleCode,
          },
        ).query,
      );
      final HttpClientResponse response = await request.close();
      await response.drain<void>();
      pages.add(response.statusCode);
    } on Object {
      pages.add(-1);
    } finally {
      client.close(force: true);
    }
  }
}

/// A reCAPTCHA presenter that returns [recaptchaToken] for every request, as the page would.
final class FakeRecaptcha implements RecaptchaPresenter {
  final List<RecaptchaRequest> requests = <RecaptchaRequest>[];

  @override
  SecurePresenterKind get kind => SecurePresenterKind.embeddedWebView;

  @override
  Future<String> recaptcha(RecaptchaRequest request) async {
    requests.add(request);
    return recaptchaToken;
  }
}

/// An account of the fake project that exists before the run: [email] and its providers.
final class FakeAccount {
  FakeAccount({
    this.uid = 'existing-uid-0000000000000000',
    this.email = 'person@example.com',
    Iterable<String> providers = const <String>[
      'google.com',
      'password',
      'oidc.corp',
    ],
  }) : providers = <String>{...providers};

  final String uid;
  final String email;
  final Set<String> providers;
}

/// Google's token endpoint, GitHub's, and Firebase Auth, behind one client.
/// The Graph API of Facebook Login for Devices: `device/login` gives a code, the first
/// `device/login_status` the access token (after the flow's five-second wait).
final class FakeGraph {
  /// The requests: their path and form.
  final List<(String, Map<String, String>)> requests =
      <(String, Map<String, String>)>[];

  /// The answer to `device/login` other than the default, such as an error.
  (int, Object)? loginAnswer;

  Future<DeviceHttpResponse> post(
    Uri url,
    Map<String, String> form,
    Future<void> abort,
  ) async {
    requests.add((url.path, Map<String, String>.of(form)));
    final (int status, Object body) = url.path.endsWith('/device/login')
        ? loginAnswer ??
              (
                200,
                <String, Object?>{
                  'code': facebookDeviceCode,
                  'user_code': facebookUserCode,
                  'verification_uri': 'https://www.facebook.com/device',
                  'expires_in': 420,
                  'interval': 5,
                },
              )
        : (200, <String, Object?>{'access_token': facebookAccessToken});
    return DeviceHttpResponse(
      statusCode: status,
      body: Stream<List<int>>.value(utf8.encode(jsonEncode(body))),
    );
  }
}

final class FakeServices {
  FakeServices(this.browser);

  final FakeBrowser browser;

  /// What Google's token endpoint does to the ID token before it returns it; by default nothing.
  String Function(String idToken) spoilIdToken = (String token) => token;

  /// The `nonce` claim of Google's ID token, from the authorization URL. By default the one sent.
  String? Function(Uri authorization) nonceClaim = (Uri a) =>
      a.queryParameters['nonce'];

  /// Whether signInWithIdp says the account is new.
  bool isNewUser = true;

  /// An answer of Firebase to signInWithIdp other than the default, such as an error.
  http.Response? signInWithIdpAnswer;

  /// The account of the project with the email of every provider's sign-in (one account per
  /// email), or null. A sign-in with one of its providers lands on it; one with another provider is
  /// answered with needConfirmation; a link adds the provider; `accounts:update` removes one.
  FakeAccount? existing;

  /// Providers whose sign-in is answered with needConfirmation even when [existing] has them.
  Set<String> needConfirmationFor = <String>{};

  /// The answer of `v2/recaptchaConfig`.
  Map<String, Object?> recaptchaConfig = <String, Object?>{
    'recaptchaKey': 'projects/$projectId/keys/$enterpriseKey',
    'recaptchaEnforcementState': <Object?>[
      <String, Object?>{
        'provider': 'EMAIL_PASSWORD_PROVIDER',
        'enforcementState': 'ENFORCE',
      },
    ],
  };

  final List<http.Request> requests = <http.Request>[];
  int _users = 0;

  /// The last path segment of each request (`token`, `access_token`, `accounts:signInWithIdp`, ...).
  List<String> get methods => <String>[
    for (final http.Request r in requests) r.url.pathSegments.last,
  ];

  /// The bodies of the requests to [method], decoded.
  List<Map<String, Object?>> bodiesOf(String method) => <Map<String, Object?>>[
    for (final http.Request r in requests)
      if (r.url.pathSegments.last == method)
        r.headers['content-type']!.startsWith('application/json')
            ? jsonDecode(r.body) as Map<String, Object?>
            : r.bodyFields,
  ];

  late final http.Client client = MockClient((http.Request request) async {
    requests.add(request);
    return _answer(request);
  });

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: <String, String>{'content-type': 'application/json'},
  );

  String _firebaseToken(String uid, String provider) => jwt(<String, Object?>{
    'iss': 'https://securetoken.google.com/$projectId',
    'aud': projectId,
    'user_id': uid,
    'sub': uid,
    'iat': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
    'firebase': <String, Object?>{'sign_in_provider': provider},
  });

  Map<String, Object?> _session(String provider, {String? existingUid}) {
    final String uid;
    if (existingUid != null) {
      uid = existingUid;
    } else {
      _users += 1;
      uid = 'fake-uid-${_users.toString().padLeft(20, '0')}';
    }
    return <String, Object?>{
      'localId': uid,
      'idToken': _firebaseToken(uid, provider),
      'refreshToken': 'refresh:$uid',
      'expiresIn': '3600',
    };
  }

  Future<http.Response> _answer(http.Request request) async {
    final Uri url = request.url;
    if (url.host == 'oauth2.googleapis.com' && url.path == '/token') {
      final Uri authorization = browser.shown.lastWhere(
        (Uri u) => u.host == 'accounts.google.com',
      );
      return _json(<String, Object?>{
        'access_token': 'ya29.google-access-token',
        'expires_in': 3599,
        'token_type': 'Bearer',
        'id_token': spoilIdToken(
          jwt(<String, Object?>{
            'iss': 'https://accounts.google.com',
            'aud': googleClientId,
            'sub': '1234567890',
            'email': 'person@example.com',
            'nonce': nonceClaim(authorization),
          }),
        ),
      });
    }
    if (url.host == 'github.com' && url.path == '/login/oauth/access_token') {
      return _json(<String, Object?>{
        'access_token': 'gho_github_access_token',
        'token_type': 'bearer',
        'scope': 'read:user,user:email',
      });
    }
    final String method = url.pathSegments.last;
    switch (method) {
      case 'accounts:signInWithIdp':
        final http.Response? answer = signInWithIdpAnswer;
        if (answer != null) {
          return answer;
        }
        final Map<String, Object?> body =
            jsonDecode(request.body) as Map<String, Object?>;
        final String provider = Uri.splitQueryString(
          body['postBody']! as String,
        )['providerId']!;
        final FakeAccount? account = existing;
        if (account != null) {
          final Object? userToken = body['idToken'];
          if (userToken is String) {
            // linkWithIdp: the provider joins the signed-in account.
            final String uid = _claims(userToken)['sub']! as String;
            if (uid == account.uid) {
              account.providers.add(provider);
            }
            return _json(<String, Object?>{
              ..._session(provider, existingUid: uid),
              'providerId': provider,
            });
          }
          if (account.providers.contains(provider) &&
              !needConfirmationFor.contains(provider)) {
            return _json(<String, Object?>{
              ..._session(provider, existingUid: account.uid),
              'providerId': provider,
              'isNewUser': false,
            });
          }
          return _json(<String, Object?>{
            'needConfirmation': true,
            'email': account.email,
            'providerId': provider,
          });
        }
        return _json(<String, Object?>{
          ..._session(provider),
          'providerId': provider,
          'isNewUser': isNewUser,
        });
      case 'accounts:signUp':
        return _json(<String, Object?>{
          'kind': 'identitytoolkit#SignupNewUserResponse',
          ..._session('password'),
        });
      case 'accounts:lookup':
        final Map<String, Object?> body =
            jsonDecode(request.body) as Map<String, Object?>;
        final Map<String, Object?> claims = _claims(body['idToken']! as String);
        final FakeAccount? account = existing;
        if (account != null && claims['sub'] == account.uid) {
          return _json(<String, Object?>{
            'users': <Object?>[
              <String, Object?>{
                'localId': account.uid,
                'email': account.email,
                'providerUserInfo': _providerInfo(account),
              },
            ],
          });
        }
        return _json(<String, Object?>{
          'users': <Object?>[
            <String, Object?>{'localId': claims['sub']},
          ],
        });
      case 'accounts:update':
        final Map<String, Object?> body =
            jsonDecode(request.body) as Map<String, Object?>;
        final Object? sub = _claims(body['idToken']! as String)['sub'];
        final FakeAccount? account = existing;
        if (account == null || sub != account.uid) {
          return _json(<String, Object?>{'localId': sub});
        }
        account.providers.removeAll(
          (body['deleteProvider'] as List<Object?>? ?? const <Object?>[])
              .cast<String>(),
        );
        return _json(<String, Object?>{
          'localId': account.uid,
          'email': account.email,
          'providerUserInfo': _providerInfo(account),
        });
      case 'accounts:delete':
        return _json(<String, Object?>{
          'kind': 'identitytoolkit#DeleteAccountResponse',
        });
      case 'accounts:revokeToken':
        return _json(<String, Object?>{});
      case 'recaptchaParams':
        return _json(<String, Object?>{'recaptchaSiteKey': projectSiteKey});
      case 'recaptchaConfig':
        return _json(recaptchaConfig);
    }
    return _json(<String, Object?>{
      'error': <String, Object?>{'code': 404, 'message': 'NOT_FOUND'},
    }, 404);
  }

  static List<Object?> _providerInfo(FakeAccount account) => <Object?>[
    for (final String provider in account.providers)
      <String, Object?>{
        'providerId': provider,
        'rawId': '$provider-id',
        'email': account.email,
      },
  ];

  /// The uids whose accounts were deleted (`accounts:delete`), from the ID tokens sent.
  List<String> get deletedUids => <String>[
    for (final Map<String, Object?> body in bodiesOf('accounts:delete'))
      _claims(body['idToken']! as String)['sub']! as String,
  ];

  static Map<String, Object?> _claims(String token) =>
      jsonDecode(
            utf8.decode(
              base64Url.decode(base64Url.normalize(token.split('.')[1])),
            ),
          )
          as Map<String, Object?>;
}
