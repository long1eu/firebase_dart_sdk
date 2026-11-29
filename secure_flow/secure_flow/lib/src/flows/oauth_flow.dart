/// @docImport 'package:secure_flow/src/environment.dart';
library;

import 'package:secure_flow/src/discovery.dart';
import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/pkce.dart';
import 'package:secure_flow/src/presenter.dart';
import 'package:secure_flow/src/secrets.dart';

/// Builds the authorization URL of an OAuth request from the redirect URI of this run
/// (`http://127.0.0.1:<port>` or `http://127.0.0.1:<port><path>`), known once the server is bound.
typedef AuthorizationUrlBuilder = Uri Function(String redirectUri);

/// Builds the authorization URL of an [OAuthFlow.discovery] from the checked discovery document of
/// its issuer ([OidcConfiguration.authorizationEndpoint]) and the redirect URI of this run.
typedef DiscoveryAuthorizationUrlBuilder =
    Uri Function(OidcConfiguration configuration, String redirectUri);

/// An OAuth sign-in with a provider. The result is an [OAuthResult]: the redirect of an
/// authorization code request ([OAuthRedirect]), or the provider's tokens straight from its app or
/// SDK ([OAuthTokens]). Named `OAuthFlow`, not after the code, because of that second case.
///
/// Two ways to make one: [OAuthFlow.authorization] with an authorization URL the caller builds
/// from known endpoints, and [OAuthFlow.discovery] with the issuer of an OpenID Connect provider,
/// whose discovery document is fetched in [run] before the loopback server starts.
///
/// Presenters, best first ([presenterKinds]): the provider's app when one is available for
/// [providerId] ([ProviderAppPresenter.canSignIn]), the system browser, an in-app browser tab, the
/// console. Never a web view, which could read the credentials, and no presenter of kind
/// [SecurePresenterKind.other], whose surface is unknown.
///
/// With a [LoopbackPresenter] (the loopback redirect of RFC 8252):
///
/// * Host exactly `127.0.0.1` ([SecureFlowHost.loopbackIPv4]): no other interface, and no name a
///   resolver could send elsewhere. A request whose `Host` is not `127.0.0.1:<port>` is refused.
/// * Answer: a GET on [redirectPath] with the parameters in the query ([SecureAnswer.query]). Other
///   paths and methods get a 404 (favicons). The redirect URI of a [redirectPath] of `/` has no
///   path: `http://127.0.0.1:<port>`, the form Google's Desktop clients and GitHub OAuth Apps
///   (callback `http://127.0.0.1`) accept.
///
/// A flow runs once: its state, and its PKCE pair, are good for one request, so a second [run]
/// of the same object throws a [StateError] before anything is fetched, bound or shown. Make a
/// new flow for each sign-in.
///
/// With `pkce: true` the flow makes a [Pkce] pair for the run (RFC 7636, `S256`): it adds
/// `code_challenge` and `code_challenge_method` to the authorization URL the caller builds and
/// returns the secret verifier on [OAuthRedirect.codeVerifier], for the code exchange. The verifier
/// never goes into a URL, a page, an error or [toString]. A provider app runs its own protocol and
/// never sees the challenge, so its [OAuthRedirect] has no verifier.
///
/// Otherwise the flow only carries the request out and the result back. The code exchange, the
/// check of the nonce in the ID token, and the meaning of `code` and `error` belong to the caller;
/// the caller makes the [state] and the nonces too. The flow checks the state (constant time, one
/// answer) and hands the nonces to a provider app. Use [map] to run the code exchange while the
/// browser waits, so that its page says whether the sign-in worked.
final class OAuthFlow extends SecureFlow<OAuthResult> {
  /// A sign-in with [providerId] (`google.com`, `oidc.<name>`, ...) whose authorization URL
  /// [authorizationUrl] builds.
  ///
  /// [authorizationUrl] makes the URL a loopback presenter shows; the redirect must carry [state]
  /// on [redirectPath] (it starts with `/`) of a server on [port] (0: any free port). [scopes],
  /// [rawNonce] and [hashedNonce] go to a provider app (an SDK binds its ID token to the nonce).
  /// [donePage] is what the browser gets once the result is taken (and once [map] finished, if
  /// used). With [pkce] the flow adds a PKCE challenge to the URL (see [OAuthFlow]);
  /// [authorizationUrl] must then not set `code_challenge` or `code_challenge_method` itself, or
  /// the run fails with an [ArgumentError] before anything is shown.
  OAuthFlow.authorization({
    required this.providerId,
    required AuthorizationUrlBuilder authorizationUrl,
    required String state,
    this.scopes = const <String>[],
    this.rawNonce,
    this.hashedNonce,
    this.redirectPath = '/',
    int port = 0,
    SecurePage? donePage,
    bool pkce = false,
  }) : issuer = null,
       configuration = null,
       _authorizationUrl = authorizationUrl,
       _discoveryUrl = null,
       _discovery = null,
       _pkce = pkce ? Pkce.generate() : null,
       _state = state,
       _port = port,
       _donePage = donePage {
    _check();
  }

  /// A sign-in with the OpenID Connect provider [providerId] whose endpoints come from the
  /// discovery document of [issuer] (`<issuer>/.well-known/openid-configuration`).
  ///
  /// [run] fetches the document with [discovery] ([OidcDiscovery.standard], one per program with
  /// a memory cache, when null) before the loopback server starts, within its timeout and cancel,
  /// and then calls [authorizationUrl] with the checked document and the redirect URI: the caller
  /// still builds the query. The [OAuthRedirect] it returns carries the document
  /// ([OAuthRedirect.configuration]), so that [map] can exchange the code at its
  /// [OidcConfiguration.tokenEndpoint]. A presenter that completes the flow itself (a provider app)
  /// needs no document, and none is fetched.
  ///
  /// [issuer] must be an `https` URL without user info, query or fragment; otherwise an
  /// [ArgumentError] is thrown. The document must name exactly [issuer] and have `https`
  /// endpoints; otherwise [run] throws an [OidcDiscoveryException] (see [OidcDiscovery.fetch]).
  /// With [pkce], a document whose `code_challenge_methods_supported` lacks `S256` fails the same
  /// way (reason [OidcDiscoveryFailureReason.document]) before anything is shown; a document
  /// without the field is accepted, as many providers leave it out.
  /// The other arguments are those of [OAuthFlow.authorization].
  OAuthFlow.discovery({
    required this.providerId,
    required Uri this.issuer,
    required DiscoveryAuthorizationUrlBuilder authorizationUrl,
    required String state,
    OidcDiscovery? discovery,
    this.scopes = const <String>[],
    this.rawNonce,
    this.hashedNonce,
    this.redirectPath = '/',
    int port = 0,
    SecurePage? donePage,
    bool pkce = false,
  }) : configuration = null,
       _authorizationUrl = null,
       _discoveryUrl = authorizationUrl,
       _discovery = discovery ?? OidcDiscovery.standard,
       _pkce = pkce ? Pkce.generate() : null,
       _state = state,
       _port = port,
       _donePage = donePage {
    checkIssuer(issuer!);
    _check();
  }

  /// [flow] with the document it fetched.
  OAuthFlow._discovered(OAuthFlow flow, OidcConfiguration this.configuration)
    : providerId = flow.providerId,
      issuer = flow.issuer,
      scopes = flow.scopes,
      rawNonce = flow.rawNonce,
      hashedNonce = flow.hashedNonce,
      redirectPath = flow.redirectPath,
      _authorizationUrl = null,
      _discoveryUrl = flow._discoveryUrl,
      _discovery = null,
      _pkce = flow._pkce,
      _state = flow._state,
      _port = flow._port,
      _donePage = flow._donePage;

  void _check() {
    if (providerId.isEmpty) {
      throw ArgumentError.value('', 'providerId', 'must not be empty');
    }
    if (_state.isEmpty) {
      throw ArgumentError.value('', 'state', 'must not be empty');
    }
    if (!redirectPath.startsWith('/')) {
      throw ArgumentError.value(
        redirectPath,
        'redirectPath',
        'must start with /',
      );
    }
    if (_port < 0 || _port > 65535) {
      throw ArgumentError.value(_port, 'port', 'must be between 0 and 65535');
    }
  }

  /// The Firebase provider id of the sign-in.
  final String providerId;

  /// The issuer of an [OAuthFlow.discovery]; null for an [OAuthFlow.authorization].
  final Uri? issuer;

  /// The discovery document this flow runs with: set on the flow that [prepare] returns for an
  /// [OAuthFlow.discovery], null otherwise.
  final OidcConfiguration? configuration;

  /// The scopes of the request, for a provider app.
  final List<String> scopes;

  /// The nonce whose hash the caller sends to the provider, for a provider app; null without one.
  final String? rawNonce;

  /// The SHA-256 hash (hex) of [rawNonce], for a provider app; null without one.
  final String? hashedNonce;

  /// The path of the redirect on the loopback server.
  final String redirectPath;

  final AuthorizationUrlBuilder? _authorizationUrl;
  final DiscoveryAuthorizationUrlBuilder? _discoveryUrl;
  final OidcDiscovery? _discovery;
  final Pkce? _pkce;
  final String _state;
  final int _port;
  final SecurePage? _donePage;

  /// Whether this flow has run: its state and its PKCE pair are good for one request.
  bool _ran = false;

  /// Marks the flow as run; a second run throws a [StateError].
  void _runOnce() {
    if (_ran) {
      throw StateError(
        'This OAuthFlow has run already: make a new one for each sign-in.',
      );
    }
    _ran = true;
  }

  /// Marks the flow as run (a second run throws a [StateError] before anything is fetched or
  /// bound), fetches the discovery document of an [OAuthFlow.discovery] (see
  /// [OidcDiscovery.fetch]) and returns the flow that runs with it; returns this flow otherwise.
  @override
  Future<SecureFlow<OAuthResult>> prepare({
    required Future<void> cancel,
  }) async {
    _runOnce();
    final OidcDiscovery? discovery = _discovery;
    if (discovery == null) {
      return this;
    }
    final OidcConfiguration fetched = await discovery.fetch(
      issuer!,
      cancel: cancel,
    );
    if (_pkce != null) {
      _checkS256(fetched);
    }
    return OAuthFlow._discovered(this, fetched);
  }

  static void _checkS256(OidcConfiguration configuration) {
    final Object? methods =
        configuration.json['code_challenge_methods_supported'];
    if (methods == null) {
      return;
    }
    if (methods is! List<Object?> || !methods.contains(Pkce.method)) {
      throw OidcDiscoveryException(
        OidcDiscoveryFailureReason.document,
        'The issuer ${configuration.issuer} does not list S256 in '
        'code_challenge_methods_supported, so it cannot be used with pkce: true.',
      );
    }
  }

  @override
  SecureFlowPurpose get purpose => SecureFlowPurpose.oauth;

  @override
  List<SecurePresenterKind> get presenterKinds => const <SecurePresenterKind>[
    SecurePresenterKind.providerApp,
    SecurePresenterKind.systemBrowser,
    SecurePresenterKind.inAppBrowser,
    SecurePresenterKind.console,
  ];

  @override
  bool canDrive(SecurePresenter presenter) => switch (presenter) {
    ProviderAppPresenter() => presenter.canSignIn(providerId),
    LoopbackPresenter() => true,
    _ => false,
  };

  @override
  Future<OAuthResult>? presentDirectly(SecurePresenter presenter) =>
      presenter is ProviderAppPresenter
      ? _signInWithApp(presenter, null)
      : null;

  /// Passes [abandoned] to the provider app as [OAuthAppRequest.abandoned].
  @override
  Future<OAuthResult>? presentDirectlyUntil(
    SecurePresenter presenter, {
    required Future<void> abandoned,
  }) => presenter is ProviderAppPresenter
      ? _signInWithApp(presenter, abandoned)
      : null;

  Future<OAuthResult> _signInWithApp(
    ProviderAppPresenter presenter,
    Future<void>? abandoned,
  ) async {
    _runOnce();
    final OAuthResult result = await presenter.signIn(
      OAuthAppRequest(
        providerId: providerId,
        scopes: scopes,
        state: _state,
        rawNonce: rawNonce,
        hashedNonce: hashedNonce,
        abandoned: abandoned,
      ),
    );
    if (result is OAuthRedirect &&
        !constantTimeEquals(result.parameters['state'] ?? '', _state)) {
      throw StateError(
        'The redirect of the provider app does not carry the state of this sign-in.',
      );
    }
    return switch (result) {
      OAuthRedirect(
        :final Map<String, String> parameters,
        :final String redirectUri,
      ) =>
        OAuthRedirect(
          parameters: Map<String, String>.of(parameters)..remove('state'),
          redirectUri: redirectUri,
        ),
      OAuthTokens() => result,
    };
  }

  @override
  SecureFlowHost get host => SecureFlowHost.loopbackIPv4;

  @override
  int get port => _port;

  @override
  SecureAnswer get answer => SecureAnswer.query(path: redirectPath);

  @override
  String get state => _state;

  /// The authorization URL for [session]. On an [OAuthFlow.discovery] that [prepare] has not
  /// prepared it throws a [StateError].
  @override
  Uri start(SecureFlowSession session) {
    final AuthorizationUrlBuilder? build = _authorizationUrl;
    if (build != null) {
      return _withChallenge(build(session.address));
    }
    final OidcConfiguration? discovered = configuration;
    if (discovered == null) {
      throw StateError(
        'The discovery document of this flow was not fetched: run the flow.',
      );
    }
    return _withChallenge(_discoveryUrl!(discovered, session.address));
  }

  Uri _withChallenge(Uri url) {
    final Pkce? pkce = _pkce;
    if (pkce == null) {
      return url;
    }
    final Map<String, List<String>> query = url.queryParametersAll;
    if (query.containsKey('code_challenge') ||
        query.containsKey('code_challenge_method')) {
      throw ArgumentError(
        'With pkce: true the flow adds code_challenge and code_challenge_method; the '
            'authorization URL must not set them.',
        'authorizationUrl',
      );
    }
    return url.replace(
      queryParameters: <String, Object>{
        ...query,
        'code_challenge': pkce.challenge,
        'code_challenge_method': Pkce.method,
      },
    );
  }

  @override
  OAuthRedirect parse(
    Map<String, String> parameters,
    SecureFlowSession session,
  ) => OAuthRedirect(
    parameters: parameters,
    redirectUri: session.address,
    configuration: configuration,
    codeVerifier: _pkce?.verifier,
  );

  @override
  SecurePage get notFoundPage => const SecurePage.message(
    title: 'Not found',
    text: 'This address only receives the sign-in redirect.',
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

  /// Leaves out the state and the nonces.
  @override
  String toString() => issuer == null
      ? 'OAuthFlow($providerId, redirectPath: $redirectPath)'
      : 'OAuthFlow($providerId, issuer: $issuer, redirectPath: $redirectPath)';
}

/// What an [OAuthFlow] returns: [OAuthRedirect] or [OAuthTokens].
sealed class OAuthResult {
  const OAuthResult();
}

/// The redirect of an authorization code request: its query (`code`, or `error`) and the redirect
/// URI it came to (the `redirect_uri` of the code exchange). The state was checked and removed.
final class OAuthRedirect extends OAuthResult {
  /// A redirect.
  const OAuthRedirect({
    required this.parameters,
    required this.redirectUri,
    this.configuration,
    this.codeVerifier,
  });

  /// The query parameters of the redirect, without `state`: `code`, or `error` and
  /// `error_description`, and whatever else the provider sent.
  final Map<String, String> parameters;

  /// The redirect URI of this run.
  final String redirectUri;

  /// The discovery document of an [OAuthFlow.discovery] (its [OidcConfiguration.tokenEndpoint] is
  /// where the code is exchanged); null for an [OAuthFlow.authorization] and for a provider app.
  final OidcConfiguration? configuration;

  /// The PKCE `code_verifier` for the code exchange of a flow run with `pkce: true`; null without
  /// PKCE and for a provider app's redirect (the app never saw the challenge). A secret: send it
  /// only to the token endpoint.
  final String? codeVerifier;

  /// Leaves out the values (the code and the verifier are secrets).
  @override
  String toString() =>
      'OAuthRedirect(redirectUri: $redirectUri, parameters: ${parameters.keys.toList()}, '
      'pkce: ${codeVerifier != null})';
}

/// The provider's tokens, from its app or SDK: an ID token (for Facebook Limited Login a JWT bound
/// to the nonce), an access token, or both. They go to Firebase without a code exchange.
///
/// A presenter may return a subclass that carries what the provider returned next to the tokens
/// (`AppleOAuthTokens` of `secure_flow_flutter`); match it with a pattern:
/// `if (result case AppleOAuthTokens(:final details))`. A subclass must be `base`, `final` or
/// `sealed`.
base class OAuthTokens extends OAuthResult {
  /// Tokens; at least one of [idToken] and [accessToken] must be a non-empty string, otherwise an
  /// [ArgumentError] is thrown.
  OAuthTokens({this.idToken, this.accessToken}) {
    if ((idToken?.isEmpty ?? true) && (accessToken?.isEmpty ?? true)) {
      throw ArgumentError('An ID token or an access token is needed.');
    }
  }

  /// The ID token, or null.
  final String? idToken;

  /// The access token, or null.
  final String? accessToken;

  /// Leaves out the tokens.
  @override
  String toString() =>
      'OAuthTokens(idToken: ${idToken == null ? 'none' : 'present'}, '
      'accessToken: ${accessToken == null ? 'none' : 'present'})';
}

/// What a [ProviderAppPresenter] gets from an [OAuthFlow].
final class OAuthAppRequest {
  /// Made by the flow.
  const OAuthAppRequest({
    required this.providerId,
    required this.scopes,
    required this.state,
    this.rawNonce,
    this.hashedNonce,
    this.abandoned,
  });

  /// The Firebase provider id.
  final String providerId;

  /// The scopes to ask for.
  final List<String> scopes;

  /// The state an app redirect ([OAuthRedirect]) must carry back in its `state` parameter.
  final String state;

  /// The raw nonce, or null.
  final String? rawNonce;

  /// The SHA-256 hash (hex) of [rawNonce], or null. Most SDKs take this one (Google Credential
  /// Manager, Sign in with Apple) and put it in the `nonce` claim of the ID token; Firebase then
  /// gets [rawNonce] to check it.
  final String? hashedNonce;

  /// Completes when [SecureFlow.run] gives up on this sign-in because its timeout or its cancel
  /// came first; null when the request was not made by [SecureFlow.run]. A presenter that can
  /// should then close what it shows (and answer, so that its own state is free for the next
  /// sign-in): its late result is dropped either way. It never completes when the presenter's
  /// result or error came first.
  final Future<void>? abandoned;

  /// Leaves out the state and the nonces.
  @override
  String toString() => 'OAuthAppRequest($providerId, scopes: $scopes)';
}

/// The provider's own app or SDK, of kind [SecurePresenterKind.providerApp]: it completes an
/// [OAuthFlow] without the loopback server and returns the result itself, the provider's tokens
/// ([OAuthTokens]) or an app redirect ([OAuthRedirect], with the state of the request). None is
/// part of this package; register one in [SecureEnvironment.registered] or pass it to
/// [SecureFlow.run].
abstract interface class ProviderAppPresenter implements SecurePresenter {
  /// Whether this presenter can sign in with [providerId] here (the app is installed, the SDK is
  /// configured). An [OAuthFlow] for another provider refuses it, or passes it over when choosing.
  bool canSignIn(String providerId);

  /// Signs in for [request].
  Future<OAuthResult> signIn(OAuthAppRequest request);
}
