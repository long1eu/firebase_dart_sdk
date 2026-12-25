import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show isLoopbackHost;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:googleapis_auth/googleapis_auth.dart' as gapi;
import 'package:http/http.dart' as http;

import 'auth_exception.dart';
import 'firebase_auth.dart';
import 'rs256.dart';

/// An OAuth 2.0 access token and when it expires: what the `fetch` function of an [OAuthTokenProvider] returns.
///
/// [toString] does not show the token.
///
/// ```dart
/// final OAuthTokenProvider provider = OAuthTokenProvider(() async {
///   final String token = await myTokenSource();
///   return OAuthAccessToken(token, DateTime.now().add(const Duration(hours: 1)));
/// });
/// ```
class OAuthAccessToken {
  /// Creates a token that is valid until [expiry].
  const OAuthAccessToken(this.token, this.expiry);

  /// The access token.
  final String token;

  /// When the token stops being valid.
  final DateTime expiry;

  @override
  String toString() => 'OAuthAccessToken(<redacted>, expiry: $expiry)';
}

/// A token provider for servers and command line tools: it hands out Google OAuth 2.0 access tokens (of a service
/// account, or of Application Default Credentials) and gets a new one before the current one expires.
///
/// **These credentials bypass security rules.** A request made with the access token of a service account or of a
/// developer is authorized by IAM (for Firestore: the `Cloud Datastore User` role), not by the security rules of
/// the database, and `request.auth` is not a Firebase user. Use it on trusted machines only; in an application
/// that end users run, use [FirebaseAuth].
///
/// Use it by handing it to the app before the Firestore instance is created:
///
/// ```dart
/// import 'dart:convert';
/// import 'dart:io';
///
/// import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
/// import 'package:firebase_app_dart/firebase_app_dart.dart';
/// import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
///
/// Future<void> main() async {
///   final FirebaseApp app = FirebaseApp.withOptions(
///     const FirebaseOptions(
///       apiKey: '',
///       appId: '1:1234567890:dart:server',
///       projectId: 'my-project',
///     ),
///   );
///   // Never commit the key file; pass its path at run time.
///   final String keyFile = Platform.environment['FIREBASE_SERVICE_ACCOUNT_KEY_FILE']!;
///   app.authProvider = OAuthTokenProvider.serviceAccount(
///     jsonDecode(File(keyFile).readAsStringSync()),
///   );
///   final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
///   await firestore.doc('status/server').set(<String, Object?>{'up': true});
///   await firestore.terminate();
/// }
/// ```
///
/// A token is fetched when the first request needs it and reused until it is within [refreshBefore] of its expiry.
/// Callers that ask while a token is being fetched share that request. An error of the fetch reaches the caller
/// (Firestore then fails the request with `unauthenticated`), and the next request tries again.
///
/// There is no user: [uid] is null, and [onTokenChanged] never emits (a new token is picked up by the next
/// request; open streams keep the token they started with, as the backend allows).
class OAuthTokenProvider implements AuthTokenProvider {
  /// Creates a provider on top of [fetch], which obtains a new access token, for token sources of your own.
  ///
  /// A token is reused until it is within [refreshBefore] (default five minutes) of its expiry. [clock] is for
  /// tests.
  OAuthTokenProvider(
    Future<OAuthAccessToken> Function() fetch, {
    this.refreshBefore = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _fetch = fetch,
       _clock = clock ?? DateTime.now;

  /// A provider for the service account described by [json]: the decoded content of a service account key file
  /// (a `Map`), or the content itself (a `String`).
  ///
  /// The key never leaves the process: it signs a short-lived assertion (RS256) that is exchanged for an access
  /// token at Google's token endpoint. [scopes] defaults to [datastoreScopes]. [httpClient] is used for the token
  /// requests and is not closed by the provider; without it a client is created per request.
  ///
  /// [tokenUri] replaces the endpoint, for tests: the assertion is sent to it, and its audience is always Google's
  /// endpoint, so whoever receives it can exchange it there for an access token of the service account. It must
  /// be an `https` URL, or an `http` URL of this machine (`localhost`, `127.0.0.1`, `[::1]`).
  ///
  /// Throws an [ArgumentError] if [json] is not a service account key or [tokenUri] is neither of the two.
  factory OAuthTokenProvider.serviceAccount(
    Object json, {
    List<String> scopes = datastoreScopes,
    http.Client? httpClient,
    Duration refreshBefore = const Duration(minutes: 5),
    DateTime Function()? clock,
    Uri? tokenUri,
  }) {
    final Uri endpoint = tokenUri ?? googleTokenUri;
    if (endpoint.host.isEmpty ||
        !(endpoint.isScheme('https') ||
            (endpoint.isScheme('http') && isLoopbackHost(endpoint.host)))) {
      // The URL is not repeated: it may hold user info or a secret in its query.
      throw ArgumentError(
        'must be an https URL, or an http URL of a loopback host (localhost, 127.0.0.1, [::1]): the signed '
            'assertion is sent to it',
        'tokenUri',
      );
    }
    final gapi.ServiceAccountCredentials credentials;
    try {
      credentials = gapi.ServiceAccountCredentials.fromJson(json);
    } on Object {
      // The original error may quote the input, which holds the private key.
      throw ArgumentError(
        'Not a service account key: expected the JSON of a key file with "type": "service_account", '
        '"client_email", "client_id" and "private_key".',
      );
    }
    final DateTime Function() now = clock ?? DateTime.now;
    return OAuthTokenProvider(
      () async {
        final http.Client client = httpClient ?? http.Client();
        try {
          return await _jwtBearer(credentials, scopes, client, now, endpoint);
        } finally {
          if (httpClient == null) {
            client.close();
          }
        }
      },
      refreshBefore: refreshBefore,
      clock: clock,
    );
  }

  /// Google's OAuth 2.0 token endpoint.
  static final Uri googleTokenUri = Uri.parse(
    'https://oauth2.googleapis.com/token',
  );

  /// The JWT bearer flow (RFC 7523) of a service account: a self-signed assertion is exchanged for an access token.
  static Future<OAuthAccessToken> _jwtBearer(
    gapi.ServiceAccountCredentials credentials,
    List<String> scopes,
    http.Client client,
    DateTime Function() now,
    Uri tokenUri,
  ) async {
    String encode(List<int> bytes) =>
        base64Url.encode(bytes).replaceAll('=', '');
    final DateTime issuedAt = now();
    // A little in the past, for clocks that are slightly ahead of Google's.
    final int iat = issuedAt.millisecondsSinceEpoch ~/ 1000 - 20;
    final String input =
        '${encode(utf8.encode(jsonEncode(<String, Object?>{'alg': 'RS256', 'typ': 'JWT'})))}.'
        '${encode(utf8.encode(jsonEncode(<String, Object?>{'iss': credentials.email, 'scope': scopes.join(' '), 'aud': googleTokenUri.toString(), 'iat': iat, 'exp': iat + 3600})))}';
    // The type of the key is not exported by every supported version of googleapis_auth.
    // ignore: always_specify_types
    final key = credentials.privateRSAKey;
    final Uint8List signature = signRs256(
      ascii.encode(input),
      n: key.n,
      e: key.e,
      p: key.p,
      q: key.q,
      dmp1: key.dmp1,
      dmq1: key.dmq1,
      coeff: key.coeff,
    );
    final String assertion = '$input.${encode(signature)}';

    final http.Response response;
    try {
      response = await client.post(
        tokenUri,
        body: <String, String>{
          'grant_type': 'urn:ietf:params:oauth:grant-type:jwt-bearer',
          'assertion': assertion,
        },
      );
    } on Object catch (_) {
      throw const FirebaseAuthException(
        code: 'network-request-failed',
        message: 'The request to the token endpoint failed (network error).',
      );
    }
    Object? body;
    try {
      body = jsonDecode(response.body);
    } on FormatException {
      body = null;
    }
    if (response.statusCode == 200 &&
        body is Map<String, Object?> &&
        body['access_token'] is String) {
      return OAuthAccessToken(
        body['access_token']! as String,
        issuedAt.add(_lifetime(body['expires_in'])),
      );
    }
    // For example {"error": "invalid_grant", "error_description": "Invalid JWT Signature."}.
    final Object? error = body is Map<String, Object?> ? body['error'] : null;
    final Object? description = body is Map<String, Object?>
        ? body['error_description']
        : null;
    throw FirebaseAuthException(
      code: error == 'invalid_grant' ? 'invalid-credential' : 'internal-error',
      message:
          'The token endpoint refused the service account'
          '${error is String ? ' ($error${description is String ? ': $description' : ''})' : ''}.',
      serverCode: error is String ? error : null,
      httpStatus: response.statusCode,
    );
  }

  /// The lifetime a token response gives in `expires_in`: its seconds when it is a number in (0, 24 h], and one
  /// hour when it is missing, not a number, not finite (`1e999` decodes to infinity) or outside that range. The
  /// same rule as the ID tokens of [FirebaseAuth].
  static Duration _lifetime(Object? expiresIn) {
    if (expiresIn is! num ||
        !expiresIn.isFinite ||
        expiresIn <= 0 ||
        expiresIn > const Duration(hours: 24).inSeconds) {
      return const Duration(hours: 1);
    }
    return Duration(seconds: expiresIn.toInt());
  }

  /// The scopes Firestore needs: `https://www.googleapis.com/auth/datastore`, the default of the factories.
  static const List<String> datastoreScopes = <String>[
    'https://www.googleapis.com/auth/datastore',
  ];

  final Future<OAuthAccessToken> Function() _fetch;
  final DateTime Function() _clock;

  /// How long before its expiry a token is replaced. Default five minutes.
  final Duration refreshBefore;

  OAuthAccessToken? _current;
  Future<OAuthAccessToken>? _pending;

  bool _isFresh(OAuthAccessToken token) =>
      _clock().add(refreshBefore).isBefore(token.expiry);

  /// Returns the current access token, or fetches a new one when there is none, when it is within
  /// [refreshBefore] of its expiry, or when [forceRefresh] is set.
  ///
  /// The token is opaque: the [IdTokenResult] has no claims. Throws what the fetch throws: for
  /// [OAuthTokenProvider.serviceAccount] a [FirebaseAuthException], for `applicationDefaultCredentials()`
  /// the error of `package:googleapis_auth`.
  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    final OAuthAccessToken? current = _current;
    if (!forceRefresh && current != null && _isFresh(current)) {
      return IdTokenResult(current.token);
    }
    // One request at a time: callers that arrive while a token is being fetched share it.
    final Future<OAuthAccessToken> pending = _pending ??= _fetch()
        .then((OAuthAccessToken token) {
          _current = token;
          return token;
        })
        .whenComplete(() => _pending = null);
    return IdTokenResult((await pending).token);
  }

  /// Always null: an access token of a service account is not a Firebase user.
  @override
  String? get uid => null;

  /// Never emits (see the class comment).
  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}
