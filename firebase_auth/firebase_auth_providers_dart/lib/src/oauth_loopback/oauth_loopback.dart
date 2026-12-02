import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart' show internal;
import 'package:secure_flow/secure_flow.dart'
    show
        OidcConfiguration,
        OidcDiscovery,
        OidcDiscoveryException,
        OidcDiscoveryFailureReason,
        OidcHttpGet,
        OidcHttpResponse;

import '../auth_constants.dart';
import '../auth_credential.dart';
import '../auth_exception.dart';

/// Exchanges an authorization code for the provider's tokens somewhere else than at the token endpoint: on a server
/// of yours that holds the client secret. It returns the JSON object of the token endpoint (`id_token`,
/// `access_token`, `expires_in`, ...). Throw a [FirebaseAuthException] to choose the error of the sign-in; any other
/// error becomes `invalid-credential`.
typedef OAuthCodeExchange =
    FutureOr<Map<String, Object?>> Function(OAuthAuthorizationCode code);

/// The authorization code of a loopback sign-in, with what the token endpoint wants next to it (RFC 6749 section
/// 4.1.3 and RFC 7636): the server that exchanges it needs all four.
class OAuthAuthorizationCode {
  /// Used by the sign-in; public for tests of an [OAuthCodeExchange].
  const OAuthAuthorizationCode({
    required this.code,
    required this.codeVerifier,
    required this.redirectUri,
    required this.clientId,
  });

  /// The `code` parameter of the redirect.
  final String code;

  /// The PKCE verifier of this sign-in (`code_verifier`).
  final String codeVerifier;

  /// The redirect URL of this sign-in (`redirect_uri`), `http://127.0.0.1:<port>`.
  final String redirectUri;

  /// The OAuth client id the code was issued to.
  final String clientId;

  @override
  String toString() => 'OAuthAuthorizationCode(clientId: $clientId)';
}

/// An identity provider for the browser sign-in of desktop apps and command line tools
/// (`authorizeWithOAuthLoopback` and `FirebaseUserAuth.signInWithOAuthLoopback`, VM only): the OAuth 2.0
/// authorization code flow with PKCE (S256) whose redirect comes back to a one-shot HTTP server on 127.0.0.1
/// (RFC 8252, "OAuth 2.0 for Native Apps").
///
/// Make one with [OAuthLoopbackProvider.google], [OAuthLoopbackProvider.github], [OAuthLoopbackProvider.oidc] or
/// [OAuthLoopbackProvider.discover].
///
/// The code is exchanged for the provider's tokens in one of two ways:
///
/// * directly at [tokenEndpoint], with [clientId] and [clientSecret] (if any). For a Google client of the
///   "Desktop app" type the secret is required and Google documents that it is not treated as a secret: it ships
///   with the app.
/// * through [exchangeCode], a function of yours that sends the code to a server that holds the client secret (a
///   provider that wants a confidential client) and returns the token endpoint's JSON. It is the counterpart of
///   `serverAuthCode` in `google_sign_in`; how the server is called is up to you.
///
/// Only the code is exchanged: once signed in, Firebase keeps its own refresh token, so the provider's refresh token
/// (if any) is not used by this package.
///
/// Do not extend or implement this class. It is not `final` only because it was published without the modifier
/// (adding it now would break a subclass), and it becomes `final` in the next breaking release. The checks of the
/// constructors (the `facebook.com` and `apple.com` refusals, the endpoints) hold for the values the constructor
/// saw: a subclass that overrides a getter such as [providerId] or [exchangeCode] answers something else afterwards
/// and gives those checks up. The sign-in keeps its own backstop for [OAuthLoopbackProvider.facebook], which does
/// not depend on a getter.
class OAuthLoopbackProvider {
  /// A provider from explicit endpoints. Prefer the named constructors.
  ///
  /// * [providerId] is the Firebase provider id of the credential: `google.com`, `oidc.<name>`, `microsoft.com`, ...
  /// * [authorizationEndpoint] and [tokenEndpoint] must be `https` URLs (plain `http` is accepted
  ///   only on `127.0.0.1` and `::1`, for tests and local identity providers); otherwise an [ArgumentError] is thrown.
  /// * [scopes] are requested as one space-separated `scope` parameter.
  /// * [useNonce] sends the SHA-256 hash (hex) of a random nonce as the `nonce` parameter and checks it against the
  ///   `nonce` claim of the ID token (when a token from the code exchange has one; a token from a provider app must
  ///   have it). [sendNonceToFirebase] adds the raw nonce to the
  ///   credential, for the Firebase backend to check (OpenID Connect providers configured in Identity Platform).
  /// * [acceptAccessTokenOnly] lets a provider app (a `ProviderAppPresenter`) return an access token without an ID
  ///   token. Off by default: see the field.
  /// * [customParameters] are added to the authorization request (`prompt`, `login_hint`, ...). They cannot
  ///   replace the parameters of the flow (`state`, `redirect_uri`, `code_challenge`, ...): those win.
  /// * [redirectPath] is the path of the redirect URL, `/` by default (the redirect URL is then
  ///   `http://127.0.0.1:<port>`, without a path). [port] is the port of the loopback server, 0 (any free port) by
  ///   default: set it only for a provider that cannot accept any port on 127.0.0.1.
  ///
  /// A provider for `facebook.com` ([ProviderId.facebook], whatever the case of its letters) needs
  /// [exchangeCode], whatever [clientSecret] is: Facebook's code exchange needs the app secret, which must not ship
  /// with an app, so without a server of yours the constructor throws an [ArgumentError]. Use
  /// [OAuthLoopbackProvider.facebook] with Facebook's SDK as a provider app, or `signInWithFacebookDevice` on desktop
  /// and in command line tools.
  ///
  /// A provider for `apple.com` (exactly [ProviderId.apple]) throws an [ArgumentError], here and in
  /// [OAuthLoopbackProvider.oidc] and [OAuthLoopbackProvider.discover]: Apple never redirects to 127.0.0.1, and its
  /// code exchange needs the Apple private key. Use `FirebaseUserAuth.signInWithApple` or `authorizeWithApple`.
  OAuthLoopbackProvider({
    required String providerId,
    required Uri authorizationEndpoint,
    required Uri tokenEndpoint,
    required String clientId,
    String? clientSecret,
    OAuthCodeExchange? exchangeCode,
    List<String> scopes = defaultScopes,
    bool useNonce = true,
    bool sendNonceToFirebase = false,
    bool acceptAccessTokenOnly = false,
    Map<String, String> customParameters = const <String, String>{},
    String redirectPath = '/',
    int port = 0,
  }) : this._(
         providerId: providerId,
         authorizationEndpoint: authorizationEndpoint,
         tokenEndpoint: tokenEndpoint,
         clientId: clientId,
         clientSecret: clientSecret,
         exchangeCode: exchangeCode,
         scopes: scopes,
         useNonce: useNonce,
         sendNonceToFirebase: sendNonceToFirebase,
         acceptAccessTokenOnly: acceptAccessTokenOnly,
         customParameters: customParameters,
         redirectPath: redirectPath,
         port: port,
         providerAppOnly: false,
       );

  OAuthLoopbackProvider._({
    required this.providerId,
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    required this.clientId,
    required this.clientSecret,
    required this.exchangeCode,
    required this.scopes,
    required this.useNonce,
    required this.sendNonceToFirebase,
    required this.acceptAccessTokenOnly,
    required this.customParameters,
    required this.redirectPath,
    required this.port,
    required bool providerAppOnly,
  }) : _providerAppOnly = providerAppOnly {
    if (providerId.toLowerCase() == ProviderId.facebook &&
        exchangeCode == null &&
        !providerAppOnly) {
      throw ArgumentError.value(
        providerId,
        'providerId',
        'a facebook.com provider needs exchangeCode: Facebook\'s code exchange needs the app secret, '
            'which must not ship with an app. Use OAuthLoopbackProvider.facebook() with the native '
            'plugin (secure_flow_flutter_facebook), signInWithFacebookDevice on desktop and in '
            'command line tools, or exchangeCode with a server of yours that holds the secret',
      );
    }
    _refuseApple(providerId);
    _checkEndpoint(authorizationEndpoint, 'authorizationEndpoint');
    _checkEndpoint(tokenEndpoint, 'tokenEndpoint');
    if (providerId.isEmpty) {
      throw ArgumentError.value(providerId, 'providerId', 'must not be empty');
    }
    if (clientId.isEmpty) {
      throw ArgumentError.value(clientId, 'clientId', 'must not be empty');
    }
    if (!redirectPath.startsWith('/')) {
      throw ArgumentError.value(
        redirectPath,
        'redirectPath',
        'must start with /',
      );
    }
    if (port < 0 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'must be between 0 and 65535');
    }
  }

  /// Google, with an OAuth client of the "Desktop app" type of the Google Cloud project of your Firebase project
  /// (Google Auth Platform, Clients). Add the client id to the allowed client ids of the Google provider in the
  /// Firebase console (Authentication, Sign-in method, Google, "Safelist client IDs from external projects") unless
  /// the client is in the same project, so that Firebase accepts its ID tokens.
  ///
  /// Pass [clientSecret] (Google requires it for the code exchange of a desktop client; it is not confidential), or
  /// [exchangeCode] to exchange the code on a server of yours instead. [loginHint] (an email address) and
  /// [hostedDomain] (a Google Workspace domain) become `login_hint` and `hd`.
  ///
  /// The nonce is sent to Google and checked against the ID token here; it is not sent to Firebase, like the
  /// credential of [GoogleAuthProvider.credential].
  factory OAuthLoopbackProvider.google({
    required String clientId,
    String? clientSecret,
    OAuthCodeExchange? exchangeCode,
    List<String> scopes = defaultScopes,
    String? loginHint,
    String? hostedDomain,
    Map<String, String> customParameters = const <String, String>{},
  }) => OAuthLoopbackProvider(
    providerId: ProviderId.google,
    authorizationEndpoint: googleAuthorizationEndpoint,
    tokenEndpoint: googleTokenEndpoint,
    clientId: clientId,
    clientSecret: clientSecret,
    exchangeCode: exchangeCode,
    scopes: scopes,
    customParameters: <String, String>{
      'login_hint': ?loginHint,
      'hd': ?hostedDomain,
      ...customParameters,
    },
  );

  /// GitHub (`github.com`), with a GitHub OAuth App whose "Authorization callback URL" is `http://127.0.0.1` (GitHub
  /// accepts any port on a loopback redirect) and whose client secret is [clientSecret]: GitHub's code exchange needs
  /// it even with PKCE, so it ships with the app and is not confidential. GitHub is not an OpenID Connect provider:
  /// no nonce is sent, and the credential carries only the access token. [scopes] are `read:user` and `user:email`
  /// by default; [customParameters] can add `login` or `allow_signup`.
  factory OAuthLoopbackProvider.github({
    required String clientId,
    required String clientSecret,
    List<String> scopes = const <String>['read:user', 'user:email'],
    Map<String, String> customParameters = const <String, String>{},
  }) {
    if (clientSecret.isEmpty) {
      throw ArgumentError.value(
        clientSecret,
        'clientSecret',
        'must not be empty',
      );
    }
    return OAuthLoopbackProvider(
      providerId: ProviderId.github,
      authorizationEndpoint: Uri.parse(
        'https://github.com/login/oauth/authorize',
      ),
      tokenEndpoint: Uri.parse('https://github.com/login/oauth/access_token'),
      clientId: clientId,
      clientSecret: clientSecret,
      scopes: scopes,
      useNonce: false,
      customParameters: customParameters,
    );
  }

  /// Facebook (`facebook.com`), for the app id [clientId] of a Meta app, meant for Facebook's own SDK as a provider
  /// app (`FacebookSignInPresenter` of `secure_flow_flutter_facebook`).
  ///
  /// A nonce is made for each sign-in and its raw value goes to Firebase with the credential
  /// ([sendNonceToFirebase]): Facebook's Limited Login (iOS) returns an ID token whose `nonce` claim is the SHA-256 of
  /// that raw nonce, and Firebase refuses such a token without it. [scopes] are Facebook permissions (`openid` is
  /// dropped by the SDK). [acceptAccessTokenOnly] is needed for the classic login of Android, which returns an access
  /// token only (see the field).
  ///
  /// Provider apps only: pass the presenter as `presenter`, or register it in the environment. Facebook's code exchange
  /// needs the app secret, which must not ship with an app, so this provider has no client secret and never exchanges a
  /// code: `authorizeWithOAuthLoopback` (and the `...WithOAuthLoopback` methods of `FirebaseUserAuth`) throw a
  /// [FirebaseAuthException] with `operation-not-allowed` before anything is shown when the presenter is not a provider
  /// app that can sign in with `facebook.com` (a browser, for example), or, without one, when the environment registers
  /// none. [copyWith] keeps this.
  ///
  /// An app with its own server holding the app secret can use the generic `OAuthLoopbackProvider` with
  /// `exchangeCode`; desktop and CLI apps without a server use `signInWithFacebookDevice`.
  factory OAuthLoopbackProvider.facebook({
    required String clientId,
    List<String> scopes = const <String>['openid', 'public_profile', 'email'],
    bool acceptAccessTokenOnly = false,
    Map<String, String> customParameters = const <String, String>{},
  }) => OAuthLoopbackProvider._(
    providerId: ProviderId.facebook,
    authorizationEndpoint: Uri.parse('https://www.facebook.com/dialog/oauth'),
    tokenEndpoint: Uri.parse('https://graph.facebook.com/oauth/access_token'),
    clientId: clientId,
    clientSecret: null,
    exchangeCode: null,
    scopes: scopes,
    useNonce: true,
    sendNonceToFirebase: true,
    acceptAccessTokenOnly: acceptAccessTokenOnly,
    customParameters: customParameters,
    redirectPath: '/',
    port: 0,
    providerAppOnly: true,
  );

  /// An OpenID Connect provider from its [authorizationEndpoint] and [tokenEndpoint]. [providerId] is its id in
  /// Firebase (`oidc.<name>` for a provider configured in Identity Platform); [clientId] must be the client id
  /// configured for it there, because the backend checks the audience of the ID token. The raw nonce is part of the
  /// credential ([sendNonceToFirebase]) unless set otherwise.
  factory OAuthLoopbackProvider.oidc({
    required String providerId,
    required Uri authorizationEndpoint,
    required Uri tokenEndpoint,
    required String clientId,
    String? clientSecret,
    OAuthCodeExchange? exchangeCode,
    List<String> scopes = defaultScopes,
    bool useNonce = true,
    bool sendNonceToFirebase = true,
    Map<String, String> customParameters = const <String, String>{},
    String redirectPath = '/',
    int port = 0,
  }) => OAuthLoopbackProvider(
    providerId: providerId,
    authorizationEndpoint: authorizationEndpoint,
    tokenEndpoint: tokenEndpoint,
    clientId: clientId,
    clientSecret: clientSecret,
    exchangeCode: exchangeCode,
    scopes: scopes,
    useNonce: useNonce,
    sendNonceToFirebase: useNonce && sendNonceToFirebase,
    customParameters: customParameters,
    redirectPath: redirectPath,
    port: port,
  );

  /// An OpenID Connect provider whose endpoints are read from the discovery document of [issuer]
  /// (`<issuer>/.well-known/openid-configuration`) by `OidcDiscovery` of `package:secure_flow`. The other arguments
  /// are those of [OAuthLoopbackProvider.oidc].
  ///
  /// [issuer] must be an `https` URL without user info, query or fragment (otherwise an [ArgumentError] is thrown),
  /// the document must name exactly [issuer] as its `issuer` (OpenID Connect Discovery 1.0, section 4.3: a trailing
  /// `/` counts) and its endpoints must be `https` URLs. The request follows no redirect, reads at most 64 KiB and
  /// may take 30 seconds.
  ///
  /// [discovery] fetches and caches the document; by default `OidcDiscovery.standard` (one memory cache per
  /// program), or, with [httpClient], an `OidcDiscovery` that sends its request with [httpClient] (not closed) and
  /// caches nothing beyond this call. Pass one or the other, not both. A cached document is used while its
  /// `Cache-Control` or `Expires` says it is fresh; after that it is revalidated, and a failed revalidation fails
  /// this call (a stale copy is never used).
  ///
  /// Throws a [FirebaseAuthException] with `network-request-failed` when the document cannot be fetched within 30
  /// seconds, and `invalid-oauth-provider` when it is not a discovery document of [issuer] or its endpoints are not
  /// `https` URLs; [FirebaseAuthException.cause] is the `OidcDiscoveryException`.
  static Future<OAuthLoopbackProvider> discover({
    required Uri issuer,
    required String providerId,
    required String clientId,
    String? clientSecret,
    OAuthCodeExchange? exchangeCode,
    List<String> scopes = defaultScopes,
    bool useNonce = true,
    bool sendNonceToFirebase = true,
    Map<String, String> customParameters = const <String, String>{},
    String redirectPath = '/',
    int port = 0,
    http.Client? httpClient,
    OidcDiscovery? discovery,
  }) async {
    _refuseApple(providerId);
    if (httpClient != null && discovery != null) {
      throw ArgumentError('Pass httpClient or discovery, not both.');
    }
    final OidcConfiguration configuration;
    try {
      configuration =
          await (discovery ??
                  (httpClient == null
                      ? OidcDiscovery.standard
                      : OidcDiscovery(httpGet: _httpGetOf(httpClient))))
              .fetch(issuer);
    } on OidcDiscoveryException catch (e, stackTrace) {
      Error.throwWithStackTrace(
        FirebaseAuthException(
          code: switch (e.reason) {
            OidcDiscoveryFailureReason.network ||
            OidcDiscoveryFailureReason.timeout => 'network-request-failed',
            // status, document, issuerMismatch, insecureEndpoint, and a reason added in a later
            // secure_flow.
            _ => 'invalid-oauth-provider',
          },
          message: e.message,
          httpStatus: e.statusCode,
          cause: e,
        ),
        stackTrace,
      );
    }
    return OAuthLoopbackProvider.oidc(
      providerId: providerId,
      authorizationEndpoint: configuration.authorizationEndpoint,
      tokenEndpoint: configuration.tokenEndpoint,
      clientId: clientId,
      clientSecret: clientSecret,
      exchangeCode: exchangeCode,
      scopes: scopes,
      useNonce: useNonce,
      sendNonceToFirebase: sendNonceToFirebase,
      customParameters: customParameters,
      redirectPath: redirectPath,
      port: port,
    );
  }

  /// Throws the [ArgumentError] of a provider for `apple.com`.
  static void _refuseApple(String providerId) {
    if (providerId == ProviderId.apple) {
      throw ArgumentError.value(
        providerId,
        'providerId',
        'apple.com cannot use the loopback flow: Apple redirects only to registered https URLs, '
            'never to 127.0.0.1, and its code exchange needs your Apple private key. Use '
            'FirebaseUserAuth.signInWithApple (the native sheet on iOS and macOS, or a relay you '
            'supply on Windows, Linux and the command line)',
      );
    }
  }

  /// The HTTP layer of an `OidcDiscovery` over [client]: one GET, no redirects followed.
  static OidcHttpGet _httpGetOf(http.Client client) =>
      (Uri url, Map<String, String> headers, Future<void> abort) async {
        final http.StreamedResponse response = await client.send(
          http.Request('GET', url)
            ..followRedirects = false
            ..headers.addAll(headers),
        );
        return OidcHttpResponse(
          statusCode: response.statusCode,
          headers: response.headers,
          body: response.stream,
        );
      };

  /// The scopes requested by default: `openid`, `email` and `profile`.
  static const List<String> defaultScopes = <String>[
    'openid',
    'email',
    'profile',
  ];

  /// Google's authorization endpoint.
  static final Uri googleAuthorizationEndpoint = Uri.parse(
    'https://accounts.google.com/o/oauth2/v2/auth',
  );

  /// Google's token endpoint.
  static final Uri googleTokenEndpoint = Uri.parse(
    'https://oauth2.googleapis.com/token',
  );

  /// The Firebase provider id of the credential.
  final String providerId;

  /// Where the browser is sent to sign in.
  final Uri authorizationEndpoint;

  /// Where the code is exchanged when there is no [exchangeCode].
  final Uri tokenEndpoint;

  /// The OAuth client id of the app at the provider.
  final String clientId;

  /// The client secret for the exchange at [tokenEndpoint], if the provider wants one. Not part of [toString].
  final String? clientSecret;

  /// Exchanges the code on a server of yours (see the class documentation); when set, [tokenEndpoint] and
  /// [clientSecret] are not used.
  final OAuthCodeExchange? exchangeCode;

  /// The scopes to request.
  final List<String> scopes;

  /// Whether a nonce is sent with the authorization request and checked in the ID token.
  final bool useNonce;

  /// Whether the credential carries the raw nonce for the Firebase backend.
  final bool sendNonceToFirebase;

  /// Whether the tokens a provider app returns (`OAuthTokens`) may be an access token alone, without an ID token.
  ///
  /// Off by default, and then such a result fails with `invalid-oauth-response`. An access token has no binding to
  /// this request: it carries neither the nonce nor the state, so the client cannot tell it from an access token
  /// issued earlier or to another request, and Firebase accepts any valid one. Turn it on only for a provider whose
  /// app returns no ID token, and only for an app you trust to hand over the token of this sign-in. It does not
  /// concern the code exchange of the browser flow, where PKCE binds the code to the request.
  final bool acceptAccessTokenOnly;

  /// Extra parameters of the authorization request.
  final Map<String, String> customParameters;

  /// The path of the redirect URL on the loopback server.
  final String redirectPath;

  /// The port of the loopback server; 0 for any free port.
  final int port;

  /// Whether this provider signs in through a provider app only ([OAuthLoopbackProvider.facebook]): its code
  /// exchange would need a client secret, which must not ship with an app.
  final bool _providerAppOnly;

  /// A copy of this provider with other [scopes] or [customParameters] (each replaces this provider's when given);
  /// everything else stays. For a sign-in that asks for more than the provider was made with:
  ///
  /// ```dart
  /// final OAuthLoopbackProvider withDrive = google.copyWith(
  ///   scopes: <String>[...google.scopes, 'https://www.googleapis.com/auth/drive.file'],
  /// );
  /// ```
  OAuthLoopbackProvider copyWith({
    List<String>? scopes,
    Map<String, String>? customParameters,
  }) => OAuthLoopbackProvider._(
    providerId: providerId,
    authorizationEndpoint: authorizationEndpoint,
    tokenEndpoint: tokenEndpoint,
    clientId: clientId,
    clientSecret: clientSecret,
    exchangeCode: exchangeCode,
    scopes: scopes ?? this.scopes,
    useNonce: useNonce,
    sendNonceToFirebase: sendNonceToFirebase,
    acceptAccessTokenOnly: acceptAccessTokenOnly,
    customParameters: customParameters ?? this.customParameters,
    redirectPath: redirectPath,
    port: port,
    providerAppOnly: _providerAppOnly,
  );

  /// The credential of the provider's tokens: [GoogleAuthProvider.credential] for Google, otherwise
  /// [OAuthProvider.credential] with the raw nonce when [sendNonceToFirebase] is set and there is an
  /// ID token (the nonce belongs to the ID token; an access token alone goes without it).
  OAuthCredential credentialFor({
    String? idToken,
    String? accessToken,
    String? rawNonce,
  }) => providerId == ProviderId.google
      ? GoogleAuthProvider.credential(
          idToken: idToken,
          accessToken: accessToken,
        )
      : OAuthProvider(providerId).credential(
          idToken: idToken,
          accessToken: accessToken,
          rawNonce: sendNonceToFirebase && idToken != null ? rawNonce : null,
        );

  @override
  String toString() =>
      'OAuthLoopbackProvider(providerId: $providerId, clientId: $clientId, '
      'authorizationEndpoint: $authorizationEndpoint)';

  /// An `https` URL, or plain `http` on the loopback addresses `127.0.0.1` and `::1` (not the name `localhost`,
  /// which the system may resolve elsewhere).
  static bool _isAllowedEndpoint(Uri endpoint) {
    final bool loopback =
        endpoint.host == '127.0.0.1' || endpoint.host == '::1';
    return endpoint.host.isNotEmpty &&
        !endpoint.hasFragment &&
        (endpoint.isScheme('https') || endpoint.isScheme('http') && loopback);
  }

  static void _checkEndpoint(Uri endpoint, String name) {
    if (!_isAllowedEndpoint(endpoint)) {
      throw ArgumentError.value(
        endpoint,
        name,
        'must be an https URL (http only on 127.0.0.1 or ::1)',
      );
    }
  }
}

/// What the browser sign-in of an [OAuthLoopbackProvider] returns: the provider's tokens and the [credential] for
/// `FirebaseUserAuth.signInWithCredential`, `linkWithCredential` or `reauthenticateWithCredential`.
///
/// The tokens are secrets: [toString] leaves them out.
class OAuthLoopbackResult {
  /// Creates a result. The package creates them; this is for tests.
  const OAuthLoopbackResult({
    required this.credential,
    this.idToken,
    this.accessToken,
    this.refreshToken,
    this.expiresIn,
    this.grantedScopes,
    this.rawNonce,
  });

  /// The credential of the tokens, for the provider's Firebase provider id.
  final OAuthCredential credential;

  /// The OpenID Connect ID token, if the provider returned one. It is not verified locally: Firebase checks it when
  /// the [credential] signs in, so do not trust its claims before that.
  final String? idToken;

  /// The OAuth access token, if the provider returned one.
  final String? accessToken;

  /// The provider's refresh token, if it returned one. This package does not use it (Firebase keeps its own
  /// session); keep it only if you call the provider's APIs yourself, and then as a secret.
  final String? refreshToken;

  /// How long [accessToken] is valid, if the provider said.
  final Duration? expiresIn;

  /// The scopes the provider granted, if it said (it may grant fewer than requested).
  final List<String>? grantedScopes;

  /// The nonce whose hash was sent to the provider, or null without a nonce.
  final String? rawNonce;

  @override
  String toString() =>
      'OAuthLoopbackResult(providerId: ${credential.providerId}, '
      'idToken: ${idToken == null ? 'none' : 'present'}, '
      'accessToken: ${accessToken == null ? 'none' : 'present'})';
}

/// Whether [provider] signs in through a provider app only: `authorizeWithOAuthLoopback` then
/// refuses a browser before anything is shown, and never exchanges a code. Not exported.
@internal
bool isProviderAppOnly(OAuthLoopbackProvider provider) =>
    provider._providerAppOnly;
