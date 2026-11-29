import 'dart:convert';
import 'dart:math';

import 'package:secure_flow/src/errors.dart';
import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/presenter.dart';
import 'package:secure_flow/src/run_once.dart';
import 'package:secure_flow/src/secrets.dart';

/// Apple's authorization endpoint for Sign in with Apple on the web.
final Uri appleAuthorizationEndpoint = Uri.parse(
  'https://appleid.apple.com/auth/authorize',
);

/// The issuer of Apple's ID tokens (their `iss` claim).
const String appleIssuer = 'https://appleid.apple.com';

/// How far in the past the `exp` claim of an Apple ID token may be when [AppleWebFlow] takes it: 60
/// seconds, for the clocks of this machine and Apple's.
const Duration appleClockSkew = Duration(seconds: 60);

/// The longest value [AppleWebFlow] keeps of a field of Apple's `user` JSON (a name or an email):
/// 256 characters. A longer one is dropped.
const int maxAppleUserFieldLength = 256;

/// The relay an app supplies so that Sign in with Apple can run on Windows, Linux and the command
/// line (an [AppleWebFlow]). Without one it cannot run there: Apple sends its answer only to an
/// `https` URL on a domain registered for the app, never to `127.0.0.1`, so something on such a
/// domain must receive it and hand it to the app's loopback server.
///
/// The relay receives Apple's `form_post` at [returnUrl] and answers with a page whose form posts
/// the same fields, unchanged, to `http://127.0.0.1:<port>/<path>` (the port and the path come in
/// the `state`). See the README of this package for its rules and for what it sees, and
/// `examples/apple_relay` of the repository for a reference relay.
final class AppleRelay {
  /// A relay for the Services ID [servicesId] (the `client_id` of the request, and the audience of
  /// the ID token) whose return URL, registered with that Services ID, is [returnUrl].
  ///
  /// Throws an [ArgumentError] unless [servicesId] is a non-empty identifier (letters, digits,
  /// dots and hyphens, as Apple's identifiers are) and [returnUrl] is an `https` URL whose host is
  /// a domain name (not an IP address and not `localhost`), with no user info, query or fragment.
  /// A name with letters outside ASCII must be given in its `xn--` form, the one a browser sends as
  /// the `Origin` of the relay's page; in any other form no answer would ever match it.
  AppleRelay({required this.servicesId, required this.returnUrl}) {
    if (!_identifier.hasMatch(servicesId)) {
      throw ArgumentError.value(
        servicesId,
        'servicesId',
        'must be a Services ID: letters, digits, dots and hyphens',
      );
    }
    final String host = returnUrl.host;
    if (!returnUrl.isScheme('https') ||
        host.isEmpty ||
        !host.contains('.') ||
        host.contains(':') ||
        _ipv4.hasMatch(host) ||
        host == 'localhost' ||
        host.endsWith('.localhost') ||
        !_asciiHost.hasMatch(host) ||
        returnUrl.userInfo.isNotEmpty ||
        returnUrl.hasQuery ||
        returnUrl.hasFragment) {
      throw ArgumentError.value(
        returnUrl.toString(),
        'returnUrl',
        'must be an https URL on a domain name (not an IP address or localhost; an '
            'internationalized name in its xn-- form; an underscore only in a subdomain), '
            'without user info, query or fragment',
      );
    }
  }

  static final RegExp _identifier = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9.\-]{0,254}$',
  );
  static final RegExp _ipv4 = RegExp(r'^[0-9.]+$');

  /// A host name in ASCII. An underscore is not a host name character (RFC 1123), but DNS and
  /// browsers take it, and a wildcard certificate covers such a name in its first label, so real
  /// sites have one in a subdomain (`my_app.pages.example`). It is taken in the labels before
  /// the last two only: no registry registers a domain with one, and no top-level domain has
  /// one, so in the last two labels it is a mistake.
  static final RegExp _asciiHost = RegExp(
    r'^([a-z0-9_\-]*\.)*[a-z0-9\-]*\.[a-z0-9\-]+\.?$',
  );

  /// The Services ID: the `client_id` of the authorization request and the `aud` of the ID token.
  final String servicesId;

  /// The return URL of the Services ID, where Apple posts its answer: the relay.
  final Uri returnUrl;

  /// The origin of the relay (`https://<host>[:<port>]`): the only other origin whose form the
  /// loopback server of an [AppleWebFlow] takes.
  String get origin => returnUrl.origin;

  @override
  String toString() =>
      'AppleRelay(servicesId: $servicesId, returnUrl: $returnUrl)';
}

/// Why an [AppleWebFailure] happened.
enum AppleWebFailureReason {
  /// The answer has no ID token, or the ID token is not a JWT whose claims can be read.
  response,

  /// Apple answered with an error other than the person's cancel ([AppleWebFailure.serverCode]).
  refused,

  /// The ID token is not for this request: its issuer is not Apple's, its audience is not the
  /// Services ID, or it expired.
  claims,

  /// The ID token carries no nonce, or another one than the hashed nonce of this flow.
  nonceMismatch,
}

/// An [AppleWebFlow] got an answer it cannot use. Not a [SecureFlowException]: it comes from the
/// answer, not from the run. The person's cancel is a [SecureFlowCancelled] instead.
///
/// The message never contains a token, a code, a nonce or the body of the answer; it holds at most
/// Apple's short error code.
final class AppleWebFailure implements Exception {
  /// A failure for [reason], described by [message].
  const AppleWebFailure(this.reason, this.message, {this.serverCode});

  /// What went wrong.
  final AppleWebFailureReason reason;

  /// What happened, for a person.
  final String message;

  /// Apple's error code, when Apple answered with one that looks like a code; null otherwise.
  final String? serverCode;

  @override
  String toString() => 'AppleWebFailure(${reason.name}): $message';
}

/// What Apple says about the person on their first authorization of the Services ID only (the
/// `user` field of Apple's answer). Later sign-ins have none.
///
/// It comes through the browser and is not signed: treat it as input typed by the person (Apple
/// says to sanitize it). A field longer than [maxAppleUserFieldLength], or with control
/// characters, is dropped. The email of the ID token is the one Apple vouches for.
final class AppleWebUser {
  /// A user with these fields.
  const AppleWebUser({this.firstName, this.lastName, this.email});

  /// The first name, or null.
  final String? firstName;

  /// The last name, or null.
  final String? lastName;

  /// The email (possibly a private relay address), or null.
  final String? email;

  /// Leaves out the values (personal data).
  @override
  String toString() =>
      'AppleWebUser(firstName: ${_presence(firstName)}, lastName: ${_presence(lastName)}, '
      'email: ${_presence(email)})';
}

/// The result of an [AppleWebFlow]: Apple's ID token, and its authorization code when Apple sent
/// one. The app decides what to do with them: sign in to Firebase
/// (`AppleAuthProvider.credentialWithIDToken` with the raw nonce, or `signInWithApple` of
/// `firebase_auth_providers_dart`), or send them to a backend of its own.
///
/// [toString] leaves out the token and the code.
final class AppleWebResult {
  /// A result.
  const AppleWebResult({
    required this.idToken,
    required this.redirectUri,
    this.authorizationCode,
    this.user,
  });

  /// Apple's ID token (a JWT). Its issuer, audience, expiry and nonce were checked here; its
  /// signature was not: whoever accepts it (Firebase, a backend) checks it against Apple's keys.
  /// Secret.
  final String idToken;

  /// Apple's authorization code, or null when Apple sent none. Single use, valid five minutes, and
  /// issued for [redirectUri]: to revoke the person's token (Apple asks apps that let people
  /// delete their account to do so), pass it with [redirectUri] to `FirebaseUserAuth.revokeToken`
  /// right after a fresh sign-in. Never store it. Secret.
  final String? authorizationCode;

  /// The redirect URI the authorization was made for: the relay's return URL.
  final Uri redirectUri;

  /// The name and email Apple sent on the person's first authorization, or null.
  final AppleWebUser? user;

  /// Leaves out the token and the code.
  @override
  String toString() =>
      'AppleWebResult(idToken: present, authorizationCode: ${_presence(authorizationCode)}, '
      'user: ${_presence(user)})';
}

/// Sign in with Apple for the web, run from a desktop app or a command line tool (Windows, Linux,
/// the command line; on macOS and iOS use Apple's native sheet as a provider app instead). The
/// result is Apple's ID token and authorization code ([AppleWebResult]); the app decides what to
/// do with them.
///
/// Apple sends its answer only to an `https` URL on a registered domain, so the flow needs a
/// [relay] that the app supplies; there is no constructor without one. The answer travels in POST
/// bodies only, never in a URL:
///
/// 1. The flow binds `127.0.0.1` (no other interface) and opens Apple's authorization URL with
///    `response_type=code id_token`, `response_mode=form_post` (always, with or without
///    [scopes]: no other mode keeps the answer out of URLs), the [hashedNonce] and a `state` of
///    `<port>.<path>.<secret>`: the port and the path of its one-shot listener, and the secret its
///    listener checks. The path and the secret are each 32 random bytes in base64url without
///    padding (43 characters of `[A-Za-z0-9_-]`), new for each flow.
/// 2. Apple posts the answer (`id_token`, `code`, `state`, and `user` on a first sign-in, or
///    `error`) to the relay, which answers with a page whose form posts those fields, with only the
///    secret as `state`, to `http://127.0.0.1:<port>/<path>`.
/// 3. The listener takes that POST only on its path, with `Host: 127.0.0.1:<port>`, with an
///    `Origin` that is exactly the relay's origin (or none), and with the secret, compared in
///    constant time. The first such POST decides the run, whatever it holds; every later request
///    gets a 404, and the listener closes when the run ends with an answer. A run that ends
///    without one (its timeout, or the app's cancel) takes no answer either, but keeps the port
///    bound for [SecureFlow.abandonedPortHold]: Apple's page may still be open, and with the port
///    free another program on the machine could bind it and receive the ID token and the code
///    when the person finishes there. A request in that time gets the failed page, unread.
/// 4. Then the flow reads the answer: `error=user_cancelled_authorize` is a [SecureFlowCancelled],
///    another error an [AppleWebFailure]. The ID token must name Apple as its issuer, the Services
///    ID as its audience, not have expired (with [appleClockSkew]), and carry [hashedNonce] as its
///    `nonce` claim (constant time). Its signature is not checked here.
///
/// A flow runs once: when a browser was sent to Apple's page, a second [run] throws a
/// [StateError]. A run that ended before that (its port was taken, its presenter failed, nobody
/// fetched its launch address) leaves the flow usable. Presenters: the system browser and the
/// console (which prints the URL; over SSH forward the port), never a web view.
///
/// [hashedNonce] is the SHA-256 of a raw nonce, as 64 lowercase hex digits. The caller keeps the
/// raw nonce and gives it to whoever checks the token (Firebase wants it with the ID token);
/// without it the token cannot sign in to Firebase, so the relay, which sees the token, cannot
/// either.
///
/// What it does not protect against is in the README of this package. Whoever has the
/// authorization URL holds everything that binds the answer to this run, and can deliver an ID
/// token of their own Apple account: a sign-in then signs in to that account, and a link adds it
/// to the person's. The URL is not in the arguments of any process (the presenter is shown a
/// one-time launch address that redirects to it), and on Linux and macOS the listener accepts
/// connections of this program's own account only; elsewhere the README says what is left. The
/// relay is trusted for integrity: one that is compromised can swap the answer in the same way.
final class AppleWebFlow extends SecureFlow<AppleWebResult> {
  /// A sign-in through [relay] for a token bound to [hashedNonce] (64 lowercase hex digits: the
  /// SHA-256 of a raw nonce the caller keeps).
  ///
  /// [scopes] are `name` and `email` (the default), one of them, or none. Apple posts its answer
  /// to the relay in every case (`response_mode=form_post`).
  /// [donePage] is what the browser shows once the answer is taken.
  ///
  /// Throws an [ArgumentError] for a [hashedNonce] that is not 64 lowercase hex digits, or for a
  /// scope other than `name` and `email`.
  AppleWebFlow({
    required this.relay,
    required this.hashedNonce,
    List<String> scopes = const <String>['name', 'email'],
    SecurePage? donePage,
  }) : scopes = List<String>.unmodifiable(scopes),
       _path = '/${_randomToken()}',
       _state = _randomToken(),
       _donePage = donePage {
    if (!_hexSha256.hasMatch(hashedNonce)) {
      throw ArgumentError.value(
        '(${hashedNonce.length} characters)',
        'hashedNonce',
        'must be the SHA-256 of the raw nonce as 64 lowercase hex digits',
      );
    }
    for (final String scope in scopes) {
      if (scope != 'name' && scope != 'email') {
        throw ArgumentError.value(scope, 'scopes', 'must be name or email');
      }
    }
    _answer = SecureAnswer.crossOriginForm(
      path: _path,
      allowedOrigin: Uri.parse(relay.origin),
    );
  }

  static final RegExp _hexSha256 = RegExp(r'^[0-9a-f]{64}$');

  /// The relay that receives Apple's answer.
  final AppleRelay relay;

  /// The SHA-256 (hex) of the raw nonce: sent to Apple, and required in the ID token.
  final String hashedNonce;

  /// The scopes of the request: `name`, `email`, or none.
  final List<String> scopes;

  final String _path;
  final String _state;
  final SecurePage? _donePage;
  late final SecureAnswer _answer;
  final RunOnce _once = RunOnce(
    'This AppleWebFlow has run already: make a new one for each sign-in.',
  );

  /// 32 random bytes, base64url without padding: 43 characters of `[A-Za-z0-9_-]`.
  static String _randomToken() {
    final Random random = Random.secure();
    return base64Url
        .encode(List<int>.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  @override
  SecureFlowPurpose get purpose => SecureFlowPurpose.oauth;

  @override
  List<SecurePresenterKind> get presenterKinds => const <SecurePresenterKind>[
    SecurePresenterKind.systemBrowser,
    SecurePresenterKind.console,
  ];

  /// A [LoopbackPresenter] only.
  @override
  bool canDrive(SecurePresenter presenter) => presenter is LoopbackPresenter;

  /// Throws a [StateError] for a flow that was used, before anything is bound.
  @override
  Future<SecureFlow<AppleWebResult>> prepare({
    required Future<void> cancel,
  }) async {
    _once.check();
    return this;
  }

  @override
  SecureFlowHost get host => SecureFlowHost.loopbackIPv4;

  @override
  SecureAnswer get answer => _answer;

  @override
  String get state => _state;

  /// Apple's authorization URL for [session]. Throws a [StateError] for a port below 1024, which
  /// the relay refuses, and for a flow that was used. From this call on a new run of the flow is
  /// refused; the loopback server marks the flow as used when it gives this URL to a browser, and
  /// makes it usable again when its run ends before that.
  @override
  Uri start(SecureFlowSession session) {
    if (session.port < 1024 || session.port > 65535) {
      throw StateError('The relay accepts ports from 1024 to 65535 only.');
    }
    final String query = <String>[
      'client_id=${Uri.encodeQueryComponent(relay.servicesId)}',
      'redirect_uri=${Uri.encodeQueryComponent(relay.returnUrl.toString())}',
      'response_type=code%20id_token',
      'response_mode=form_post',
      if (scopes.isNotEmpty) 'scope=${scopes.join('%20')}',
      'state=${session.port}.${session.path.substring(1)}.${session.state}',
      'nonce=$hashedNonce',
    ].join('&');
    return _once.pending(appleAuthorizationEndpoint.replace(query: query));
  }

  /// Apple's answer, once the listener checked its state. Never rejects an answer for a retry:
  /// the first delivery ends the run, with a result or an error.
  @override
  AppleWebResult parse(
    Map<String, String> parameters,
    SecureFlowSession session,
  ) {
    final String? error = parameters['error'];
    if (error != null) {
      if (error == 'user_cancelled_authorize') {
        throw const SecureFlowCancelled(
          'The person cancelled Sign in with Apple.',
        );
      }
      final String? code = _shortCode(error);
      throw AppleWebFailure(
        AppleWebFailureReason.refused,
        'Apple answered with an error${code == null ? '' : ' ($code)'}.',
        serverCode: code,
      );
    }
    final String? idToken = parameters['id_token'];
    if (idToken == null || idToken.isEmpty) {
      throw const AppleWebFailure(
        AppleWebFailureReason.response,
        'The answer carries no ID token.',
      );
    }
    _checkClaims(idToken);
    final String? code = parameters['code'];
    return AppleWebResult(
      idToken: idToken,
      authorizationCode: code == null || code.isEmpty ? null : code,
      redirectUri: relay.returnUrl,
      user: _userOf(parameters['user']),
    );
  }

  void _checkClaims(String idToken) {
    final Map<String, Object?>? claims = _claimsOf(idToken);
    if (claims == null) {
      throw const AppleWebFailure(
        AppleWebFailureReason.response,
        'The ID token is not a JWT.',
      );
    }
    if (claims['iss'] != appleIssuer) {
      throw const AppleWebFailure(
        AppleWebFailureReason.claims,
        'The ID token was not issued by Apple.',
      );
    }
    if (claims['aud'] != relay.servicesId) {
      throw const AppleWebFailure(
        AppleWebFailureReason.claims,
        'The ID token is for another client than the Services ID.',
      );
    }
    final Object? exp = claims['exp'];
    // In seconds, so that a forged huge exp cannot overflow.
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (exp is! num || !exp.isFinite || exp <= now - appleClockSkew.inSeconds) {
      throw const AppleWebFailure(
        AppleWebFailureReason.claims,
        'The ID token has expired.',
      );
    }
    final Object? nonce = claims['nonce'];
    if (nonce is! String || !constantTimeEquals(nonce, hashedNonce)) {
      throw const AppleWebFailure(
        AppleWebFailureReason.nonceMismatch,
        'The ID token does not carry the nonce of this sign-in.',
      );
    }
  }

  @override
  SecurePage get notFoundPage => const SecurePage.message(
    title: 'Not found',
    text: 'This address only receives the answer of Sign in with Apple.',
  );

  @override
  SecurePage get rejectedPage => const SecurePage.message(
    title: 'Not this sign-in',
    text:
        'This request does not belong to the sign-in in progress. Return to the app and try again.',
  );

  @override
  SecurePage get donePage =>
      _donePage ??
      const SecurePage.message(
        title: 'Back to the app',
        text: 'You can close this window and return to the app.',
      );

  @override
  SecurePage get failedPage => const SecurePage.message(
    title: 'Sign-in failed',
    text: 'The sign-in did not complete. Return to the app and try again.',
  );

  /// Leaves out the state, the path and the nonce.
  @override
  String toString() =>
      'AppleWebFlow(servicesId: ${relay.servicesId}, returnUrl: ${relay.returnUrl})';
}

/// The claims of a JWT, without checking its signature, or null if it is not one.
Map<String, Object?>? _claimsOf(String jwt) {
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

/// The `user` JSON of Apple's first answer (`{"name": {"firstName", "lastName"}, "email"}`), or
/// null when there is none or it does not parse.
AppleWebUser? _userOf(String? json) {
  if (json == null || json.isEmpty) {
    return null;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, Object?>) {
    return null;
  }
  final Object? name = decoded['name'];
  final Map<String, Object?> names = name is Map<String, Object?>
      ? name
      : const <String, Object?>{};
  final AppleWebUser user = AppleWebUser(
    firstName: _field(names['firstName']),
    lastName: _field(names['lastName']),
    email: _field(decoded['email']),
  );
  return user.firstName == null && user.lastName == null && user.email == null
      ? null
      : user;
}

final RegExp _control = RegExp('[\u0000-\u001f\u007f]');

String? _field(Object? value) =>
    value is String &&
        value.isNotEmpty &&
        value.length <= maxAppleUserFieldLength &&
        !_control.hasMatch(value)
    ? value
    : null;

/// [text] if it looks like an error code (one short word), else null.
String? _shortCode(String text) =>
    text.length <= 64 && RegExp(r'^[\w.\-]+$').hasMatch(text) ? text : null;

String _presence(Object? value) => value == null ? 'none' : 'present';
