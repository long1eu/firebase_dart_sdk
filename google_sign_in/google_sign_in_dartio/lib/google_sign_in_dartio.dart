/// Google Sign-In for Flutter desktop apps (macOS, Windows, Linux), in Dart: the
/// `google_sign_in` API on an authorization code flow with PKCE, run on
/// `secure_flow`'s loopback server.
library google_sign_in_dartio;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart'
    as platform;
import 'package:secure_flow/crypto.dart' show randomUnreservedString;
import 'package:secure_flow/secure_flow.dart'
    show
        CallbackPresenter,
        OAuthFlow,
        OAuthRedirect,
        OAuthResult,
        SecureFlow,
        SecureFlowTimeout;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'src/google_keys.dart';
import 'src/id_token_validator.dart';
import 'src/session_store.dart';
import 'src/token_client.dart';

part 'src/data_storage.dart';

// The error codes of package:google_sign_in (GoogleSignIn and
// GoogleSignInAccount). Copied rather than imported: google_sign_in declares no
// Windows or Linux support, and importing it hides those platforms on pub.dev.
const String _kSignInRequiredError = 'sign_in_required';
const String _kSignInFailedError = 'sign_in_failed';
const String _kSignInCanceledError = 'sign_in_canceled';
const String _kNetworkError = 'network_error';
const String _kUserRecoverableAuthError = 'user_recoverable_auth';

/// The code of a `disconnect` that cleared the session on this device but
/// could not have Google confirm that the grant is revoked: only an access
/// token was left, and it had expired or Google did not know it. The user can
/// remove the app at https://myaccount.google.com/permissions.
const String revokeUnconfirmedError = 'revoke_unconfirmed';

/// The scopes every sign-in asks for, whatever the app passes to `init`.
const List<String> _kBaseScopes = <String>['openid', 'email', 'profile'];

/// What is kept back from the run's remaining time when it is handed to a
/// call of the exchange (the exchange, Google's keys, userinfo): so that the
/// call ends before the run does.
const Duration _kDeadlineMargin = Duration(milliseconds: 500);

/// How long before its expiry an access token is no longer handed out.
const Duration _kAccessTokenSkew = Duration(seconds: 60);

/// How the sign-in page is opened: with the launch address of `secure_flow`'s
/// loopback server (`http://127.0.0.1:<port>/...`), which redirects the
/// browser to Google. Open it unchanged, in the system browser. The returned
/// future is awaited; an error ends the sign-in.
typedef UrlPresenter = FutureOr<void> Function(Uri uri);

/// Implementation of the google_sign_in plugin in pure dart, for macOS,
/// Windows and Linux.
class GoogleSignInDart extends platform.GoogleSignInPlatform {
  GoogleSignInDart._({
    required String clientId,
    required GoogleTokenClient tokenClient,
    required SessionStore sessionStore,
    required this.presenter,
    int? port,
    Duration runTimeout = SecureFlow.defaultTimeout,
  }) : _clientId = clientId,
       _tokens = tokenClient,
       _store = sessionStore,
       _port = port,
       _runTimeout = runTimeout,
       _keys = tokenClient.viaEndpoint
           ? GoogleSigningKeyCache(tokenClient)
           : null;

  /// For the tests of this package: a plugin on [tokenClient] (whose HTTP
  /// client the test makes) and either [sessionStore] or a [store] behind the
  /// package's own DataStorage, with a sign-in run of [runTimeout]. The plugin
  /// itself never makes a token client with a test HTTP client.
  @visibleForTesting
  factory GoogleSignInDart.forTesting({
    required String clientId,
    required GoogleTokenClient tokenClient,
    SessionStore? sessionStore,
    Store? store,
    required UrlPresenter presenter,
    int? port,
    Duration runTimeout = SecureFlow.defaultTimeout,
  }) {
    validateRegisterConfig(clientId: clientId);
    if ((sessionStore == null) == (store == null)) {
      throw ArgumentError('Pass exactly one of sessionStore and store.');
    }
    return GoogleSignInDart._(
      clientId: clientId,
      tokenClient: tokenClient,
      sessionStore:
          sessionStore ?? DataStorage._(store: store!, clientId: clientId),
      presenter: presenter,
      port: port,
      runTimeout: runTimeout,
    );
  }

  /// Called by Flutter's Dart plugin registration on startup. It does nothing:
  /// the sign-in needs a client id, so the app calls [register] itself.
  static void registerWith() {}

  /// Registers this implementation as the `google_sign_in` platform.
  ///
  /// [clientId] is the client id of a **Desktop app** OAuth client. The code
  /// is exchanged in one of two ways, and exactly one must be given:
  ///
  /// * [clientSecret]: the secret of that Desktop app client. The exchange
  ///   and the refresh go straight to Google. Google does not treat the
  ///   secret of a Desktop client as confidential; **never pass the secret of
  ///   a Web application client**, which is.
  /// * [exchangeEndpoint]: an `https` URL of your server, which holds the
  ///   secret and makes the exchange (the JSON contract of 0.3). The ID token
  ///   then comes through your server, so its signature is checked against
  ///   Google's keys.
  ///
  /// [store] replaces the default shared_preferences store. Refresh tokens
  /// are kept in memory only and are never written to either (see the
  /// CHANGELOG of 0.4.0).
  ///
  /// [presenter] opens the sign-in page; by default the system browser
  /// ([launchUrl]). [port] fixes the port of the loopback server (any free
  /// port by default).
  ///
  /// Throws an [UnsupportedError] on Android and iOS (use `google_sign_in`
  /// there) and an [ArgumentError] for a bad configuration.
  static Future<void> register({
    required String clientId,
    String? clientSecret,
    String? exchangeEndpoint,
    Store? store,
    UrlPresenter? presenter,
    int? port,
  }) async {
    // The real platform. Only under `flutter test` does
    // debugDefaultTargetPlatformOverride stand in for it (an app may set it to
    // try another platform's look on a desktop).
    final TargetPlatform? forced =
        Platform.environment.containsKey('FLUTTER_TEST')
        ? debugDefaultTargetPlatformOverride
        : null;
    final bool mobile = forced != null
        ? forced == TargetPlatform.android || forced == TargetPlatform.iOS
        : Platform.isAndroid || Platform.isIOS;
    if (mobile) {
      throw UnsupportedError(
        'google_sign_in_dartio runs on macOS, Windows and Linux only. Use '
        'the google_sign_in plugin on Android and iOS.',
      );
    }
    validateRegisterConfig(clientId: clientId);
    if (clientSecret != null && exchangeEndpoint != null) {
      throw ArgumentError(
        'Pass either clientSecret (a Desktop app client) or exchangeEndpoint, '
        'not both.',
      );
    }
    final GoogleTokenClient tokenClient;
    if (exchangeEndpoint != null) {
      tokenClient = GoogleTokenClient.endpoint(
        clientId: clientId,
        exchangeEndpoint: Uri.parse(exchangeEndpoint),
      );
    } else if (clientSecret != null) {
      tokenClient = GoogleTokenClient.direct(
        clientId: clientId,
        clientSecret: clientSecret,
      );
    } else {
      // Google's token endpoint refuses the exchange of a Desktop app client
      // without its secret.
      throw ArgumentError(
        'Pass the clientSecret of your Desktop app OAuth client, or an '
        'exchangeEndpoint of your own that holds it.',
      );
    }

    if (store == null) {
      WidgetsFlutterBinding.ensureInitialized();
      store = _SharedPreferencesStore(await SharedPreferences.getInstance());
    }

    // The plug-in point of the secure store: it replaces this DataStorage for
    // the default store (store == null above), and a custom store keeps it.
    final SessionStore sessionStore = DataStorage._(
      store: store,
      clientId: clientId,
    );

    platform.GoogleSignInPlatform.instance = GoogleSignInDart._(
      clientId: clientId,
      tokenClient: tokenClient,
      sessionStore: sessionStore,
      presenter: presenter ?? _launch,
      port: port,
    );
  }

  static Future<void> _launch(Uri uri) async {
    if (!await launchUrl(uri)) {
      throw StateError('No browser could open the sign-in page.');
    }
  }

  final String _clientId;
  final GoogleTokenClient _tokens;
  final SessionStore _store;
  final int? _port;
  final Duration _runTimeout;
  final GoogleSigningKeyCache? _keys;

  List<String> _scopes = _kBaseScopes;
  String? _hostedDomain;

  /// The session of this run. Its refresh token exists only here.
  StoredSession? _session;

  /// The user id of the last session, as a `login_hint`. Dropped by
  /// [disconnect].
  String? _loginHint;

  /// Bumped by [signOut], [disconnect] and each completed sign-in. A sign-in
  /// or a refresh that started under an older value drops its result.
  int _generation = 0;

  Future<SessionStoreAvailability>? _loaded;
  SessionStoreAvailability _availability = SessionStoreAvailability.failed;
  Future<StoredSession>? _refreshing;
  Future<void> _storeQueue = Future<void>.value();

  /// Opens the sign-in page. See [UrlPresenter].
  UrlPresenter presenter;

  @override
  Future<void> init({
    String? hostedDomain,
    List<String> scopes = const <String>[],
    platform.SignInOption signInOption = platform.SignInOption.standard,
    String? clientId,
  }) async {
    if (clientId != null && clientId != _clientId) {
      throw ArgumentError.value(
        clientId,
        'clientId',
        'is not the client id the plugin was registered with',
      );
    }
    if (scopes.any((String scope) => scope.isEmpty || scope.contains(' '))) {
      throw ArgumentError.value(
        scopes,
        'scopes',
        'OAuth 2.0 scopes for Google APIs are not empty and have no spaces',
      );
    }
    validateRegisterConfig(clientId: _clientId, hostedDomain: hostedDomain);
    _scopes = <String>{..._kBaseScopes, ...scopes}.toList();
    _hostedDomain = hostedDomain;
  }

  @override
  Future<platform.GoogleSignInUserData?> signInSilently() async {
    final SessionStoreAvailability availability = await _load();
    StoredSession? session = _session;
    if (session == null) {
      if (availability == SessionStoreAvailability.failed) {
        throw PlatformException(
          code: _kSignInFailedError,
          message: 'The stored session cannot be read.',
        );
      }
      throw PlatformException(code: _kSignInRequiredError);
    }
    final DateTime now = DateTime.now();
    if (_accessUsable(session, now) && _idTokenUsable(session, now)) {
      return _userData(session);
    }
    if (session.refreshToken != null) {
      session = await _refresh();
      return _userData(session);
    }
    if (_accessUsable(session, now)) {
      return _userData(session);
    }
    throw PlatformException(code: _kSignInRequiredError);
  }

  @override
  Future<platform.GoogleSignInUserData?> signIn() async {
    await _load();
    final StoredSession? session = _session;
    if (session != null && _accessUsable(session, DateTime.now())) {
      return _userData(session);
    }
    return _userData(
      await _interactiveSignIn(
        scopes: _scopes,
        loginHint: _loginHint,
        prompt: 'select_account',
      ),
    );
  }

  @override
  Future<platform.GoogleSignInTokenData> getTokens({
    required String email,
    bool? shouldRecoverAuth = true,
  }) async {
    await _load();
    StoredSession? session = _session;
    if (session != null && _accessUsable(session, DateTime.now())) {
      return _tokenData(session);
    }
    if (session?.refreshToken != null) {
      try {
        return _tokenData(await _refresh());
      } on PlatformException catch (e) {
        // A network error or a refused answer never opens the browser.
        if (e.code != _kSignInRequiredError) {
          rethrow;
        }
      }
    }
    if (shouldRecoverAuth ?? true) {
      session = await _interactiveSignIn(
        scopes: _scopes,
        loginHint: _loginHint,
        prompt: 'select_account',
      );
      return _tokenData(session);
    }
    throw PlatformException(code: _kUserRecoverableAuthError);
  }

  /// Signs out this client on this device: the session is removed from
  /// memory and from the store, and nothing is revoked. The user id stays in
  /// memory as the `login_hint` of the next sign-in.
  @override
  Future<void> signOut() async {
    final SessionStoreAvailability availability = await _load();
    _generation++;
    _loginHint = _session?.subject ?? _loginHint;
    _session = null;
    if (availability == SessionStoreAvailability.available) {
      await _storeCall(_store.delete);
    }
  }

  /// Removes the session from memory and from the store first, the user id
  /// too, then asks Google to revoke the grant with the refresh token (or,
  /// without one, an access token that is still valid).
  ///
  /// Throws, after the local clean-up: a [PlatformException] `network_error`
  /// when Google could not be reached, and [revokeUnconfirmedError] when only
  /// an access token was left and Google did not confirm the revoke.
  @override
  Future<void> disconnect() async {
    final SessionStoreAvailability availability = await _load();
    _generation++;
    final StoredSession? session = _session;
    _session = null;
    _loginHint = null;
    if (availability == SessionStoreAvailability.available) {
      await _storeCall(_store.delete);
    }
    if (session == null) {
      return;
    }
    final String? refreshToken = session.refreshToken;
    final String? accessToken = _accessUsable(session, DateTime.now())
        ? session.accessToken
        : null;
    final String? token = refreshToken ?? accessToken;
    if (token == null) {
      throw PlatformException(
        code: revokeUnconfirmedError,
        message:
            'Signed out on this device. No valid token was left to revoke the '
            'grant with.',
      );
    }
    final RevokeOutcome outcome;
    try {
      outcome = await _tokens.revoke(token);
    } on TokenClientException catch (e) {
      throw _fromTokenClient(e, 'Google could not revoke the grant');
    }
    // For a refresh token "unknown" means the grant is gone; for an access
    // token it says nothing of the grant.
    if (outcome == RevokeOutcome.tokenUnknown && refreshToken == null) {
      throw PlatformException(
        code: revokeUnconfirmedError,
        message:
            'Signed out on this device. Google did not confirm that the grant '
            'is revoked.',
      );
    }
  }

  @override
  Future<bool> isSignedIn() async {
    await _load();
    final StoredSession? session = _session;
    return session != null &&
        (session.refreshToken != null ||
            _accessUsable(session, DateTime.now()));
  }

  /// Drops the cached access token only. The grant stays.
  @override
  Future<void> clearAuthCache({String? token}) async {
    final SessionStoreAvailability availability = await _load();
    final StoredSession? session = _session;
    if (session == null || session.accessToken == null) {
      return;
    }
    final StoredSession next = session.copyWith(clearAccessToken: true);
    _session = next;
    if (availability == SessionStoreAvailability.available) {
      await _storeCall(() => _store.write(next));
    }
  }

  /// Runs a full sign-in for the granted scopes and [scopes], with
  /// `prompt=consent` and the user as `login_hint` (Google does not support
  /// incremental authorization for installed apps). A result for another
  /// account is refused and the session stays as it was.
  @override
  Future<bool> requestScopes(List<String> scopes) async {
    await _load();
    final StoredSession? session = _session;
    if (session == null) {
      throw PlatformException(code: _kSignInRequiredError);
    }
    if (scopes.every(session.scopes.contains)) {
      return true;
    }
    final StoredSession next = await _interactiveSignIn(
      scopes: <String>{..._scopes, ...session.scopes, ...scopes}.toList(),
      loginHint: session.subject,
      prompt: 'consent',
      requiredSubject: session.subject,
    );
    return scopes.every(next.scopes.contains);
  }

  @override
  Future<bool> canAccessScopes(
    List<String> scopes, {
    String? accessToken,
  }) async {
    await _load();
    final StoredSession? session = _session;
    return session != null && scopes.every(session.scopes.contains);
  }

  // --- The store ---

  /// Reads the store once per instance. The secure store will probe here
  /// (lazily, off the UI isolate).
  Future<SessionStoreAvailability> _load() => _loaded ??= _readStore();

  Future<SessionStoreAvailability> _readStore() async {
    try {
      final SessionStoreAvailability availability = await _store.availability();
      if (availability == SessionStoreAvailability.available) {
        final StoredSession? stored = await _storeCall(_store.read);
        // A sign-in of this run may have finished first.
        if (_session == null && _generation == 0) {
          _session = stored;
          _loginHint = stored?.subject;
        }
      }
      _availability = availability;
    } catch (_) {
      _availability = SessionStoreAvailability.failed;
    }
    return _availability;
  }

  /// Runs [call] after every store call issued before it.
  Future<T> _storeCall<T>(Future<T> Function() call) {
    final Future<T> result = _storeQueue.then((_) => call());
    _storeQueue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Makes [next] the session, if nothing signed out or signed in since
  /// [started]: first the store, then memory. [bump] for a sign-in.
  Future<StoredSession> _commit(
    StoredSession next, {
    required int started,
    required bool bump,
    required String supersededCode,
  }) async {
    if (_generation != started) {
      throw PlatformException(
        code: supersededCode,
        message: 'A sign-out or another sign-in came first.',
      );
    }
    if (_availability == SessionStoreAvailability.available) {
      try {
        await _storeCall(() => _store.write(next));
      } catch (_) {
        throw PlatformException(
          code: _kSignInFailedError,
          message: 'The session could not be saved.',
        );
      }
    }
    if (_generation != started) {
      // The sign-out's delete was queued after this write: the store is empty.
      throw PlatformException(
        code: supersededCode,
        message: 'A sign-out or another sign-in came first.',
      );
    }
    if (bump) {
      _generation++;
    }
    _session = next;
    _loginHint = next.subject;
    return next;
  }

  // --- The sign-in ---

  Future<StoredSession> _interactiveSignIn({
    required List<String> scopes,
    required String? loginHint,
    required String prompt,
    String? requiredSubject,
  }) async {
    await _load();
    final int started = _generation;
    final String state = randomUnreservedString();
    final String nonce = randomUnreservedString();
    final Stopwatch clock = Stopwatch()..start();
    Duration remaining() => _runTimeout - clock.elapsed - _kDeadlineMargin;

    final SecureFlow<StoredSession> flow =
        OAuthFlow.authorization(
          providerId: 'google.com',
          state: state,
          port: _port ?? 0,
          pkce: true,
          authorizationUrl: (String redirectUri) => Uri.https(
            'accounts.google.com',
            '/o/oauth2/v2/auth',
            <String, String>{
              'client_id': _clientId,
              'redirect_uri': redirectUri,
              'response_type': 'code',
              'scope': scopes.join(' '),
              'state': state,
              'nonce': nonce,
              'access_type': 'offline',
              'prompt': prompt,
              'login_hint': ?loginHint,
              'hd': ?_hostedDomain,
            },
          ),
        ).map(
          (OAuthResult result) => _exchange(
            result,
            nonce: nonce,
            scopes: scopes,
            remaining: remaining,
          ),
        );

    final StoredSession session;
    try {
      session = await flow.run(
        presenter: CallbackPresenter((Uri uri) => presenter(uri)),
        timeout: _runTimeout,
      );
    } on PlatformException {
      rethrow;
    } on SecureFlowTimeout {
      throw PlatformException(
        code: _kSignInFailedError,
        message: 'The sign-in timed out.',
      );
    } catch (e) {
      throw PlatformException(
        code: _kSignInFailedError,
        message: 'The sign-in did not complete (${e.runtimeType}).',
      );
    }
    // Only now, after the run returned it: a result the run dropped (its
    // timeout came first) never gets here.
    if (requiredSubject != null && session.subject != requiredSubject) {
      throw PlatformException(
        code: _kSignInFailedError,
        message: 'The sign-in was for another account.',
      );
    }
    return _commit(
      session,
      started: started,
      bump: true,
      supersededCode: _kSignInFailedError,
    );
  }

  /// The code exchange, while the browser waits: exchange, validate the ID
  /// token, userinfo; nothing is stored here. Every call shares the run's
  /// remaining time.
  Future<StoredSession> _exchange(
    OAuthResult result, {
    required String nonce,
    required List<String> scopes,
    required Duration Function() remaining,
  }) async {
    if (result is! OAuthRedirect) {
      throw PlatformException(code: _kSignInFailedError);
    }
    final String? error = result.parameters['error'];
    if (error != null) {
      throw PlatformException(
        code: error == 'access_denied'
            ? _kSignInCanceledError
            : _kSignInFailedError,
        message: 'Google did not authorize the sign-in.',
      );
    }
    final String? code = result.parameters['code'];
    final String? verifier = result.codeVerifier;
    if (code == null || code.isEmpty || verifier == null) {
      throw PlatformException(
        code: _kSignInFailedError,
        message: 'The redirect carried no code.',
      );
    }
    final TokenResponse tokens;
    try {
      tokens = await _tokens.exchangeCode(
        code: code,
        codeVerifier: verifier,
        redirectUri: result.redirectUri,
        timeout: remaining(),
      );
    } on TokenClientException catch (e) {
      throw _fromTokenClient(e, 'The code exchange failed');
    }
    final String? idToken = tokens.idToken;
    if (idToken == null) {
      throw PlatformException(
        code: _kSignInFailedError,
        message: 'The code exchange returned no ID token.',
      );
    }
    final IdTokenClaims? claims = await _claimsOf(idToken, remaining);
    final Checked<ValidatedIdToken> checked = validateSignInIdToken(
      claims,
      mode: _mode,
      clientId: _clientId,
      nonce: nonce,
      now: DateTime.now(),
      hostedDomain: _hostedDomain,
    );
    final ValidatedIdToken? token = checked.value;
    if (token == null) {
      throw _refused(checked.failure!);
    }
    final AcceptedIdentity identity = await _bind(
      token,
      tokens.accessToken,
      remaining(),
    );
    return StoredSession(
      subject: identity.subject,
      email: identity.email!,
      displayName: identity.displayName,
      photoUrl: identity.photoUrl,
      accessToken: tokens.accessToken,
      accessTokenExpiry: tokens.expiresAt,
      idToken: identity.idToken,
      idTokenExpiry: identity.idTokenExpiry,
      scopes: tokens.scopes ?? scopes,
      refreshToken: tokens.refreshToken,
    );
  }

  IdTokenExchangeMode get _mode => _tokens.viaEndpoint
      ? IdTokenExchangeMode.endpoint
      : IdTokenExchangeMode.direct;

  /// The claims of [idToken] from the source of the mode: unverified in
  /// direct mode (the token came over TLS from Google), verified against
  /// Google's keys in endpoint mode.
  Future<IdTokenClaims?> _claimsOf(
    String idToken,
    Duration Function() remaining,
  ) async {
    final GoogleSigningKeyCache? keys = _keys;
    final IdTokenClaimsSource source = keys == null
        ? const DirectIdTokenClaims()
        : VerifiedIdTokenClaims.google(
            ({required bool refetch}) =>
                keys.keys(refetch: refetch, timeout: remaining()),
          );
    try {
      return await source.claimsOf(idToken);
    } on TokenClientException catch (e) {
      throw _fromTokenClient(e, "Google's signing keys could not be fetched");
    }
  }

  /// Userinfo with [accessToken], bound to [token]: the same `sub`, an email,
  /// and `email_verified`.
  Future<AcceptedIdentity> _bind(
    ValidatedIdToken token,
    String accessToken,
    Duration timeout,
  ) async {
    final Map<String, Object?> userinfo;
    try {
      userinfo = await _tokens.userinfo(accessToken, timeout: timeout);
    } on TokenClientException catch (e) {
      throw _fromTokenClient(e, 'The userinfo request failed');
    }
    final Checked<AcceptedIdentity> bound = bindUserinfo(token, userinfo);
    final AcceptedIdentity? identity = bound.value;
    if (identity == null) {
      throw _refused(bound.failure!);
    }
    if (identity.email == null || !identity.emailVerified) {
      throw PlatformException(
        code: _kSignInFailedError,
        message: 'The account has no verified email.',
      );
    }
    return identity;
  }

  // --- The refresh ---

  /// One refresh at a time: concurrent callers share it.
  Future<StoredSession> _refresh() {
    return _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);
  }

  Future<StoredSession> _doRefresh() async {
    final int started = _generation;
    final StoredSession session = _session!;
    final String refreshToken = session.refreshToken!;
    final Stopwatch clock = Stopwatch()..start();
    Duration remaining() =>
        GoogleTokenClient.defaultTimeout - clock.elapsed - _kDeadlineMargin;

    final TokenResponse tokens;
    try {
      tokens = await _tokens.refresh(refreshToken, timeout: remaining());
    } on TokenClientException catch (e) {
      if (e.failure == TokenClientFailure.rejected &&
          e.error == 'invalid_grant') {
        // The grant is gone: so is the session.
        if (_generation == started) {
          _generation++;
          _session = null;
          if (_availability == SessionStoreAvailability.available) {
            await _storeCall(_store.delete).catchError((Object _) {});
          }
        }
        throw PlatformException(code: _kSignInRequiredError);
      }
      throw _fromTokenClient(e, 'The refresh failed');
    }

    StoredSession next = session;
    final String? idToken = tokens.idToken;
    if (idToken != null) {
      final IdTokenClaims? claims = await _claimsOf(idToken, remaining);
      final Checked<ValidatedIdToken> checked = validateRefreshedIdToken(
        claims,
        mode: _mode,
        clientId: _clientId,
        storedSubject: session.subject,
        now: DateTime.now(),
        hostedDomain: _hostedDomain,
      );
      final ValidatedIdToken? token = checked.value;
      if (token == null) {
        throw _refused(checked.failure!);
      }
      final AcceptedIdentity identity = await _bind(
        token,
        tokens.accessToken,
        remaining(),
      );
      next = next.copyWith(
        email: identity.email,
        displayName: identity.displayName,
        photoUrl: identity.photoUrl,
        idToken: identity.idToken,
        idTokenExpiry: identity.idTokenExpiry,
      );
    }
    // Without a new ID token the stored one stays, handed out only while
    // idTokenUsableAt says so.
    next = next.copyWith(
      accessToken: tokens.accessToken,
      accessTokenExpiry: tokens.expiresAt,
      scopes: tokens.scopes,
      refreshToken: tokens.refreshToken,
    );
    return _commit(
      next,
      started: started,
      bump: false,
      supersededCode: _kSignInRequiredError,
    );
  }

  // --- Helpers ---

  static bool _accessUsable(StoredSession session, DateTime now) =>
      session.accessToken != null &&
      now.isBefore(session.accessTokenExpiry.subtract(_kAccessTokenSkew));

  static bool _idTokenUsable(StoredSession session, DateTime now) {
    final DateTime? expiry = session.idTokenExpiry;
    return session.idToken != null &&
        expiry != null &&
        idTokenUsableAt(expiry, now);
  }

  static platform.GoogleSignInUserData _userData(StoredSession session) =>
      platform.GoogleSignInUserData(
        id: session.subject,
        email: session.email,
        displayName: session.displayName,
        photoUrl: session.photoUrl,
        idToken: _idTokenUsable(session, DateTime.now())
            ? session.idToken
            : null,
      );

  static platform.GoogleSignInTokenData _tokenData(StoredSession session) =>
      platform.GoogleSignInTokenData(
        idToken: _idTokenUsable(session, DateTime.now())
            ? session.idToken
            : null,
        accessToken: session.accessToken,
      );

  /// A refusal of the ID token or of userinfo: `sign_in_failed`, with the
  /// check's name only.
  static PlatformException _refused(IdTokenFailure failure) =>
      PlatformException(
        code: _kSignInFailedError,
        message: 'The ID token was refused (${failure.reason.name}).',
      );

  /// [e] carries only the failure, the status and an allow-listed code.
  static PlatformException _fromTokenClient(
    TokenClientException e,
    String what,
  ) => PlatformException(
    code:
        e.failure == TokenClientFailure.network ||
            e.failure == TokenClientFailure.timeout
        ? _kNetworkError
        : _kSignInFailedError,
    message: '$what: $e.',
  );
}
