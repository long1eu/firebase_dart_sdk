import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show EmulatorHost;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/internal.dart' show Log;
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:firebase_auth_providers_dart/src/auth_constants.dart';
import 'package:firebase_auth_providers_dart/src/phone_auth.dart';
import 'package:firebase_auth_providers_dart/src/secure_flow_errors.dart';
import 'package:secure_flow/secure_flow.dart'
    show
        AppleRelay,
        CodeEntryFlow,
        FacebookDeviceFlow,
        FacebookDeviceToken,
        facebookDeviceDefaultTimeout,
        SecureEnvironment,
        SecurePresenter;

import 'action_code.dart';
import 'apple_sign_in.dart';
import 'app_verification.dart';
import 'auth_credential.dart';
import 'auth_emulator_config.dart';
import 'auth_exception.dart';
import 'auth_storage.dart';
import 'auth_user.dart';
import 'storage/file_auth_storage_stub.dart'
    if (dart.library.io) 'storage/file_auth_storage_io.dart'
    show FileAuthStorage, fileAuthStorageId;
import 'multi_factor.dart';
import 'multi_factor_api.dart';
import 'oauth_loopback/oauth_loopback.dart';
import 'oauth_loopback/oauth_loopback_stub.dart'
    if (dart.library.io) 'oauth_loopback/oauth_loopback_io.dart';
import 'user_record.dart';
import 'password_policy.dart';
import 'recaptcha_config.dart';
import 'recaptcha_enterprise.dart';
import 'environment_stub.dart'
    if (dart.library.io) 'environment_io.dart'
    if (dart.library.js_interop) 'environment_web.dart';

/// Firebase Auth user sign-in over the Identity Toolkit and Secure Token REST APIs: anonymous, email and password,
/// email link, custom tokens, and federated providers by token exchange.
///
/// It is the token provider of a [FirebaseApp]: Firestore sends the ID token of the signed-in user with every
/// request (so the security rules see `request.auth`), and follows sign-in, sign-out and a switch of users like the
/// official SDKs do (the streams restart with the new identity and the pending writes of each user stay with that
/// user).
///
/// ```dart
/// import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
/// import 'package:firebase_app_dart/firebase_app_dart.dart';
/// import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
///
/// Future<void> main() async {
///   final FirebaseApp app = FirebaseApp.withOptions(
///     const FirebaseOptions(
///       apiKey: '<the Web API key of the project>',
///       appId: '1:1234567890:dart:example',
///       projectId: 'my-project',
///     ),
///   );
///   // Before FirebaseFirestore.instanceFor: it becomes the token provider of the app.
///   final FirebaseAuth auth = await FirebaseAuth.forApp(app);
///   final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
///
///   final User user = await auth.signInAnonymously();
///   await firestore.doc('users/${user.uid}').set(<String, Object?>{'seen': true});
///   await auth.signOut();
/// }
/// ```
///
/// **Sign-in.** [signInAnonymously], [createUserWithEmailAndPassword], [signInWithEmailAndPassword],
/// [signInWithEmailLink], [signInWithCustomToken] and [signInWithCredential] each replace the current user (if any)
/// and return a [UserCredential]: the new user (read from the backend with `accounts:lookup`, like the JS SDK) with
/// [AdditionalUserInfo]. They complete after [userChanges], [authStateChanges], [idTokenChanges] and
/// [onTokenChanged] have emitted and their listeners had a turn of the event loop, so a Firestore write issued
/// right after belongs to the new user. When two sign-ins overlap, the later one wins and the earlier one throws
/// `cancelled`. [linkWithCredential], [reauthenticateWithCredential] and [unlink] act on the signed-in user.
///
/// **Token refresh.** The ID token lives for an hour. It is refreshed with the refresh token when it is within
/// five minutes ([refreshBefore]) of its expiry: on demand when a token is requested ([getAccessToken]), and
/// ahead of time while somebody listens to [onTokenChanged] (FirebaseFirestore does). A failed refresh ahead of time is
/// retried after 30 seconds, then 1, 2, 4, 8 and 16 minutes. A refresh that the backend refuses because the
/// session ended (the account was deleted or disabled, the refresh token revoked) signs the user out.
///
/// **Sign-out.** [signOut] removes the session from this instance and from the storage. It does not revoke the
/// refresh token on the backend, like the other Firebase SDKs; and, like the user objects of the JS SDK, an
/// [User] or [UserCredential] handed out before keeps its session: [updateCurrentUser] with it signs that user
/// in again. Drop those objects to forget the session in memory.
///
/// **Session.** The session (the refresh token) is kept in an [AuthStorage]; the default, [InMemoryAuthStorage],
/// forgets it when the process ends. [restore] (called by [forApp]) loads a stored session. When the storage fails
/// to write a new session, the user is signed in and announced all the same, and the operation throws a
/// [FirebaseAuthSessionNotSavedException] (`session-not-saved`); the next token refresh writes the session again.
/// A failing storage never signs the user out. A change of user is announced in the step it happens, before the
/// storage is entered, so a sign-in is visible before its future completes; await [signOut]. When it fails to delete
/// the session at [signOut], the user is signed out all the same and [signOut] throws the error of the storage;
/// [restore] on that instance deletes it again instead of loading it, but a new instance still finds it.
///
/// **Other tabs.** With a storage that reports the changes other tabs make
/// ([ObservableAuthStorage]: the web storages of this package), the instance follows them while it
/// uses the storage, like the JS SDK: a sign-out there signs out here, another user signed in there
/// becomes the user here, and new tokens or user data of the same user are taken over. It reads
/// what the other tab stored and never writes it back. The streams emit as for a sign-in or
/// sign-out here, and the [beforeAuthStateChanged] callbacks do not run (as in JS). Before it
/// stores an update of the user's session (a rotated refresh token, new user data), it reads the
/// storage, and takes over a sign-out or another user stored there instead of writing over it.
///
/// **Errors.** Requests fail with a [FirebaseAuthException]; its [FirebaseAuthException.code] lists
/// the codes. Any request can fail with `network-request-failed`, `too-many-requests`, `invalid-api-key` or
/// `internal-error`. The operations of the signed-in user throw `null-user` when nobody is signed in, and sign the
/// user out when the backend answers `user-disabled` or `user-token-expired`. After [dispose] the operations
/// throw a [StateError].
///
/// **Emulator.** Pass `emulatorHost` (for example from [emulatorHostFromEnvironment]) to talk to the Firebase
/// Auth emulator. Against a real Firebase project were run: Google sign-in through [signInWithOAuthLoopback] with
/// a "Desktop app" client (2026-11-20); and, on 2026-11-28, Google through `OAuthFlow.discovery`, the GitHub
/// loopback sign-in and a reCAPTCHA v2 token on localhost (Firebase's acceptance of that token was not checked).
/// The rest was tested with unit tests and against the emulator.
///
/// Account management follows the REST-backed operations of the JS SDK: password reset, email verification and
/// action codes, email, password and profile updates, reauthentication, account deletion, the sign-in methods of
/// an email address, and [validatePassword]. [tenantId] and [languageCode] are sent like the JS SDK sends them.
/// This is not a port of the whole Firebase Auth SDK: a federated provider's token comes from the app (there are
/// no popup and redirect flows).
///
/// **Phone.** [verifyPhoneNumber] sends an SMS code and returns a verification id;
/// [PhoneAuthProvider.credential] pairs it with the code the user typed in, for
/// [signInWithCredential], [linkWithCredential], [reauthenticateWithCredential] and
/// [updatePhoneNumber]. The request needs a proof that it comes from a real app ([AppVerification]:
/// a reCAPTCHA token, or none for the emulator). There is no instant verification and no automatic
/// reading of the SMS: the user types the code in. [verifyPhoneNumberInteractively] does both steps
/// for a program without a code field of its own.
///
/// **Multi-factor authentication** works with authenticator apps (TOTP) and SMS (it needs Identity
/// Platform with the factor enabled for the project): [startTotpEnrollment] and
/// [finalizeTotpEnrollment], or [startPhoneEnrollment] and [finalizePhoneEnrollment], enrol one,
/// [unenrollMultiFactor] removes a factor, and [User.enrolledFactors] lists them. A sign-in or
/// reauthentication of an account with a second factor throws a [FirebaseAuthMultiFactorException]
/// (`multi-factor-auth-required`) whose [FirebaseAuthMultiFactorException.resolver] finishes it
/// with a code of the app or of an SMS.
class FirebaseAuth implements AuthTokenProvider {
  /// Creates an instance for the project of [apiKey] (the Web API key of the Firebase project).
  ///
  /// Call [restore] before using it to pick up a stored session. [forApp] does both and registers the instance
  /// with the app.
  ///
  /// * [storage] keeps the session; [storageKey] is the key it is stored under (by default derived from the API
  ///   key, so that two projects do not share a session).
  /// * [sessionStorage] keeps the session for [AuthPersistence.session] (on the web, for example
  ///   `WebAuthStorage.session()`); without it that persistence is memory. [persistence] is the storage the
  ///   instance starts on, and restores from: [storage] by default ([AuthPersistence.local]). See [setPersistence].
  /// * [emulatorHost] (`host:port`) sends every request to the Firebase Auth emulator instead of Google, over plain
  ///   HTTP (over HTTPS for a Cloud Workstations host, a name ending in `.cloudworkstations.dev`). A URL is
  ///   accepted too, like the one of `connectAuthEmulator` in the JS SDK: `http://host:port` or
  ///   `https://host[:port]`, whose scheme is then used and whose port may be left out (80 or 443). The host and
  ///   the port follow the one emulator host rule of these packages: the host is a name of letters, digits, `.`
  ///   and `-` or an IP address (an IPv6 address in brackets, an IPv4 address as four decimal parts), the port is
  ///   1 to 65535, and a production host of Google or Firebase (`*.googleapis.com`, `*.google.com`, `*.run.app`,
  ///   `*.web.app`, `*.appspot.com` and the like) is never an emulator. An [ArgumentError] is thrown for anything
  ///   else: user info, a path, a query, `_`, `%`, a bare host without a port. Its message never repeats the
  ///   value. An emulator that is not on the loopback interface gets a warning in the log, like the JS SDK warns
  ///   for every emulator: passwords and tokens travel to it, unencrypted over `http`;
  ///   `emulatorOptions: AuthEmulatorOptions(disableWarnings: true)` leaves that warning out. See
  ///   [emulatorHostFromEnvironment] and [emulatorConfig].
  ///
  ///   The JS SDK throws a `FirebaseAuthException` (`invalid-emulator-scheme`) only for a URL without `http://`
  ///   or `https://` (`packages/auth/src/core/auth/emulator.ts:51-55`) and does not check the rest. Here a
  ///   scheme is optional (`host:port` is the form of `FIREBASE_AUTH_EMULATOR_HOST`), every invalid value is a
  ///   programming error thrown before any request, and [emulatorOrigin] shares the check with
  ///   `firebase_admin_dart`, so it stays an [ArgumentError]; an `ftp://` scheme is one.
  ///
  ///   A stored session belongs to the backend that issued it. An instance of an emulator does not restore a
  ///   session of the real service that is in [storage], and leaves it there; an instance of the real service
  ///   does the same with a session of an emulator, and an emulator with that of another emulator origin
  ///   (`127.0.0.1:9099` and `localhost:9099` are two). They share the one stored value of [storageKey]: a
  ///   sign-in on one writes over the session of the other. See [restore] (which names the two cases in which
  ///   the session of another backend is deleted all the same) and [useAuthEmulator].
  /// * [appId] (the `appId` of the app's options) is sent as `X-Firebase-gmpid`, and the token of [appCheck]
  ///   as `X-Firebase-AppCheck`, with every request, like the JS SDK does. [forApp] takes both from the app.
  /// * [apiKeyHeaders] (the `apiKeyHeaders` of the app's options) name the app to an API key that is limited to an
  ///   Android or an Apple app. They go to Google with the key, not to the emulator, and not in a browser. [forApp]
  ///   takes them from the app. They are no proof of who calls, and their values are not checked here.
  /// * [httpClient] is used for all requests and is not closed by [dispose]; without it one is created and closed.
  /// * [requestTimeout] bounds every request: one that takes longer fails with `network-request-failed`.
  /// * [recaptchaEnterprise] makes the reCAPTCHA Enterprise tokens of the requests that the
  ///   project's reCAPTCHA configuration protects; see [initializeRecaptchaConfig]. Without it,
  ///   requests go out without one and the backend decides.
  /// * [isCurrent], when given, is asked whether this instance is still the one in use (for example still the
  ///   client of a live app) wherever the instance checks that it is not disposed: by [getAccessToken], the
  ///   sign-ins and the account operations, by [currentUser], [uid] and [refreshToken], and before every event of
  ///   its streams. The first `false` (or a throw) starts [dispose]: from then on the instance is disposed, also for
  ///   the call that asked, which gets null or a [FirebaseAuthDisposedError]. Without it, only [dispose] ends
  ///   the instance.
  /// * [clock] and [createTimer] are for tests.
  FirebaseAuth({
    required this.apiKey,
    this.appId,
    this.recaptchaEnterprise,
    Map<String, String>? apiKeyHeaders,
    AppCheckTokenProvider? appCheck,
    AuthStorage? storage,
    AuthStorage? sessionStorage,
    AuthPersistence persistence = AuthPersistence.local,
    String? storageKey,
    String? emulatorHost,
    AuthEmulatorOptions emulatorOptions = const AuthEmulatorOptions(),
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 30),
    DateTime Function()? clock,
    Timer Function(Duration delay, void Function() callback)? createTimer,
    bool Function()? isCurrent,
  }) : _isCurrent = isCurrent,
       _emulatorHost = emulatorHost,
       _emulatorConfig = emulatorHost == null
           ? null
           : _emulatorConfigOf(emulatorHost, emulatorOptions),
       _apiKeyHeaders = apiKeyHeaders == null || _isWeb
           ? const <String, String>{}
           : Map<String, String>.unmodifiable(apiKeyHeaders),
       _appCheck = appCheck,
       _localStorage = storage ?? InMemoryAuthStorage(),
       _sessionStorage = sessionStorage,
       _storageKey = storageKey ?? 'firebase_auth_providers_dart:$apiKey',
       _http = httpClient ?? http.Client(),
       _ownsHttp = httpClient == null,
       _requestTimeout = requestTimeout,
       _clock = clock ?? DateTime.now,
       _createTimer = createTimer ?? Timer.new {
    // Synchronous: a listener (FirebaseFirestore) hears about a new user before the sign-in call returns.
    _tokenChanges = StreamController<AuthTokenChange>.broadcast(
      sync: true,
      onListen: _scheduleProactiveRefresh,
      onCancel: _cancelProactiveRefresh,
    );
    _storage = _storageFor(persistence);
    _followStorage();
    if (persistence == AuthPersistence.none) {
      // Fail closed: a session an earlier run left in the local storage does not stay there. A failed delete is
      // owed, and [restore], [signOut] and [setStorage] try it again.
      _clearingLocal = _write(
        _localStorage,
        null,
      ).then<void>((_) {}, onError: (Object _) {});
    }
  }

  /// Creates the instance for [app] (with the API key and the application id of its options, and its App Check
  /// provider), restores a stored session and makes it the token provider of the app (`app.authProvider`). Call
  /// it before the Firestore instance of the app is created, and after the App Check provider is set on the app.
  ///
  /// The session is stored in [storage] (default: in memory) under a key made of the API key and the name of the
  /// app, so that two apps keep two sessions. [emulatorHost], [emulatorOptions], [httpClient] and
  /// [recaptchaEnterprise], [sessionStorage] and [persistence] are those of the constructor.
  ///
  /// One instance per app: while the app has a live (not disposed) instance of [forApp], another call for it throws a
  /// [FirebaseAuthException] with the code `already-initialized`, whatever the arguments are (the JS SDK returns the
  /// first instance when the options are equal). The instance is reserved before the first `await`, so of two calls
  /// that run at the same time only the first succeeds. To create another, [dispose] the first.
  ///
  /// Throws an [ArgumentError] for an invalid [emulatorHost] (nothing is reserved), and whatever the `read` of
  /// [storage] throws. In the second case the instance is the token provider of the app all the same, signed out,
  /// and the stored session is kept: call [restore] on it (`app.authProvider as FirebaseAuth`) to try again; another
  /// [forApp] throws `already-initialized`.
  ///
  /// The Auth emulator is chosen here, with [emulatorHost]: on the instance this returns (or installs),
  /// [useAuthEmulator] with another configuration throws `emulator-config-failed`.
  ///
  /// While the `read` of [storage] has not answered, this call does not complete, and the app is taken all the
  /// same: another [forApp] for it throws `already-initialized`. With a storage whose read never completes nobody
  /// gets the instance, so it cannot be disposed either; give the read of such a storage a timeout.
  ///
  /// ```dart
  /// final FirebaseAuth auth = await FirebaseAuth.forApp(
  ///   app,
  ///   emulatorHost: FirebaseAuth.emulatorHostFromEnvironment,
  /// );
  /// print(auth.currentUser?.uid); // the restored user, or null
  /// ```
  static Future<FirebaseAuth> forApp(
    FirebaseApp app, {
    AuthStorage? storage,
    AuthStorage? sessionStorage,
    AuthPersistence persistence = AuthPersistence.local,
    String? emulatorHost,
    AuthEmulatorOptions emulatorOptions = const AuthEmulatorOptions(),
    http.Client? httpClient,
    RecaptchaEnterpriseVerification? recaptchaEnterprise,
  }) async {
    final FirebaseAuth? existing = _ofApp[app];
    if (existing != null && !existing._disposed) {
      throw withAppName(
        const FirebaseAuthException(
          code: 'already-initialized',
          message:
              'This app already has a FirebaseAuth. Use that instance (app.authProvider); if its first restore '
              'failed, call restore() on it. To create another, dispose() it first.',
        ),
        app.name,
      );
    }
    final FirebaseAuth auth = FirebaseAuth(
      apiKey: app.options.apiKey,
      appId: app.options.appId,
      recaptchaEnterprise: recaptchaEnterprise,
      apiKeyHeaders: app.options.apiKeyHeaders,
      appCheck: app.appCheckProvider,
      storage: storage,
      sessionStorage: sessionStorage,
      persistence: persistence,
      storageKey:
          'firebase_auth_providers_dart:${app.options.apiKey}:${app.name}',
      emulatorHost: emulatorHost,
      emulatorOptions: emulatorOptions,
      httpClient: httpClient,
    ).._app = app;
    // Reserved before the first await: a second call that starts while this one restores sees it.
    _ofApp[app] = auth;
    // Used from here on, before the first await and also when the restore below throws (the instance is installed
    // all the same): [useAuthEmulator] with another configuration always throws on an instance of forApp, whoever
    // was restored.
    auth._used = true;
    try {
      await auth.restore();
    } finally {
      app.authProvider = auth;
    }
    return auth;
  }

  /// The instance [forApp] made for an app, also while it restores; another [forApp] for the app throws
  /// `already-initialized` until it is disposed.
  static final Expando<FirebaseAuth> _ofApp = Expando<FirebaseAuth>();

  /// The `host:port` of the Firebase Auth emulator from the `FIREBASE_AUTH_EMULATOR_HOST` environment variable, or
  /// null when it is not set (always null on the web, which has no environment).
  static String? get emulatorHostFromEnvironment =>
      environmentVariable('FIREBASE_AUTH_EMULATOR_HOST');

  /// Checks [emulatorHost] the way the constructor does and returns the origin requests to the Auth emulator go
  /// to: `http://host:port`, `https://host:port` for a Cloud Workstations host, or the scheme the value was given
  /// with. The host is in lowercase, an IPv6 address in its shortest text (`http://[::1]:9099`); a URL given
  /// without a port has none in the result.
  ///
  /// For other clients of the Auth emulator (for example `firebase_admin_dart`), so that they accept the
  /// same values. Throws an [ArgumentError] for user info, a path, a query, a bad or missing port or a production
  /// host of Google or Firebase, and logs a warning for a host off the loopback interface.
  ///
  /// ```dart
  /// print(FirebaseAuth.emulatorOrigin('127.0.0.1:9099')); // http://127.0.0.1:9099
  /// ```
  static String emulatorOrigin(String emulatorHost) =>
      _originOf(_emulatorConfigOf(emulatorHost, const AuthEmulatorOptions()));

  /// How long before its expiry an ID token is refreshed.
  static const Duration refreshBefore = Duration(minutes: 5);

  /// The Web API key of the project.
  final String apiKey;

  /// The app this instance was created for by [forApp] (`Auth.app` of the JS SDK; its `name` is `Auth.name`), or
  /// null for an instance made with the constructor.
  ///
  /// The rest of the JS SDK's `Auth.config` is here as separate members: [apiKey], [appId], [emulatorConfig] (the
  /// host and scheme requests go to, when not the real service) and [clientVersion].
  FirebaseApp? get app => _app;
  FirebaseApp? _app;

  /// The Auth emulator as it was passed to the constructor or to [useAuthEmulator] (`host:port`, or with a scheme), or
  /// null for the real service.
  String? get emulatorHost => _emulatorHost;
  String? _emulatorHost;

  /// Makes this instance one of the Firebase Auth emulator at [emulatorHost] (`host:port`, or
  /// `https://host:port`), as if it had been constructed with that `emulatorHost` (FlutterFire's
  /// `useAuthEmulator`, the JS SDK's `connectAuthEmulator`). For an instance that is created before the emulator is
  /// known, such as the one of a FlutterFire platform implementation. It must be the first thing done with the
  /// instance; an instance of [forApp] takes the emulator as an argument of [forApp] instead.
  ///
  /// In this order:
  ///
  /// 1. An invalid [emulatorHost] throws an [ArgumentError], as the constructor does, and changes nothing.
  /// 2. A disposed instance throws a [FirebaseAuthDisposedError].
  /// 3. The configuration the instance already has (the same scheme, host, port and [options]) does nothing,
  ///    whenever it is called.
  /// 4. Once the instance was used, another configuration throws a [FirebaseAuthException] with the code
  ///    `emulator-config-failed` and changes nothing. Used means: a request was started (a sign-in,
  ///    [getAccessToken] with a session, [getRecaptchaSiteKey], [validatePassword], ...), or [signOut],
  ///    [updateCurrentUser], [setStorage] or [setPersistence] was called, or the instance comes from [forApp].
  ///    The constructor, [restore], reading the storage, a session taken over from another tab and listening to
  ///    the streams are not a use. This is stricter than the JS SDK, where only a request counts
  ///    (`packages/auth/src/core/auth/emulator.ts:72-94`).
  /// 5. Otherwise the instance switches. A session it restored (or took over from another tab) is dropped from
  ///    memory, with the events of a sign-out and without touching the storage, and when [restore] was ever
  ///    called on this instance the storage is read again: [authStateReady] completes when that has finished
  ///    (with its error, if the read failed), and [signOut] waits for it. The result is that of a new instance
  ///    constructed with this `emulatorHost` after the same calls, whether the first restore had finished or not.
  ///
  /// A session belongs to the backend that issued it (the real service, or one emulator origin): the stored
  /// session of another backend is not loaded and is left in the storage until this instance signs somebody in,
  /// so a session of the real service that is stored is neither sent to the emulator nor deleted before that,
  /// and the reverse. `127.0.0.1:9099` and
  /// `localhost:9099` are two backends. There is no way back from an emulator to the real service.
  void useAuthEmulator(
    String emulatorHost, {
    AuthEmulatorOptions options = const AuthEmulatorOptions(),
  }) {
    final AuthEmulatorConfig config = _emulatorConfigOf(emulatorHost, options);
    _checkNotDisposed();
    if (config == _emulatorConfig) {
      return;
    }
    final _Session? session = _session;
    // Not used, yet a session with an ID token: it cannot happen (every way to get an ID token is a use), and is
    // refused all the same, so that an ID token of one backend is never left to be sent to the other.
    if (_used || session?.idToken != null) {
      const FirebaseAuthException error = FirebaseAuthException(
        code: 'emulator-config-failed',
        message:
            'useAuthEmulator must be called before this FirebaseAuth is used: before its first request, signOut, '
            'updateCurrentUser, setStorage and setPersistence. An instance of forApp takes emulatorHost as an '
            'argument of forApp.',
      );
      final String? name = _app?.name;
      throw name == null ? error : withAppName(error, name);
    }
    _emulatorHost = emulatorHost;
    _emulatorConfig = config;
    _emulatorSwitches++;
    // A restore or a take-over that is reading the storage loads nothing: it finds another session count.
    _generation++;
    _signInAttempt++;
    // What this instance may have left in the storage was learnt as an instance of the backend before.
    _ownOn.clear();
    if (session != null) {
      // In memory only: the stored session stays for the backend that issued it.
      _signOutFromStorage();
    }
    if (_restoreCalled) {
      // As a new instance would after the same calls. The error of the read reaches authStateReady(), which
      // returns the restore itself, and is not thrown here.
      restore().ignore();
    }
  }

  /// The parsed [emulatorHost] and the options it was given with, or null for the real service: the
  /// `emulatorConfig` of the JS SDK (`packages/auth/src/core/auth/emulator.ts:65-70`).
  ///
  /// Fixed once the instance was used: [useAuthEmulator] with another configuration then throws
  /// `emulator-config-failed`, like `connectAuthEmulator` of the JS SDK after the first request
  /// (`emulator.ts:72-94`).
  AuthEmulatorConfig? get emulatorConfig => _emulatorConfig;
  AuthEmulatorConfig? _emulatorConfig;

  /// Whether the instance was used; never cleared. Set synchronously, before any `await`, by everything that sends
  /// a request ([_send], [_identityToolkit], [_secureToken]), by [signOut], [updateCurrentUser], [setStorage] and
  /// [setPersistence], and by [forApp]. Not by the constructor, [restore], a read of the storage, a session taken
  /// over from an observable storage or a listener of the streams. See [useAuthEmulator].
  bool _used = false;

  /// Counts the switches of [useAuthEmulator]. A [restore] records it when it starts and, when it changed, loads
  /// nothing and leaves [_restoreFailed] alone: the restore that the switch started says what the storage holds.
  int _emulatorSwitches = 0;

  /// Whether [restore] was ever called on this instance (running, finished or failed).
  bool _restoreCalled = false;

  /// The backend this instance talks to: [productionBackend], or the origin of its Auth emulator. A session
  /// ([_Session.backend]) is only ever loaded, refreshed and taken over by an instance of its own backend.
  String get _backend => _emulatorOrigin ?? productionBackend;

  /// The id of the Firebase app, sent as `X-Firebase-gmpid`; null sends none.
  final String? appId;

  /// The source of the reCAPTCHA Enterprise tokens of the requests that the project's reCAPTCHA
  /// configuration protects, and the client type they are made for; null sends none. See
  /// [initializeRecaptchaConfig].
  final RecaptchaEnterpriseVerification? recaptchaEnterprise;

  late final RecaptchaEnterprise _recaptcha = RecaptchaEnterprise(
    source: recaptchaEnterprise,
    fetch: _fetchRecaptchaConfig,
  );

  /// The language of the emails and SMS messages the backend sends (password reset, email verification, email
  /// link sign-in), as a BCP 47 tag such as `fr` or `pt-BR`; null lets the project's default apply. Sent as
  /// `X-Firebase-Locale` with every request of the Identity Toolkit API, like the JS SDK does. Set it, or call
  /// [setLanguageCode] or [useDeviceLanguage].
  String? languageCode;

  /// Sets [languageCode] (FlutterFire's `setLanguageCode`); null takes the language of the device, like
  /// [useDeviceLanguage] (FlutterFire does that on the web).
  Future<void> setLanguageCode(String? languageCode) => _named(() async {
    if (languageCode == null) {
      useDeviceLanguage();
    } else {
      this.languageCode = languageCode;
    }
  });

  /// Sets [languageCode] to the language of the device (the JS SDK's `useDeviceLanguage`): on the Dart VM the
  /// locale of the process (`Platform.localeName`, for example `en_US.UTF-8` becomes `en-US`; the POSIX locale `C`
  /// gives null), in a browser the first of `navigator.languages`.
  void useDeviceLanguage() => languageCode = deviceLanguage();

  /// The tenant to sign in to (Identity Platform multi-tenancy), or null for the users of the project itself
  /// (FlutterFire's and the JS SDK's `tenantId`).
  ///
  /// It is sent with the sign-ins, the action code requests (password reset, email verification, email link) and
  /// the other requests the JS SDK sends it with. A sign-in (or [updateCurrentUser]) whose user belongs to another
  /// tenant than this one throws a [FirebaseAuthException] with the code `tenant-id-mismatch`. Changing it does not
  /// sign the current user out.
  String? tenantId;

  final AppCheckTokenProvider? _appCheck;

  /// The value of `X-Client-Version`, in the format of the JS SDK (`Chrome/JsCore/<version>/FirebaseCore-web`):
  /// platform, implementation, version of the package, framework.
  static const String clientVersion = 'Dart/DartCore/0.8.0/FirebaseCore-dart';

  /// `http://host:port` (or `https://...`) of the Auth emulator; null for the real service.
  String? get _emulatorOrigin {
    final AuthEmulatorConfig? config = emulatorConfig;
    return config == null ? null : _originOf(config);
  }

  static String _originOf(AuthEmulatorConfig config) {
    final int? port = config.port;
    return '${config.protocol}://${config.host}${port == null ? '' : ':$port'}';
  }

  static final RegExp _scheme = RegExp(
    r'^([a-z][a-z0-9+.-]*)://',
    caseSensitive: false,
  );

  /// A host without a port: a bracketed text, or a text without `:`, `[` and `]`.
  static final RegExp _withoutPort = RegExp(r'^(\[[^\]]*\]|[^:\[\]]*)$');

  /// Checks [value], the `host:port` (or `http://host[:port]`, `https://host[:port]`, each with an optional final
  /// `/`) of an Auth emulator, and returns it parsed.
  ///
  /// The host and the port are read by `EmulatorHost.parse` of `_firebase_transport_dart` only (the one emulator
  /// host rule), and the result holds what it returned, never a part of [value]. No error repeats [value], which
  /// may hold a password.
  static AuthEmulatorConfig _emulatorConfigOf(
    String value,
    AuthEmulatorOptions options,
  ) {
    String rest = value.trim();
    String? scheme;
    final RegExpMatch? match = _scheme.firstMatch(rest);
    if (match != null) {
      scheme = match.group(1)!.toLowerCase();
      if (scheme != 'http' && scheme != 'https') {
        throw ArgumentError(
          'The scheme must be http or https (invalid-emulator-scheme in the JS SDK)',
          'emulatorHost',
        );
      }
      rest = rest.substring(match.end);
    }
    if (rest.endsWith('/')) {
      rest = rest.substring(0, rest.length - 1);
    }
    // Only a URL may leave the port out: it is then the default of its scheme.
    final bool defaultPort = scheme != null && _withoutPort.hasMatch(rest);
    final EmulatorHost emulator;
    try {
      emulator = EmulatorHost.parse(
        defaultPort ? '$rest:${scheme == 'https' ? 443 : 80}' : rest,
      );
    } on ArgumentError catch (e) {
      // The message of the rule that failed; it holds no part of the value.
      throw ArgumentError(e.message, 'emulatorHost');
    }
    final String authority = emulator.authority;
    final AuthEmulatorConfig config = AuthEmulatorConfig(
      protocol: scheme ?? emulator.httpScheme,
      host: authority.substring(0, authority.lastIndexOf(':')),
      port: defaultPort ? null : emulator.port,
      options: options,
    );
    if (!emulator.isLoopback && !options.disableWarnings) {
      Log.w(
        'FirebaseAuth',
        'WARNING: You are using the Auth Emulator at ${_originOf(config)}, which is intended for local testing '
            'only. Do not use with production credentials.',
      );
    }
    return config;
  }

  /// The storage in use: one of [_storageFor] until [setStorage] picks another.
  late AuthStorage _storage;
  final String _storageKey;

  /// The storages of [AuthPersistence.local] and [AuthPersistence.session] (null: [_noneStorage]).
  final AuthStorage _localStorage;
  final AuthStorage? _sessionStorage;

  /// The storage of [AuthPersistence.none]: memory of this instance only.
  final InMemoryAuthStorage _noneStorage = InMemoryAuthStorage();

  /// The delete from [_localStorage] that an instance started on [AuthPersistence.none] makes; [restore] waits for
  /// it. Null when there is none.
  Future<void>? _clearingLocal;

  AuthStorage _storageFor(AuthPersistence persistence) => switch (persistence) {
    AuthPersistence.local => _localStorage,
    AuthPersistence.session => _sessionStorage ?? _noneStorage,
    AuthPersistence.none => _noneStorage,
  };

  /// See the constructor; null: the instance is current until [dispose].
  final bool Function()? _isCurrent;
  static const bool _isWeb = bool.fromEnvironment('dart.library.js_interop');

  /// The headers that let an API key limited to an app work; see the constructor.
  final Map<String, String> _apiKeyHeaders;

  final http.Client _http;
  final bool _ownsHttp;
  final Duration _requestTimeout;
  final DateTime Function() _clock;
  final Timer Function(Duration delay, void Function() callback) _createTimer;

  late final StreamController<AuthTokenChange> _tokenChanges;
  final StreamController<User?> _userChanges =
      StreamController<User?>.broadcast();

  // Synchronous, so that the stream of authStateChanges() and idTokenChanges() knows at once that a change replaces
  // the current user it still has to emit; those streams deliver asynchronously.
  final StreamController<User?> _authStateChanges =
      StreamController<User?>.broadcast(sync: true);
  final StreamController<User?> _idTokenChanges =
      StreamController<User?>.broadcast(sync: true);

  /// The uid authStateChanges() last emitted (the JS SDK's `lastNotifiedUid`); an instance starts signed out.
  String? _lastNotifiedUid;

  /// The events that are handed over and not delivered yet, of all four streams, in the order of the steps that
  /// made them. See [_announce].
  final Queue<void Function()> _announcements = Queue<void Function()>();

  /// Whether [_announce] is delivering: the code that runs is a listener of this instance.
  bool _delivering = false;

  /// Whether the closing of the streams was handed over ([_close]): nothing is queued behind it.
  bool _streamsClosing = false;

  /// Completes when the streams have closed.
  final Completer<void> _streamsClosed = Completer<void>();

  /// The storage calls that were asked for while [_delivering], in that order. See [_atIdle].
  final Queue<void Function()> _idleCalls = Queue<void Function()>();

  /// The session whose events have all been delivered: [_session], except inside [_announce]. Read by the check
  /// of [_storageEntry] only.
  _Session? _announced;

  /// The one way to the listeners: every `add` and every `close` of the four stream controllers is an item of
  /// one queue, delivered first in, first out.
  ///
  /// * Not delivering: [events] are delivered at once, synchronously, and after them whatever the listeners
  ///   handed over meanwhile, in order. The queue is empty again before this returns, and the storage calls that
  ///   waited ([_atIdle]) are entered.
  /// * Delivering (the call comes from a listener of this instance): [events] are appended and this returns. They
  ///   are delivered when the outer delivery reaches them, in the same synchronous run. So a listener that
  ///   calls [dispose] or [useAuthEmulator] gets no `Bad state: Cannot fire new event`, and no event is lost.
  ///
  /// [last]: the closing of the streams. Whatever is handed over afterwards is dropped.
  ///
  /// The delivery never waits for a listener: the controllers are synchronous (or deliver later themselves), and
  /// what a listener throws goes to its zone.
  ///
  /// Only the listeners of [onTokenChanged] run inside the delivery. [authStateChanges], [idTokenChanges] and
  /// [userChanges] deliver asynchronously, so one of their listeners runs when the whole step, token event
  /// included, was delivered: it cannot change the session between the user event and the token event of a step
  /// and let a later listener see a user whose token event is still queued. That would stop holding if those
  /// streams became synchronous (the order is pinned in `session_announce_test.dart`).
  void _announce(List<void Function()> events, {bool last = false}) {
    if (_streamsClosing) {
      return;
    }
    _announcements.addAll(events);
    if (last) {
      _streamsClosing = true;
    }
    if (_delivering) {
      return;
    }
    _delivering = true;
    try {
      while (_announcements.isNotEmpty) {
        _guarded(_announcements.removeFirst());
      }
    } finally {
      // Idle again, in the step that made the queue empty: the storage calls that waited are entered here, in the
      // order they were asked for, before any other code runs.
      _delivering = false;
      while (!_delivering && _idleCalls.isNotEmpty) {
        _guarded(_idleCalls.removeFirst());
      }
    }
  }

  /// Runs [item] of [_announce]; what it throws goes to the zone, so that the items behind it still run.
  static void _guarded(void Function() item) {
    try {
      item();
    } on Object catch (error, stackTrace) {
      Zone.current.handleUncaughtError(error, stackTrace);
    }
  }

  static void _add<T>(StreamController<T> controller, T event) {
    if (!controller.isClosed) {
      controller.add(event);
    }
  }

  /// The only way into the storage: every read, write and delete of this instance goes through here (and so the
  /// read a [restore] starts with). [enter] runs when no event is waiting to be delivered:
  ///
  /// * at once, in the same synchronous run and without an `await`, when [_announce] is not delivering;
  /// * else when the queue has drained, in the order the calls were asked for. A storage call never runs while
  ///   an event of any stream is still undelivered ([_storageEntry] checks it).
  ///
  /// So the storage calls enter the lane of the key in the order of the [_show] calls, also when a listener
  /// called back into this instance. A step that had to wait checks at its turn that its session is still the
  /// shown one (see [_write]).
  Future<T> _atIdle<T>(Future<T> Function() enter) {
    if (!_delivering) {
      return enter();
    }
    final Completer<T> entered = Completer<T>();
    // In the zone of the caller, not of whoever drains the queue: else an error of the storage would not cross
    // back into an error zone the call was made in, and the call would never complete.
    final Zone zone = Zone.current;
    _idleCalls.add(
      () => entered.complete(zone.run(() => Future<T>.sync(enter))),
    );
    return entered.future;
  }

  /// The entry of this instance to a `read` or a `write` of a storage. In debug mode it checks the order of
  /// [_show]: no event is waiting, and the session in memory is the one the listeners were last told about. A
  /// violation is reported to the zone as an uncaught error (not thrown: the callers treat what a storage call
  /// throws as an error of the storage, and some of them drop it).
  bool _storageEntry(String call) {
    assert(() {
      if (_delivering ||
          _announcements.isNotEmpty ||
          !identical(_announced, _session)) {
        Zone.current.handleUncaughtError(
          StateError(
            'FirebaseAuth entered the storage ($call) before the events of the session it shows were delivered '
            '(delivering: $_delivering, queued: ${_announcements.length}). This is a bug of '
            'firebase_auth_providers_dart.',
          ),
          StackTrace.current,
        );
      }
      return true;
    }());
    return true;
  }

  FutureOr<String?> _readFrom(AuthStorage storage) {
    _storageEntry('read');
    return storage.read(_storageKey);
  }

  FutureOr<void> _writeTo(AuthStorage storage, String? value) {
    _storageEntry(value == null ? 'delete' : 'write');
    return storage.write(_storageKey, value);
  }

  /// The one place that changes the session this instance shows ([currentUser], [uid], [getAccessToken]): the
  /// only assignment of [_session]. It hands the events of the change to [_announce] before it returns, with no
  /// `await` and no storage call in between, so the listeners hear of every state in the step it appears, before
  /// the storage is entered and before any code that is not a listener of this instance runs.
  ///
  /// The events, in this order: [userChanges] when [user]; [onTokenChanged] with [token] and [idTokenChanges]
  /// when [token] is given; [authStateChanges] when [authState] and the uid differs from the one it last emitted
  /// (`notifyAuthListeners` of the JS SDK). [token] is empty exactly when [next] is null: a signed-in session
  /// without an ID token is announced with [tokenChangedPlaceholder].
  ///
  /// A caller that goes on to the storage checks first that [next] is still the session: a listener may have
  /// called [dispose] or [useAuthEmulator]. On a disposed instance (or one that is no longer current) this
  /// changes nothing and emits nothing; returns whether [next] was shown.
  bool _show(
    _Session? next, {
    bool user = false,
    String? token,
    bool authState = false,
  }) {
    assert(
      token == null || token.isEmpty == (next == null),
      'An empty token is the event of a sign-out, and of nothing else.',
    );
    if (_closed) {
      return false;
    }
    _session = next;
    final User? shown = next?.user;
    if (next != null) {
      _sessionOfUser[next.user] = (apiKey, next);
    }
    final bool notify = authState && shown?.uid != _lastNotifiedUid;
    if (notify) {
      _lastNotifiedUid = shown?.uid;
    }
    _announce(<void Function()>[
      if (user) () => _add(_userChanges, shown),
      if (token != null) ...<void Function()>[
        () => _add(_tokenChanges, AuthTokenChange(token)),
        () => _add(_idTokenChanges, shown),
      ],
      if (notify) () => _add(_authStateChanges, shown),
      () {
        _announced = next;
      },
    ]);
    return true;
  }

  /// The one place that marks the instance disposed (the only assignment of [_disposed]), which makes
  /// [currentUser], [uid] and [refreshToken] answer null. It hands the sign-out event (when a user was signed in)
  /// and the closing of the streams to [_announce] before it returns: a listener that calls [dispose] inside an
  /// event gets the events queued before, then the sign-out, then the end of the streams.
  ///
  /// [later]: for an instance found to be no longer current ([_closed]). That is found inside a getter, so the
  /// hand-over comes in a microtask; until then the instance answers null and gives no token.
  void _close({bool later = false}) {
    final bool signedIn = _session != null;
    _disposed = true;
    _followRetry?.cancel();
    _followRetry = null;
    void handOver() => _announce(<void Function()>[
      // The listeners read uid in the event: it is null already.
      if (signedIn) () => _add(_tokenChanges, const AuthTokenChange('')),
      () => _streamsClosed.complete(
        Future.wait<void>(<Future<void>>[
          _tokenChanges.close(),
          _userChanges.close(),
          _authStateChanges.close(),
          _idTokenChanges.close(),
        ]).then<void>((_) {}),
      ),
    ], last: true);
    if (later) {
      scheduleMicrotask(() {
        handOver();
        (_disposal ??= _finishDispose()).ignore();
      });
    } else {
      handOver();
    }
  }

  /// The [restore] in progress.
  Future<void>? _restoring;

  /// The changes other tabs make to the session in an [ObservableAuthStorage].
  StreamSubscription<void>? _storageChanges;

  /// The reading of a session another tab stored, while it runs.
  Future<void>? _following;

  /// Whether another change was reported while [_following] ran.
  bool _followAgain = false;

  /// Completes when the writes of the session that this instance has started have finished
  /// (successfully or not); null when none is pending.
  Future<void>? _pendingWrite;

  /// The deletes of the session that failed, by stored item (see [_itemOf]): the storage and the uid of the
  /// session that was to be deleted. [signOut], [restore] and [setStorage] try them again; a successful write to
  /// the item drops its entry, and so does a change of another tab that left the storage in use without the
  /// session ([_adoptStoredSession]).
  final Map<Object, (AuthStorage, String?)> _owedDeletes =
      LinkedHashMap<Object, (AuthStorage, String?)>(
        equals: _sameItem,
        hashCode: _itemHash,
      );

  /// One item is one storage object (not one that is equal to it), or one file id: the same for
  /// [_owedDeletes], [_failedWrites], [_ownOn] and the lane.
  static bool _sameItem(Object a, Object b) =>
      a is String ? a == b : identical(a, b);

  static int _itemHash(Object item) =>
      item is String ? item.hashCode : identityHashCode(item);

  /// Whether [_storage] has reported a change of another tab since a delete of this instance last failed. Only
  /// then does a read that shows an empty storage settle an owed delete ([_adoptStoredSession]): a storage that
  /// keeps the sessions in memory once a write failed (the `FallbackStorage` of `firebase_auth_dart_platform`)
  /// answers a read with "nothing" after a delete the storage behind it refused, and reports no changes from then
  /// on. A change it reported before may still be waiting for its read at that moment.
  bool _changedSinceFailedDelete = false;

  MultiFactorApi get _multiFactor => MultiFactorApi.json(
    MultiFactorTransport(
      postJson: (String method, Map<String, Object?> body) =>
          _send(_identityToolkit(method, version: 'v2'), json: body),
    ),
  );

  /// The password policies fetched by [validatePassword], by tenant (null for the project).
  final Map<String?, PasswordPolicy> _passwordPolicies =
      <String?, PasswordPolicy>{};

  final List<_BeforeStateCallback> _beforeStateCallbacks =
      <_BeforeStateCallback>[];

  /// The session behind each user this class handed out (for [updateCurrentUser]), with the API key of its
  /// instance. Weak: it does not keep a user alive.
  static final Expando<(String, _Session)> _sessionOfUser =
      Expando<(String, _Session)>('FirebaseAuth session');

  _Session? _session;
  Future<String?>? _refreshing;
  Timer? _refreshTimer;
  int _refreshFailures = 0;

  /// Whether the stored session differs from the one in memory (or from none, after a sign-out) because its write
  /// failed.
  bool _unsaved = false;

  /// Whether the current session came from a sign-in or [updateCurrentUser] and no write of it has succeeded
  /// yet: the storage may still hold the session it replaces, so an update of it is written without a look at
  /// what is stored (see [_setSession]; looked at when the write has its turn in the lane, see [_write]).
  /// Cleared when a write of a session of the current sign-in succeeds (also one that a refresh or a reload
  /// has replaced in memory since), when a read finds exactly this session in the storage, when a stored
  /// session is applied, and by a sign-out.
  bool _installUnsaved = false;

  /// The retry of a read of [_followStoredSession] that failed.
  Timer? _followRetry;
  Duration _followRetryDelay = _firstFollowRetry;
  bool _followReadFailed = false;
  static const Duration _firstFollowRetry = Duration(milliseconds: 250);
  static const Duration _lastFollowRetry = Duration(seconds: 30);
  bool _disposed = false;

  /// Whether the read of the last [restore] failed: a session may be stored that this instance does not know of, so
  /// a [signOut] with nobody signed in deletes it.
  bool _restoreFailed = false;

  /// Whether this instance has read the storage in use or written to it since it came into use: a [restore]
  /// that read it, a session or a delete written there. While false, the instance has never looked at it, and a
  /// move away with nobody signed in looks first (see [_setStorage]).
  bool _storageSeen = false;

  /// Counts the sessions: it changes when a session is installed for a sign-in, [updateCurrentUser] or [restore],
  /// and when the session is cleared. An operation of the signed-in user (a token refresh, an update, a link)
  /// records it when it starts and drops its result when it changed, so that a result of the previous session is
  /// never written into the next one or its storage.
  int _generation = 0;

  /// Counts the sign-ins, [updateCurrentUser] and [signOut] calls, so that when they overlap the later one wins and
  /// the earlier one throws `cancelled`. A sign-in that fails does not affect the operations of the signed-in user.
  int _signInAttempt = 0;

  /// The signed-in user, or null. After [restore] it is the user of the stored session, as it was when it was
  /// stored; [reload] reads it from the backend again. Null after [dispose].
  ///
  /// It changes together with [uid]: see there.
  User? get currentUser => _closed ? null : _session?.user;

  /// The id of the signed-in user, or null. Null after [dispose].
  ///
  /// It changes in the same step in which [onTokenChanged] announces the change, before the session is written
  /// to the storage or deleted from it and before the call that caused the change completes. Code that is not
  /// a listener of this instance never reads a user here whose event has not been delivered. Only a listener
  /// that runs after another listener called back into this instance ([dispose], [useAuthEmulator]) reads a
  /// state whose event is still queued.
  @override
  String? get uid => _closed ? null : _session?.user.uid;

  /// The refresh token of the signed-in user's session, or null when signed out. It changes when the server
  /// rotates it, and outlives the ID tokens it mints: treat it as a credential and never log it. Unlike the JS SDK,
  /// it is not a field of [User], so a user that is printed or serialized never carries it.
  ///
  /// Null after [dispose].
  String? get refreshToken => _closed ? null : _session?.refreshToken;

  /// Emits the user after every sign-in and sign-out (null when signed out), and after a change of the data of the
  /// signed-in user ([updateProfile], [updateEmail], [reload], ...). It does not emit the current user when it is
  /// listened to: read [currentUser] for that.
  ///
  /// A broadcast stream that does not replay: a listener hears only the changes after it listened, and several
  /// listeners are allowed. Events are delivered asynchronously.
  Stream<User?> userChanges() => _userChanges.stream;

  /// Emits after a sign-in, after every refresh of the ID token, after [restore] loaded a session, and an empty
  /// token after a sign-out. An empty token means that nobody is signed in, and nothing else.
  ///
  /// **An event's token is a signal, not the token to send.** It is the new ID token when this instance has
  /// one, and [tokenChangedPlaceholder] when a user is signed in whose ID token it does not have yet: after
  /// [restore], after [updateCurrentUser] with a restored user, and when another tab signed in another user. For
  /// the token call [getAccessToken]; for the user read [uid].
  ///
  /// Every change of [uid] and of the ID token is announced here in the step it happens: before the session is
  /// written to the storage or deleted from it, before the future of the call that caused it completes (a
  /// sign-in is announced also when its call then throws `session-not-saved` or `cancelled`), and before any
  /// code runs that is not a listener of this instance. So outside a listener, [uid], [currentUser] and
  /// [getAccessToken] answer for exactly what the last event announced.
  ///
  /// A broadcast stream that does not replay. Unlike the other streams of this class it is synchronous: a listener
  /// runs before the call that caused the change returns. A listener may call back into this instance
  /// ([dispose], [useAuthEmulator], [signOut], [updateCurrentUser], [getAccessToken], a sign-in): the events of
  /// what it does are queued and delivered after the event it is in, in order, to every listener, and the
  /// storage is entered only when all of them are delivered. A later listener of the same event then already
  /// reads the newer state from [uid]; its event is next. A listener that changes the session on every event
  /// loops.
  @override
  Stream<AuthTokenChange> get onTokenChanged => _tokenChanges.stream;

  /// The token of an [onTokenChanged] event for a signed-in user whose ID token this instance does not have yet
  /// (see there). It is not a token and not shaped like one: never send it. An event never carries an empty
  /// token for a signed-in user.
  static const String tokenChangedPlaceholder = 'firebase-auth:token-changed';

  /// Emits the current user (null when signed out) when it is listened to, once a [restore] in progress has
  /// finished, and then the user after every sign-in of another user and after a sign-out (FlutterFire's
  /// `authStateChanges()`, the JS SDK's `onAuthStateChanged`). A sign-in of the user who is already signed in, a
  /// token refresh or a change of the user's data does not emit: see [idTokenChanges] and [userChanges].
  ///
  /// The stream allows any number of listeners, at the same time or one after another, and each listener gets its
  /// own replay: it starts with the current user, then continues with the changes after it listened. It is not a
  /// broadcast stream ([Stream.isBroadcast] is false). Events are delivered asynchronously.
  ///
  /// ```dart
  /// auth.authStateChanges().listen((User? user) {
  ///   print(user == null ? 'signed out' : 'signed in as ${user.uid}');
  /// });
  /// ```
  Stream<User?> authStateChanges() =>
      _startingWithCurrentUser(_authStateChanges.stream);

  /// Like [authStateChanges], and also after every new ID token of the signed-in user: a token refresh, a
  /// password change, a link (FlutterFire's `idTokenChanges()`, the JS SDK's `onIdTokenChanged`).
  ///
  /// Like [authStateChanges], it allows any number of listeners, and each listener starts with the current user, then
  /// the changes after it listened. Events are delivered asynchronously.
  Stream<User?> idTokenChanges() =>
      _startingWithCurrentUser(_idTokenChanges.stream);

  /// Completes when the initial state is known (the JS SDK's `authStateReady`): when the [restore] in progress has
  /// finished (with its error, if it failed), or at once when none is in progress. [forApp] has restored the session
  /// before it returns.
  Future<void> authStateReady() => _restoring ?? Future<void>.value();

  /// Registers [callback] to run before the signed-in user changes (the JS SDK's `beforeAuthStateChanged`): before
  /// a sign-in completes (with the new user), before [signOut] (with null), and before [updateCurrentUser]. It may
  /// be asynchronous; the change waits for it. When it throws, the change does not happen: the operation throws a
  /// [FirebaseAuthException] with the code `login-blocked`, and the [onAbort] of the callbacks that ran before it
  /// are called, in reverse order. A session that ends on the backend (the user is signed out after a refused token
  /// refresh) does not run the callbacks. Returns a function that removes the callback.
  ///
  /// ```dart
  /// final void Function() remove = auth.beforeAuthStateChanged((User? user) {
  ///   if (user != null && !user.emailVerified && !user.isAnonymous) {
  ///     throw StateError('verify your email address first');
  ///   }
  /// });
  /// ```
  void Function() beforeAuthStateChanged(
    FutureOr<void> Function(User? user) callback, {
    void Function()? onAbort,
  }) {
    final _BeforeStateCallback entry = _BeforeStateCallback(callback, onAbort);
    _beforeStateCallbacks.add(entry);
    return () => _beforeStateCallbacks.remove(entry);
  }

  /// Makes [user] the signed-in user of this instance (the JS SDK's `updateCurrentUser`), or signs out for null.
  /// [user] must come from a [FirebaseAuth] with the same API key (its [currentUser], or the result of one of
  /// its sign-ins): this instance continues that session with its own copy of the tokens, and stores it.
  ///
  /// Runs the [beforeAuthStateChanged] callbacks. Throws a [FirebaseAuthException] with the code
  /// `invalid-user-token` for a user of another API key or one this package did not hand out, and
  /// `tenant-id-mismatch` when the tenant of the user is not [tenantId].
  ///
  /// The listeners are told before the session is stored. A user whose session has no ID token yet (one from
  /// [restore]) is announced on [onTokenChanged] with [tokenChangedPlaceholder]; the token comes with the first
  /// refresh. When the storage fails to write the session, the user is signed in all the same and this throws
  /// a [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<void> updateCurrentUser(User? user) => _named(() async {
    _used = true;
    _checkNotDisposed();
    if (user == null) {
      await signOut();
      return;
    }
    final (String, _Session)? source =
        _sessionOfUser[user] ??
        (user is UserCredential ? _sessionOfUser[user.user!] : null);
    if (source == null || source.$1 != apiKey) {
      throw const FirebaseAuthException(
        code: 'invalid-user-token',
        message:
            "This user's credential isn't valid for this project: it does not come from a FirebaseAuth "
            'with the same API key.',
      );
    }
    final _Session session = source.$2;
    // The backend of the session itself: the users of every instance are in one table, and the instance that
    // handed this one out may talk to another backend than this one.
    if (session.backend != _backend) {
      throw const FirebaseAuthException(
        code: 'invalid-user-token',
        message:
            "This user's credential isn't valid for this instance: it was issued by another backend (the real "
            'service, or another Auth emulator).',
      );
    }
    if (identical(session.user, _session?.user)) {
      return;
    }
    _checkTenant(session.user);
    final int attempt = ++_signInAttempt;
    await _runBeforeStateCallbacks(session.user);
    _checkNotDisposed();
    if (attempt != _signInAttempt) {
      throw _overtaken;
    }
    final int generation = await _installSession(session);
    // Disposed, or no longer current, while the session was stored: its write was dropped.
    _checkNotDisposed();
    if (generation != _generation) {
      throw _overtaken;
    }
    await _letListenersReact();
  });

  /// Loads the session that an earlier instance stored. The ID token is fetched when it is first needed.
  ///
  /// Does nothing when a user is already signed in or nothing is stored; a stored value that this class did not
  /// write is ignored. Sessions stored by 0.1 and 0.2 are read too; their user has empty [User.providerData]
  /// and [User.metadata] until [reload]. It does not check the session with the backend: a session that ended there signs the user
  /// out at the first token refresh. [userChanges] does not emit for a restored user; [onTokenChanged] (with
  /// [tokenChangedPlaceholder]: the ID token is not there yet), [idTokenChanges] and [authStateChanges] do, in
  /// that order and before the future of this call completes. Throws whatever the `read` of the storage throws.
  ///
  /// Calling it while a user is signed in is not a way to pick up a change another tab made: the storage is read,
  /// and what is read is not adopted. The changes of other tabs arrive by themselves where the storage reports them
  /// (an [ObservableAuthStorage]); one that arrives at the very moment of such a call can be missed, until the next
  /// change or a reload.
  ///
  /// A stored session carries the backend that issued it: the real service, or the origin of an Auth emulator
  /// (stored format version 3; a session stored before has none and is one of the real service). Only a session
  /// of the backend this instance talks to is loaded. Any other is ignored like a value this class did not write:
  /// nobody is signed in, no request is made, and the value stays in the storage until a sign-in on this instance
  /// writes over it, or deletes it when its own write fails (the real service and the emulators share the one
  /// stored value of a key). So the refresh
  /// token of the real service never goes to an emulator host, nor the reverse. A version 3 value without a
  /// `backend`, or a value of a newer version, is ignored the same way.
  ///
  /// Such a value is deleted by this instance in two cases only, both on purpose (if in doubt, delete):
  /// [AuthPersistence.none], given to the constructor or to [setPersistence], empties the local storage whatever
  /// it holds; and a storage this instance could not read is emptied: by a [signOut], [setStorage] or
  /// [setPersistence] after a restore whose read failed, and by a move without a restore whose look at the
  /// storage it leaves fails (so does a move that overtakes the read of a change another tab made there).
  /// A move ([setStorage], [setPersistence]) with nobody signed in otherwise deletes no such value: it writes
  /// nothing to the storage it moves to, and from the storage it moves away from it deletes at most a session of
  /// its own backend (see [setStorage]).
  ///
  /// A sign-in that completes while the storage is read wins: the session read is not loaded. A sign-in that fails
  /// meanwhile does not stop the restore. A [signOut] waits for the restore, then signs its user out; after a
  /// restore whose read failed, it deletes the stored session (it cannot tell whether one is there). A delete that a
  /// failed [signOut] owes is tried first, and its error thrown; nothing is loaded then. A [signOut] issued while
  /// the storage is read (a `restore()` called right after it, not awaited) wins as well: the session read is not
  /// loaded, and the delete of that [signOut] goes ahead.
  Future<void> restore() {
    _restoreCalled = true;
    final Future<void> restoring = _restore();
    _restoring = restoring;
    return _named(
      () => restoring.whenComplete(() {
        if (identical(_restoring, restoring)) {
          _restoring = null;
        }
      }),
    );
  }

  Future<void> _restore() async {
    // A switch to the emulator ([useAuthEmulator]) while this runs has started a restore of its own.
    final int switches = _emulatorSwitches;
    // A sign-in that completes while the storage is read wins: the read session is dropped (_session is set then).
    // One that fails does not drop it, and a signOut waits for the restore.
    //
    // A sign-out that failed to delete the stored session: delete it, never load it. Only awaited when one is owed,
    // so that the read below starts in the same microtask as restore(), as before.
    final Future<void>? clearing = _clearingLocal;
    if (clearing != null) {
      _clearingLocal = null;
      await clearing;
    }
    if (_owedDeletes.isNotEmpty) {
      await _retryOwedDeletes();
    }
    if (_closed) {
      return;
    }
    // Read also when a user is signed in: a storage that cannot be read throws here, as before.
    final AuthStorage storage = _storage;
    final int generation = _generation;
    final String? stored;
    try {
      stored = await _read(storage, generation: generation);
    } on Object {
      if (switches == _emulatorSwitches) {
        _restoreFailed = true;
      }
      rethrow;
    }
    if (switches != _emulatorSwitches) {
      // Overtaken by a switch: nothing is loaded, and [_restoreFailed] is that of the restore the switch started
      // (a late success here does not clear what that one has set).
      return;
    }
    _restoreFailed = false;
    if (identical(storage, _storage)) {
      _storageSeen = true;
    }
    if (stored == null ||
        _session != null ||
        _closed ||
        !identical(storage, _storage) ||
        // A sign-out issued while the storage was read: what was read is the session it deletes (see [_read]).
        generation != _generation) {
      return;
    }
    // Any version of the stored format: a session stored by 0.2 has no provider data, metadata, phone number or
    // tenant until the first reload.
    final ({User user, String refreshToken, String backend})? decoded =
        decodeSession(stored);
    // The backend of this instance as it is now, after the read, never one recorded before it.
    if (decoded == null || decoded.backend != _backend) {
      // Not something this class wrote, or the session of another backend (of the real service on an instance of
      // an emulator, or the reverse): start signed out. The value stays stored.
      return;
    }
    _generation++;
    // onTokenChanged (the session has no ID token yet: the placeholder), idTokenChanges() and authStateChanges()
    // tell listeners that came before; userChanges() does not emit.
    await _setSession(
      _Session(
        decoded.user,
        decoded.refreshToken,
        null,
        null,
        backend: decoded.backend,
      ),
      persist: false,
      token: tokenChangedPlaceholder,
      authState: true,
    );
  }

  /// Keeps the session in [storage] from now on, and moves the current one there (`setPersistence` of the JS
  /// SDK): it is written to [storage] first, then deleted from the storage used until now.
  ///
  /// With nobody signed in there is nothing to move. Nothing is written to [storage]: what it holds stays there
  /// (it is not loaded either; only [restore] loads). In the storage used until now, a value this class did not
  /// write, or the session of another backend (see [restore]), stays as well. A session of this instance's own
  /// backend stays there too once this instance has read that storage or written to it (a [restore], a sign-in,
  /// a sign-out): then it was stored since, by somebody else. When this instance has never looked at that storage
  /// (made with the constructor, no [restore]; or moved there with nobody signed in), the move looks: a session
  /// of its own backend that an earlier run left there is deleted, unless another instance in this process is
  /// known to keep it there, and a storage that cannot be read then is emptied. The storage used until now is
  /// emptied whatever it holds when this instance does not know what it holds (after a [restore] that could not
  /// read it, or while a change another tab made there, reported by an [ObservableAuthStorage], has not been read
  /// yet), and when this instance owes a delete there or may have left a session there (a write that failed).
  ///
  /// Waits for a [restore] in progress, so that the restored session moves too. A session that changes during the
  /// move (a token refresh, a sign-in) is written to [storage] again before the switch.
  ///
  /// Directly before the switch, a storage that other tabs share ([ObservableAuthStorage]) is read once more: when
  /// another tab has signed out or signed in another user there meanwhile, that state is taken over and moved
  /// instead (after a sign-out elsewhere, nobody is signed in and [storage] is emptied again). A storage that
  /// cannot be read then does not stop the move. That read is one of the ordered calls of the storage key (below):
  /// while it is under way, the sign-ins and sign-outs of the key wait for it.
  ///
  /// The moves of one instance ([setStorage], [setPersistence]) run one after the other, in the order they were
  /// called: each starts from the storage the one before ended on. One that fails does not stop those behind it.
  /// A [signOut] waits for the moves under way.
  ///
  /// Throws whatever the `write` of either storage throws. When writing to [storage] fails, the storage in use
  /// does not change. A write that throws may have landed all the same, so [storage] is then read, and emptied
  /// when it holds the session of the user being moved (also one that another instance or tab stored there for
  /// the same user) or cannot be read; the session of another user is left alone. Only when that delete is
  /// refused too is it owed. When
  /// deleting from the old storage fails, [storage] is in use and the old storage may still hold the session: the
  /// delete is owed, and the next [signOut], [restore] or [setStorage] (also with the storage in use) tries it again.
  /// Deletes owed from earlier calls are tried again at the end.
  ///
  /// The calls of all instances on one storage key run one after the other, in the order they were issued (see
  /// [FirebaseAuth.dispose]), so a sign-in during the move is stored in the old storage before the old storage is
  /// emptied, then moved. Throws a [FirebaseAuthDisposedError], and writes nothing more, when the instance is
  /// disposed during the move: the session may then be in both storages, or in the old one only.
  ///
  /// ```dart
  /// // "Remember me" unticked: keep the session for this run only.
  /// await auth.setStorage(InMemoryAuthStorage());
  /// ```
  Future<void> setStorage(AuthStorage storage) {
    // In the call, also when the move has to wait for an earlier one.
    _used = true;
    return _afterEarlierMoves(() => _setStorage(storage));
  }

  /// The moves of this instance ([setStorage], [setPersistence]) run one after the other, in the order they were
  /// called: a move that starts while another is under way would leave from the storage that one is leaving too,
  /// and never delete the session from the storage it moved to.
  ///
  /// With no move under way, [move] starts at once, in the call (what it issues first is issued before a
  /// [dispose] that follows the call). One that had to wait issues nothing when the instance was disposed
  /// meanwhile: it throws the disposed error at its turn.
  Future<void> _afterEarlierMoves(Future<void> Function() move) {
    final Future<void>? earlier = _moving;
    // Apart from the future that is returned: a listener that ignores the error must not be on that one, or the
    // error of a move nobody awaits would count as handled and no longer reach the zone.
    final Completer<void> done = Completer<void>();
    // Before the move starts: a storage that calls a move of this instance from inside the first call of this
    // one (issued in the call) has to find this one under way.
    _moving = done.future;
    final Future<void> result =
        (earlier == null
                ? Future<void>.sync(move)
                : earlier.then<void>((_) {
                    _checkNotDisposed();
                    return move();
                  }))
            .whenComplete(() {
              if (identical(_moving, done.future)) {
                _moving = null;
              }
              done.complete();
            });
    return result;
  }

  /// Completes when the move in progress and those waiting behind it have ended, never with an error; null when
  /// there is none.
  Future<void>? _moving;

  /// The items (see [_itemOf]) on which a write of a session by this instance failed, until a write or a delete
  /// of the item succeeds, or [_unsaved] is cleared for the item without one (a delete the lane dropped, the
  /// stored session taken over, the switch of a move). Together with [_unsaved] it says "what this storage holds is older than what this
  /// instance holds in memory" (see [_read]). [_unsaved] alone does not: it is also set while a write is only
  /// waiting for its turn.
  final Set<Object> _failedWrites = LinkedHashSet<Object>(
    equals: _sameItem,
    hashCode: _itemHash,
  );

  /// The storage the last move wrote to, or null when that move ended with an error of the storage while the
  /// instance was open (the move has cleaned up after itself then, see [_setStorage]). After the switch it is the
  /// storage in use. It differs from it when [dispose] ended the move between its first write and the switch:
  /// the session may be in both storages then, and [_removeDeletedAccount] looks at both.
  AuthStorage? _moveTarget;

  /// Per item (see [_itemOf]): the users whose session, put there or taken from there by this instance, the item
  /// may still hold. The user of its last successful write there, of every write there that failed since (it may
  /// have landed), and of a session it took over from there (restore, another tab). Emptied by a successful
  /// delete. See the owner check of [_write].
  final Map<Object, Set<String>> _ownOn = LinkedHashMap<Object, Set<String>>(
    equals: _sameItem,
    hashCode: _itemHash,
  );

  ///
  /// [emptyPrevious]: the storage that is left is emptied whatever it holds (the move to
  /// [AuthPersistence.none] from the local storage, which fails closed).
  Future<void> _setStorage(
    AuthStorage storage, {
    bool emptyPrevious = false,
  }) async {
    _checkNotDisposed();
    // Its error reaches the caller of restore(); the move goes on with whatever session there is.
    await _waitForRestore();
    _checkNotDisposed();
    if (identical(storage, _storage)) {
      await _retryOwedDeletes();
      return;
    }
    final AuthStorage previous = _storage;
    _Session? moved;
    // The user whose session the pass before wrote to [storage].
    String? placed;
    // Whether this move has written to [storage] (a session, or the delete of one it had placed).
    bool written = false;
    _moveTarget = storage;
    do {
      // A restore() called behind the move (not awaited): the session it loads moves too. Only awaited when
      // one runs (an await is a step also without a future): with nobody to move, nothing below waits, so no
      // restore can start reading the storage that is left between this check and the switch.
      if (_restoring != null) {
        await _waitForRestore();
        _checkNotDisposed();
      }
      moved = _session;
      try {
        // A move of nobody is a delete: it removes the session this move placed in the pass before, and leaves
        // the session of another user of the same storage alone. With nobody to move and nothing placed, there
        // is nothing of this move in [storage], and nothing is written there: what it holds (the session of
        // another backend, a value this class did not write) stays. A delete this instance owes there is
        // tried again at the end.
        if (moved != null || placed != null) {
          written =
              await _write(
                storage,
                moved,
                owner: moved == null,
                ownerUid: placed,
              ) ||
              written;
        }
      } on Object {
        if (moved != null && !_closed) {
          // The write may have landed all the same, and the session of the pass before may still be in
          // [storage], which does not come into use: looked at, and deleted when it is one of the two. Only a
          // delete that fails then is owed. (A failed delete, the move of nobody, is owed by _write itself.)
          // Not after dispose: a disposed instance issues nothing more, and the target stays in [_moveTarget].
          try {
            await _deleteIfOf(storage, <String>{
              moved.user.uid,
              ?placed,
            }, unreadable: true);
          } on _LeftBehind catch (left) {
            _owedDeletes[_itemOf(storage)] = (
              storage,
              left.uid ?? placed ?? moved.user.uid,
            );
          }
        }
        if (!_closed) {
          _moveTarget = null;
        }
        rethrow;
      }
      placed = moved?.user.uid;
      _checkNotDisposed();
      if (moved != null && identical(moved, _session) && !_unsaved) {
        // The last look at the storage this instance leaves: once it is no longer in use, a read of it that is
        // still under way is dropped and its changes are no longer reported. A sign-out or another user stored
        // there by another tab is taken over here, as before an update; the loop then moves that state.
        await _replacedElsewhere(moved);
        _checkNotDisposed();
      }
    } while (!identical(moved, _session));
    // A change another tab made to the storage that is left, reported and not read yet: its read is dropped by
    // the switch, so what that storage holds now is not known to this instance.
    final bool unseen = _following != null;
    // Of the storage that is left: this instance never read it and never wrote to it.
    final bool neverSeen = !_storageSeen;
    _storage = storage;
    _storageSeen = written;
    // The session is stored now, also when an earlier write to the old storage had failed. A failed restore read
    // was of the old storage, not of this one.
    _unsaved = false;
    _installUnsaved = false;
    _failedWrites.remove(_itemOf(_storage));
    // Of the storage that is left: what it holds is not known to this instance.
    final bool unread = _restoreFailed;
    _restoreFailed = false;
    _followStorage();
    final Object left = _itemOf(previous);
    // With nobody moved, this instance has nothing of its own in the storage it leaves, and deletes nothing
    // there: what the storage holds is a value this class did not write, or the session of another backend (of
    // the real service, seen by an instance of an emulator), which stays for the instance it belongs to. Unless
    // this instance may have left something there all the same: a session it wrote or took from there
    // ([_ownOn]), a restore that could not read it, or a change of another tab it has not read (if in doubt,
    // delete). A delete it owes there is tried again just below.
    if (moved != null ||
        emptyPrevious ||
        unread ||
        unseen ||
        (_ownOn[left]?.isNotEmpty ?? false)) {
      await _write(previous, null, owner: true, ownerUid: moved?.user.uid);
    } else if (neverSeen) {
      // Never looked at by this instance (no restore, no write): it may hold a session of this backend that an
      // earlier run left, which a move away is there to delete. Looked at and deleted in one turn of the lane,
      // and only a session of this backend: the session of another backend and a value this class did not
      // write stay. A storage that cannot be read is emptied, as after a restore that could not read it.
      try {
        await _deleteIfOf(previous, null, unreadable: true);
      } on _LeftBehind catch (behind, stackTrace) {
        _owedDeletes[left] = (previous, behind.uid);
        _changedSinceFailedDelete = false;
        Error.throwWithStackTrace(behind.error, stackTrace);
      }
    }
    await _retryOwedDeletes();
  }

  /// Keeps the session from now on where [persistence] says (`setPersistence` of the JS SDK and of FlutterFire), and
  /// moves the current one there, as [setStorage] does with the storage it names:
  ///
  /// * [AuthPersistence.local]: the `storage` given to the constructor or to [forApp] (memory when none was).
  /// * [AuthPersistence.session]: their `sessionStorage`, or memory when none was given.
  /// * [AuthPersistence.none]: memory of this instance; nothing is written to disk. The session is deleted from the
  ///   storage used until now, and from the local storage too (fail closed: a session an earlier run left there
  ///   does not stay). The local storage is emptied whatever it holds, also with nobody signed in and also the
  ///   session of another backend (of the real service, on an instance of an Auth emulator); so does the
  ///   constructor with this persistence.
  ///
  /// Throws what [setStorage] throws, and what the `write` of the local storage throws for that delete; a failed
  /// delete is owed and tried again by the next [signOut], [restore] or [setStorage]. Throws no
  /// [FirebaseAuthException].
  ///
  /// ```dart
  /// // "Remember me" unticked: keep the session for this run only.
  /// await auth.setPersistence(AuthPersistence.none);
  /// ```
  Future<void> setPersistence(AuthPersistence persistence) {
    _used = true;
    return _afterEarlierMoves(() => _setPersistence(persistence));
  }

  Future<void> _setPersistence(AuthPersistence persistence) async {
    final AuthStorage target = _storageFor(persistence);
    if (persistence != AuthPersistence.none) {
      return _setStorage(target);
    }
    if (identical(_storage, _localStorage)) {
      // From the local storage, setStorage's move deletes the session there; also with nobody signed in (fail
      // closed, whatever the value and the backend it is of).
      return _setStorage(target, emptyPrevious: true);
    }
    // Issued first and whatever setStorage does (a failed delete from the old storage, a dispose during the move):
    // the lane of the key orders it, and a failure is owed. Not dropped when disposed (if in doubt, delete).
    final Future<bool> clearing = _write(_localStorage, null);
    try {
      await _setStorage(target);
    } on Object {
      // The error of the move wins; a failed delete of the local session is owed all the same.
      await clearing.then<void>((_) {}, onError: (Object _) {});
      rethrow;
    }
    await clearing;
  }

  /// Signs in a new anonymous user, a new account every time (`signInAnonymously`).
  ///
  /// Throws a [FirebaseAuthException] with the code `operation-not-allowed` (anonymous sign-in is not
  /// enabled for the project), `admin-restricted-operation`, `cancelled` (overtaken by another sign-in or a
  /// sign-out), ...
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInAnonymously() => _named(
    () => _signIn('accounts:signUp', <String, Object?>{
      'returnSecureToken': true,
    }),
  );

  /// Signs in with an email address and a password (`signInWithEmailAndPassword`).
  ///
  /// Throws a [FirebaseAuthException] with the code `wrong-password`, `user-not-found`,
  /// `invalid-credential` (projects with email enumeration protection), `invalid-email`, `user-disabled`,
  /// `operation-not-allowed` (email sign-in is not enabled), `too-many-requests`, `cancelled`, ...; and a
  /// [FirebaseAuthMultiFactorException] (`multi-factor-auth-required`) when the account has a second factor.
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) => _named(
    () => _recachePasswordPolicyOnFailure(
      _signIn(
        'accounts:signInWithPassword',
        <String, Object?>{
          'email': email,
          'password': password,
          'returnSecureToken': true,
        },
        recaptcha: RecaptchaAction.signInWithPassword,
      ),
    ),
  );

  /// Creates an account with an email address and a password and signs it in
  /// (`createUserWithEmailAndPassword`). The new user is not anonymous, and its email address is not verified:
  /// see [sendEmailVerification].
  ///
  /// Throws a [FirebaseAuthException] with the code `email-already-in-use`, `weak-password`,
  /// `invalid-email`, `missing-password`, `operation-not-allowed`, `cancelled`, ...
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> createUserWithEmailAndPassword({
    required String email,
    required String password,
  }) => _named(
    () => _recachePasswordPolicyOnFailure(
      _signIn('accounts:signUp', <String, Object?>{
        'email': email,
        'password': password,
        'returnSecureToken': true,
      }, recaptcha: RecaptchaAction.signUpPassword),
    ),
  );

  /// Signs in with a custom token minted by a server (for example with `createCustomToken` of the Admin SDK),
  /// for users that your own backend authenticates (`signInWithCustomToken`). The custom claims of the token are
  /// in the claims of the ID token ([getAccessToken]) and in `request.auth.token` of the security rules.
  ///
  /// Throws a [FirebaseAuthException] with the code `invalid-custom-token`, `custom-token-mismatch` (a
  /// token for another project), `user-disabled`, `cancelled`, ...; and a [FirebaseAuthMultiFactorException]
  /// (`multi-factor-auth-required`) if the backend asks for a second factor.
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInWithCustomToken(String token) => _named(
    () => _signIn('accounts:signInWithCustomToken', <String, Object?>{
      'token': token,
      'returnSecureToken': true,
    }),
  );

  /// Signs the user out: the session is forgotten, also in the storage, [userChanges], [authStateChanges] and
  /// [idTokenChanges] emit null and [onTokenChanged] an empty token. Does nothing when nobody is signed in. Runs the
  /// [beforeAuthStateChanged] callbacks first, and throws `login-blocked` when one of them throws.
  ///
  /// `await signOut()` before telling the user it is done. The sign-out is not in force when the call is made:
  /// it waits for a [restore] in progress and for the [beforeAuthStateChanged] callbacks first, and until then
  /// [currentUser] is still the user and requests still go out with that user's token. From the moment
  /// [currentUser] is null the listeners have been told ([onTokenChanged] has emitted the empty token), and only
  /// after that is the stored session deleted; the future completes when the delete is done.
  ///
  /// When the storage fails to delete the session, the user is signed out all the same (the streams emit) and the
  /// error of the storage is thrown; the delete is owed: [restore] on this instance deletes the session again
  /// instead of loading it, and the next [signOut] (also with nobody signed in) and [setStorage] try the delete again
  /// and throw while it fails. A successful write of a session to that storage drops the owed delete. While it is
  /// owed, the session is not taken back either when the storage reports a change of another tab
  /// ([ObservableAuthStorage]); once another tab has stored the session of another user over it, or has signed out
  /// (the storage reports a change and is empty), nothing is owed any more. A [signOut] issued while the delete of
  /// another one is under way waits for it, tries a failed delete again and throws when it fails again. The same
  /// holds when the backend ends the session (a revoked refresh token, a disabled account): the call throws the
  /// error of the backend, not that of the storage, and the delete is owed.
  ///
  /// Waits for a [restore] in progress first, so that a sign-out during the restore at start signs out the restored
  /// user too (and deletes its stored session). With nobody signed in after a restore whose read failed, it deletes
  /// the stored session, whose user is not known. The stored session is not deleted when the storage is known to hold
  /// the session of another user (another instance on the same storage signed in since).
  ///
  /// Waits for a move under way ([setStorage], [setPersistence]) before it returns: the move may have written the
  /// session to the storage it moves to already, and deletes it there. Both storages are empty when this call
  /// returns normally (unless the instance was disposed meanwhile: a disposed instance issues no delete); when
  /// that delete fails, this call tries it again and throws while it fails. A sign-in issued right after this call,
  /// while it waits for a move, is cancelled (`cancelled`): the sign-out takes effect when the move ends.
  ///
  /// It makes no request: the refresh token is not revoked on the backend (as in the other Firebase SDKs).
  /// Firestore continues without a token; the pending writes of the user stay with that user.
  Future<void> signOut() => _named(() async {
    // Before the first await: a useAuthEmulator that follows this call without waiting for it is refused, so the
    // delete below is not overtaken by a switch.
    _used = true;
    _checkNotDisposed();
    await _waitForRestore();
    _checkNotDisposed();
    if (_session == null) {
      if (_restoreFailed && !_closed) {
        // The restore could not read the storage: what it holds is not known. If in doubt, delete. A failed delete
        // is owed and thrown, as for a signed-in user.
        _unsaved = true;
        await _writeStored(null);
        _unsaved = false;
        _installUnsaved = false;
        _failedWrites.remove(_itemOf(_storage));
        _restoreFailed = false;
      }
      await _retryOwedAfterPendingWrites();
      return;
    }
    final int attempt = _signInAttempt;
    await _runBeforeStateCallbacks(null);
    if (attempt != _signInAttempt || _session == null || _closed) {
      // Another sign-in or sign-out started while the callbacks ran, or the client was closed (a stale client
      // throws below instead of reporting a sign-out that deleted nothing).
      _checkNotDisposed();
      if (_session == null) {
        // The other call was a sign-out: this one reports a delete that it failed to make, too.
        await _retryOwedAfterPendingWrites();
      }
      return;
    }
    // A sign-in that started before and is still in flight is overtaken.
    _signInAttempt++;
    try {
      await _clearSession();
    } finally {
      // A move under way may have written this session to the storage it moves to. It deletes it there (its move
      // of nobody) after the delete above, which is of the storage still in use: not before this call returns,
      // unless it waits. A delete the move failed to make is owed, and tried again below.
      final Future<void>? moving = _moving;
      if (moving != null) {
        await moving;
      }
    }
    await _retryOwedDeletes();
  });

  /// Deletes the account of the signed-in user and signs out (`user.delete()` of the JS SDK). The backend refuses
  /// it with `requires-recent-login` when the sign-in is too long ago: reauthenticate first.
  ///
  /// Throws a [FirebaseAuthException] with the code `null-user` (nobody is signed in),
  /// `requires-recent-login`, `user-token-expired`, ...; and, like [signOut], the error of the storage when it fails
  /// to delete the session: the account is deleted and the user signed out by then, and the delete is owed. Like
  /// [signOut], it waits for a move under way ([setStorage], [setPersistence]) before it returns, and throws
  /// when the move failed to delete the session; also when a [signOut] issued meanwhile overtakes it. Like
  /// [signOut], it tries the deletes owed since an earlier move or sign-out again (the session of the deleted
  /// account may be in a storage no longer in use) and throws while one fails.
  ///
  /// When the instance is disposed before the backend has answered, or during the sign-out that follows, the
  /// account is deleted all the same, and this call still removes the session of that account from the storages
  /// of this instance: the one in use, the one a move was writing to when [dispose] ended it, and those on which
  /// a delete is owed. Each is read first, and emptied only when it holds the session of the deleted account,
  /// also when a new instance has restored it meanwhile; the session of another user is left alone. A storage
  /// that cannot be read is left as it is and the error of the read is thrown; a refused delete is thrown too
  /// (and not owed: nothing retries it after dispose). Such an error can come after the sign-out of this call
  /// has completed, when the account is deleted and the storage in use is empty already. It needs an
  /// `httpClient` passed to the constructor: see [dispose].
  Future<void> deleteCurrentUser() => _named(() async {
    await _forUser((String idToken, int generation) async {
      final String? uid = _session?.user.uid;
      await _send(
        _identityToolkit('accounts:delete'),
        json: <String, Object?>{'idToken': idToken},
      );
      final bool disposedBefore = _closed;
      if (disposedBefore && uid != null) {
        await _removeDeletedAccount(uid);
      }
      // Read before the sign-out below: a move whose delete is refused at once has ended by the time the
      // sign-out returns, and the delete it failed to make is reported all the same.
      final bool wasMoving = _moving != null;
      Object? failure;
      StackTrace? failureTrace;
      try {
        if (generation == _generation) {
          try {
            await _clearSession();
          } finally {
            // As in [signOut]: a move under way deletes the session it has written to the storage it moves to.
            final Future<void>? moving = _moving;
            if (moving != null) {
              await moving;
            }
          }
          // As in [signOut]: a delete owed since a move or an earlier sign-out may be of the session of this
          // account, in a storage no longer in use. Tried again, and thrown while it fails.
          await _retryOwedDeletes();
        } else if (wasMoving && _session == null) {
          // Overtaken by a [signOut]: like that call, this one returns once the move has deleted.
          await _retryOwedAfterPendingWrites();
        }
      } on Object catch (error, stackTrace) {
        failure = error;
        failureTrace = stackTrace;
      }
      if (!disposedBefore && _closed && uid != null) {
        // Disposed during the sign-out above: a delete it still owed is tried by nobody. Also when the sign-out
        // threw (a refused delete): the other storages are still looked at, and its error is the one thrown.
        try {
          await _removeDeletedAccount(uid);
        } on Object catch (error, stackTrace) {
          failure ??= error;
          failureTrace ??= stackTrace;
        }
      }
      if (failure != null) {
        Error.throwWithStackTrace(failure, failureTrace!);
      }
    });
  });

  /// The account of [uid] is deleted at the backend and this instance is disposed. A disposed instance signs
  /// nobody out, but the session of a deleted account is nobody's: it is removed from the storage in use, from
  /// the storage a move had written to when dispose ended it and from the storages on which a delete is owed
  /// (nothing retries it after dispose), where one of them still holds it, also when a new instance has restored
  /// it. A session of another user is left alone. So is a storage that cannot be read: only a look says that
  /// what it holds is the session of the deleted account. Every storage is looked at, also after one has
  /// failed; throws the first error of a storage.
  Future<void> _removeDeletedAccount(String uid) async {
    Object? failure;
    StackTrace? failureTrace;
    for (final AuthStorage storage in <AuthStorage>{
      _storage,
      ?_moveTarget,
      for (final (AuthStorage owing, String? _) in _owedDeletes.values) owing,
    }) {
      try {
        await _deleteIfOf(storage, <String>{uid}, unreadable: false);
      } on _LeftBehind catch (left, stackTrace) {
        failure ??= left.error;
        failureTrace ??= stackTrace;
      } on Object catch (error, stackTrace) {
        failure ??= error;
        failureTrace ??= stackTrace;
      }
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure, failureTrace!);
    }
  }

  /// Revokes the Sign in with Apple token of the signed-in user with the [authorizationCode] that Apple returned
  /// (`revokeToken(withAuthorizationCode:)` of the iOS SDK; `v2/accounts:revokeToken`). Apple asks apps that let
  /// users delete their account to revoke the token first. The user stays signed in. The [tenantId], when set, is
  /// sent with it, as the JS SDK's `revokeToken` request does.
  ///
  /// [redirectUri] is the redirect URI the code was issued for, sent as `redirectUri` (Identity Platform wants it
  /// for a code issued with one): the relay's return URL for a code of `authorizeWithApple` through an
  /// [AppleRelay] (`AppleSignInResult.redirectUri`). Leave it out for a code of the native sheet on iOS and macOS
  /// (`AppleOAuthTokens.details.authorizationCode` of `secure_flow_flutter`), which has none; the
  /// app's bundle ID must then be among the bundle IDs of the Apple provider in Firebase.
  ///
  /// The code is valid for five minutes and once: reauthenticate with Apple (`reauthenticateWithApple`) right
  /// before the deletion and pass the code of that sign-in. Never store a code.
  ///
  /// Throws a [FirebaseAuthException] with the code `null-user` (nobody is signed in), `invalid-credential`,
  /// `user-token-expired`, ...
  Future<void> revokeTokenWithAuthorizationCode(
    String authorizationCode, {
    Uri? redirectUri,
  }) => _named(() async {
    await _forUser((String idToken, int generation) async {
      await _send(
        _identityToolkit('accounts:revokeToken', version: 'v2'),
        json: <String, Object?>{
          'providerId': 'apple.com',
          'tokenType': '3',
          'token': authorizationCode,
          'idToken': idToken,
          if (redirectUri != null) 'redirectUri': redirectUri.toString(),
        },
        tenant: true,
      );
    });
  });

  /// Revokes the Sign in with Apple access [token] of the signed-in user (`revokeAccessToken` of the JS SDK;
  /// `v2/accounts:revokeToken` with the token type `ACCESS_TOKEN`). The user stays signed in.
  ///
  /// Throws a [FirebaseAuthException] with the code `null-user` (nobody is signed in; the JS SDK does nothing
  /// then), `invalid-credential`, `user-token-expired`, ...
  Future<void> revokeAccessToken(String token) => _named(() async {
    await _forUser((String idToken, int generation) async {
      await _send(
        _identityToolkit('accounts:revokeToken', version: 'v2'),
        json: <String, Object?>{
          'providerId': 'apple.com',
          'tokenType': 'ACCESS_TOKEN',
          'token': token,
          'idToken': idToken,
        },
        tenant: true,
      );
    });
  });

  // ---- account management (the REST-backed operations of the JS SDK) ----

  /// Sends a password reset email to [email] (`sendPasswordResetEmail`). The link carries the code that
  /// [confirmPasswordReset] takes.
  ///
  /// Throws `user-not-found` (projects without email enumeration protection), `invalid-email`,
  /// `too-many-requests`, `invalid-continue-uri`, ...
  Future<void> sendPasswordResetEmail({
    required String email,
    ActionCodeSettings? actionCodeSettings,
  }) => _named(() async {
    _checkNotDisposed();
    await _send(
      _identityToolkit('accounts:sendOobCode'),
      json: <String, Object?>{
        'requestType': ActionCodeOperation.passwordReset.serverName,
        'email': email,
        ...?actionCodeSettings?.toRequest(),
      },
      tenant: true,
      recaptcha: RecaptchaAction.getOobCode,
    );
  });

  /// Sets [newPassword] with the [code] of a password reset email (`confirmPasswordReset`).
  ///
  /// Throws `expired-action-code`, `invalid-action-code`, `weak-password`, `user-disabled`, ...
  Future<void> confirmPasswordReset({
    required String code,
    required String newPassword,
  }) => _named(() async {
    _checkNotDisposed();
    await _recachePasswordPolicyOnFailure(
      _send(
        _identityToolkit('accounts:resetPassword'),
        json: <String, Object?>{'oobCode': code, 'newPassword': newPassword},
        tenant: true,
      ),
    );
  });

  /// What the action [code] is for and which email address it is about, without applying it (`checkActionCode`).
  ///
  /// Throws `expired-action-code`, `invalid-action-code`, and `internal-error` when the answer lacks the fields
  /// the operation needs.
  Future<ActionCodeInfo> checkActionCode(String code) => _named(() async {
    _checkNotDisposed();
    return ActionCodeInfo.fromResponse(
      await _send(
        _identityToolkit('accounts:resetPassword'),
        json: <String, Object?>{'oobCode': code},
        tenant: true,
      ),
    );
  });

  /// The email address of the password reset [code], which is not used up (`verifyPasswordResetCode`).
  ///
  /// Throws like [checkActionCode].
  Future<String> verifyPasswordResetCode(String code) => _named(() async {
    final ActionCodeInfo info = await checkActionCode(code);
    final String? email = info.email;
    if (email == null) {
      throw const FirebaseAuthException(
        code: 'internal-error',
        message: 'The action code has no email address.',
      );
    }
    return email;
  });

  /// Applies the action [code] of an email: verifies the email address, or changes it for
  /// [verifyBeforeUpdateEmail], or undoes a change (`applyActionCode`). The signed-in user is not reloaded, like
  /// in the JS SDK: call [reload] to see the change.
  ///
  /// Throws `expired-action-code`, `invalid-action-code`, `user-disabled`, `user-not-found`, ...
  Future<void> applyActionCode(String code) => _named(() async {
    _checkNotDisposed();
    await _send(
      _identityToolkit('accounts:update'),
      json: <String, Object?>{'oobCode': code},
      tenant: true,
    );
  });

  /// The sign-in methods of the account of [email], for example `['password']` (`fetchSignInMethodsForEmail`).
  ///
  /// Projects with email enumeration protection (the default for new projects) always answer with an empty list;
  /// the JS SDK documents the method as deprecated for that reason.
  Future<List<String>> fetchSignInMethodsForEmail(
    String email,
  ) => _named(() async {
    _checkNotDisposed();
    // Like the JS SDK: the current page when there is one, else http://localhost.
    final Uri base = Uri.base;
    final String continueUri = base.scheme == 'http' || base.scheme == 'https'
        ? base.toString()
        : 'http://localhost';
    final Map<String, Object?> response = await _send(
      _identityToolkit('accounts:createAuthUri'),
      json: <String, Object?>{'identifier': email, 'continueUri': continueUri},
      tenant: true,
    );
    final Object? methods = response['signinMethods'];
    return methods is List ? methods.whereType<String>().toList() : <String>[];
  });

  /// Sends an email to the signed-in user to verify the email address (`sendEmailVerification`). The user is
  /// reloaded when the backend knows another address than [currentUser]. The link carries the code that
  /// [applyActionCode] takes.
  ///
  /// Throws `null-user`, `too-many-requests`, `invalid-continue-uri`, ...
  Future<void> sendEmailVerification({
    ActionCodeSettings? actionCodeSettings,
  }) => _named(
    () => _forUser((String idToken, int generation) async {
      final Map<String, Object?> response = await _send(
        _identityToolkit('accounts:sendOobCode'),
        json: <String, Object?>{
          'requestType': ActionCodeOperation.verifyEmail.serverName,
          'idToken': idToken,
          ...?actionCodeSettings?.toRequest(),
        },
        tenant: true,
      );
      if (response['email'] != _session?.user.email) {
        await _reloadAfterChange(generation);
      }
    }),
  );

  /// Sends an email to [newEmail]; the address of the account changes when the link in it is used
  /// (`verifyBeforeUpdateEmail`). This is what projects with email enumeration protection allow instead of
  /// [updateEmail].
  ///
  /// Throws `null-user`, `requires-recent-login`, `invalid-email`, `email-already-in-use`, ...
  Future<void> verifyBeforeUpdateEmail(
    String newEmail, {
    ActionCodeSettings? actionCodeSettings,
  }) => _named(
    () => _forUser((String idToken, int generation) async {
      final Map<String, Object?> response = await _send(
        _identityToolkit('accounts:sendOobCode'),
        json: <String, Object?>{
          'requestType': ActionCodeOperation.verifyAndChangeEmail.serverName,
          'idToken': idToken,
          'newEmail': newEmail,
          ...?actionCodeSettings?.toRequest(),
        },
        tenant: true,
      );
      if (response['email'] != _session?.user.email) {
        await _reloadAfterChange(generation);
      }
    }),
  );

  /// Changes the email address of the signed-in user (`updateEmail`).
  ///
  /// Throws `requires-recent-login`, `email-already-in-use`, `invalid-email`, and `operation-not-allowed` on
  /// projects with email enumeration protection (use [verifyBeforeUpdateEmail] there).
  Future<void> updateEmail(String newEmail) => _named(
    () => _updateEmailOrPassword(<String, Object?>{'email': newEmail}),
  );

  /// Changes the password of the signed-in user (`updatePassword`). The session continues with the new tokens
  /// the backend returns.
  ///
  /// Throws `requires-recent-login`, `weak-password`, ...
  Future<void> updatePassword(String newPassword) => _named(
    () => _updateEmailOrPassword(<String, Object?>{'password': newPassword}),
  );

  /// Changes the display name and the photo URL of the signed-in user (`updateProfile`). A null argument keeps the
  /// value; an empty string removes it (the JS SDK takes null for that, which the REST API does not honour: the
  /// attribute is deleted with `deleteAttribute`). With both null it does nothing, not even check that somebody
  /// is signed in.
  ///
  /// Throws `null-user`, `user-token-expired`, ...
  Future<void> updateProfile({
    String? displayName,
    String? photoUrl,
  }) => _named(() async {
    if (displayName == null && photoUrl == null) {
      return;
    }
    await _forUser((String idToken, int generation) async {
      final List<String> delete = <String>[
        if (displayName != null && displayName.isEmpty) 'DISPLAY_NAME',
        if (photoUrl != null && photoUrl.isEmpty) 'PHOTO_URL',
      ];
      final Map<String, Object?> response = await _send(
        _identityToolkit('accounts:update'),
        json: <String, Object?>{
          'idToken': idToken,
          if (displayName != null && displayName.isNotEmpty)
            'displayName': displayName,
          if (photoUrl != null && photoUrl.isNotEmpty) 'photoUrl': photoUrl,
          if (delete.isNotEmpty) 'deleteAttribute': delete,
          'returnSecureToken': true,
        },
      );
      final User? user = _session?.user;
      if (user == null) {
        return;
      }
      final Object? newName = response['displayName'];
      final Object? newPhoto = response['photoUrl'];
      await _updateSession(
        response,
        generation,
        user: copyUser(
          user,
          displayName: newName is String && newName.isNotEmpty ? newName : null,
          clearDisplayName: newName is! String || newName.isEmpty,
          photoUrl: newPhoto is String && newPhoto.isNotEmpty ? newPhoto : null,
          clearPhotoUrl: newPhoto is! String || newPhoto.isEmpty,
        ),
      );
    });
  });

  /// Signs the signed-in user in again with [email] and [password]: [reauthenticateWithCredential] with an
  /// [EmailAuthProvider.credential], which operations such as [updatePassword] and [deleteCurrentUser] need when
  /// the last sign-in is too long ago.
  ///
  /// Throws `user-mismatch` when the credentials are those of another account (or of none), `wrong-password`,
  /// `invalid-credential`, ...; and a [FirebaseAuthMultiFactorException] (`multi-factor-auth-required`) when the
  /// account has a second factor (the signed-in user stays signed in).
  Future<UserCredential> reauthenticateWithEmailAndPassword({
    required String email,
    required String password,
  }) => _named(
    () => reauthenticateWithCredential(
      EmailAuthProvider.credential(email: email, password: password),
    ),
  );

  // ---- password policy ----

  /// Checks [password] against the password policy of the project, or of [tenantId] (`validatePassword` of the
  /// JS SDK and of FlutterFire), for example to show what a new password still lacks before
  /// [createUserWithEmailAndPassword] or [updatePassword].
  ///
  /// The policy is fetched once (`v2/passwordPolicy`) per tenant and cached; it is fetched again after the backend
  /// refuses a password with `password-does-not-meet-requirements` (as the JS SDK does). An empty password is not
  /// an error: it fails the minimum length.
  ///
  /// Throws a [FirebaseAuthException] when the policy cannot be fetched (`network-request-failed`, ...), and
  /// `unsupported-password-policy-schema-version` for a policy of a schema this package does not know.
  ///
  /// ```dart
  /// final PasswordValidationStatus status = await auth.validatePassword('hunter2');
  /// if (!status.isValid) {
  ///   print('at least ${status.passwordPolicy.minPasswordLength} characters');
  /// }
  /// ```
  Future<PasswordValidationStatus> validatePassword(
    String password,
  ) => _named(() async {
    _checkNotDisposed();
    final PasswordPolicy policy =
        _passwordPolicies[tenantId] ?? await _fetchPasswordPolicy();
    if (policy.schemaVersion != PasswordPolicy.supportedSchemaVersion) {
      throw const FirebaseAuthException(
        code: 'unsupported-password-policy-schema-version',
        message:
            'The password policy received from the backend uses a schema version that is not supported by this '
            'version of the package.',
      );
    }
    return policy.validate(password);
  });

  /// Fetches the policy of [tenantId] and caches it (`_updatePasswordPolicy` of the JS SDK).
  Future<PasswordPolicy> _fetchPasswordPolicy() async {
    final String? tenant = tenantId;
    final PasswordPolicy policy = PasswordPolicy.fromResponse(
      await _send(
        _identityToolkit(
          'passwordPolicy',
          version: 'v2',
          query: <String, String>{'tenantId': ?tenant},
        ),
        get: true,
      ),
    );
    _passwordPolicies[tenant] = policy;
    return policy;
  }

  // ---- app verification ----

  /// The reCAPTCHA v2 site key of the project (`v1/recaptchaParams`, `getRecaptchaParams` of the JS
  /// SDK): the key a reCAPTCHA v2 widget renders with, for example in a `RecaptchaFlow` of
  /// `package:secure_flow` or in a WebView of yours.
  ///
  /// The request goes to the Auth emulator when one is set; the emulator answers with a fake key,
  /// and phone requests to it need no proof ([AppVerification.none]). No tenant is sent, as in the
  /// JS SDK: the key belongs to the project. The key is fetched on every call.
  ///
  /// Throws a [FirebaseAuthException] when the request fails (`network-request-failed`, ...), and
  /// `internal-error` when the answer has no site key.
  Future<String> getRecaptchaSiteKey() => _named(() async {
    _checkNotDisposed();
    final Map<String, Object?> response = await _send(
      _identityToolkit('recaptchaParams'),
      get: true,
    );
    final Object? siteKey = response['recaptchaSiteKey'];
    if (siteKey is! String || siteKey.isEmpty) {
      throw const FirebaseAuthException(
        code: 'internal-error',
        message: 'The authentication service returned no reCAPTCHA site key.',
      );
    }
    return siteKey;
  });

  /// Reads the reCAPTCHA Enterprise configuration of the project, or of [tenantId] when it is set
  /// (`v2/recaptchaConfig` with the client type of [recaptchaEnterprise], web without one, and
  /// `version=RECAPTCHA_ENTERPRISE`; `initializeRecaptchaConfig` of the JS SDK), keeps it for the
  /// later requests and returns it.
  ///
  /// With the configuration known, the requests the JS SDK protects carry a token of
  /// [recaptchaEnterprise] when it protects their provider (ENFORCE or AUDIT):
  ///
  /// * email and password: [signInWithEmailAndPassword], [createUserWithEmailAndPassword], a
  ///   password credential in [signInWithCredential], [linkWithCredential] and
  ///   [reauthenticateWithCredential], [sendPasswordResetEmail] and [sendSignInLinkToEmail].
  ///   Without the configuration they go out without a token, and once more with one when the
  ///   backend answers `missing-recaptcha-token`, as in the JS SDK; so calling this first saves a
  ///   round trip, nothing more.
  /// * SMS ([verifyPhoneNumber], [startPhoneEnrollment], the SMS factor of a
  ///   `MultiFactorResolver`) with a reCAPTCHA v2 proof: the configuration is read before the first
  ///   one. Protected, the Enterprise token replaces the v2 token; under AUDIT, an answer
  ///   `missing-recaptcha-token` or `invalid-app-credential` sends the request again with the v2
  ///   token. Not protected, the v2 token goes with `captchaResponse: NO_RECAPTCHA`, as the JS SDK
  ///   sends it.
  ///
  /// None of this happens without [recaptchaEnterprise]: requests go out as they are, and an
  /// explicit [AppVerification] proof of a phone request is always sent as it is.
  ///
  /// Unlike the JS SDK, it does not ask the token source for a first token to load Google's
  /// script: a source may show something to the person, so it is only called for a request. The
  /// request goes to the Auth emulator when one is set.
  ///
  /// Throws a [FirebaseAuthException] when the request fails (`network-request-failed`, ...).
  Future<RecaptchaConfig> initializeRecaptchaConfig() {
    _checkNotDisposed();
    return _named(() => _recaptcha.initialize(tenantId));
  }

  /// The reCAPTCHA Enterprise configuration read for the current [tenantId] (or the project), or
  /// null when it has not been read (`_getRecaptchaConfig` of the JS SDK).
  RecaptchaConfig? get recaptchaConfig => _recaptcha.configOf(tenantId);

  Future<Map<String, Object?>> _fetchRecaptchaConfig(
    String? tenantId,
    RecaptchaClientType clientType,
  ) => _send(
    _identityToolkit(
      'recaptchaConfig',
      version: 'v2',
      query: <String, String>{
        'clientType': clientType.value,
        'version': 'RECAPTCHA_ENTERPRISE',
        'tenantId': ?tenantId,
      },
    ),
    get: true,
  );

  /// Like `recachePasswordPolicy` of the JS SDK: when [operation] fails with `password-does-not-meet-requirements`
  /// and a policy was fetched before, it is fetched again in the background.
  Future<T> _recachePasswordPolicyOnFailure<T>(
    Future<T> operation,
  ) => operation.catchError((Object error, StackTrace stackTrace) {
    if (error is FirebaseAuthException &&
        error.code == 'password-does-not-meet-requirements' &&
        _passwordPolicies.containsKey(tenantId) &&
        !_disposed) {
      unawaited(
        _fetchPasswordPolicy().then<void>(
          (_) {},
          onError: (Object _) {
            // The policy stays as it was; the next validatePassword uses it.
          },
        ),
      );
    }
    return Future<T>.error(error, stackTrace);
  });

  // ---- email link sign-in ----

  /// Sends an email with a sign-in link to [email] (`sendSignInLinkToEmail`). The link opens the URL of
  /// [actionCodeSettings], whose [ActionCodeSettings.handleCodeInApp] must be true: the app receives the link and
  /// passes it to [signInWithEmailLink], with the address (keep it, for example in local storage, until then).
  ///
  /// The sign-in method "Email link (passwordless sign-in)" must be enabled for the project. Throws
  /// `argument-error` when `handleCodeInApp` is not true, and `invalid-email`, `operation-not-allowed`,
  /// `unauthorized-continue-uri`, `invalid-continue-uri`, ...
  ///
  /// ```dart
  /// await auth.sendSignInLinkToEmail(
  ///   email: 'ada@example.com',
  ///   actionCodeSettings: const ActionCodeSettings(
  ///     url: 'https://my-project.web.app/finish-sign-in',
  ///     handleCodeInApp: true,
  ///   ),
  /// );
  /// ```
  Future<void> sendSignInLinkToEmail({
    required String email,
    required ActionCodeSettings actionCodeSettings,
  }) => _named(() async {
    _checkNotDisposed();
    if (actionCodeSettings.handleCodeInApp != true) {
      throw const FirebaseAuthException(
        code: 'argument-error',
        message:
            'An email link sign-in needs ActionCodeSettings with handleCodeInApp: true.',
      );
    }
    await _send(
      _identityToolkit('accounts:sendOobCode'),
      json: <String, Object?>{
        'requestType': ActionCodeOperation.emailSignIn.serverName,
        'email': email,
        ...actionCodeSettings.toRequest(),
      },
      tenant: true,
      recaptcha: RecaptchaAction.getOobCode,
    );
  });

  /// Whether [emailLink] is a sign-in link of [sendSignInLinkToEmail] (`isSignInWithEmailLink`): see
  /// [ActionCodeURL.parseLink].
  bool isSignInWithEmailLink(String emailLink) =>
      ActionCodeURL.parseLink(emailLink)?.operation ==
      ActionCodeOperation.emailSignIn;

  /// Signs in with the sign-in link of the email [sendSignInLinkToEmail] sent to [email] (`signInWithEmailLink`):
  /// [signInWithCredential] with [EmailAuthProvider.credentialWithLink]. The account is created if there is none,
  /// and its address counts as verified.
  ///
  /// Throws `argument-error` for a link that is not the link of an action email, `tenant-id-mismatch` when the
  /// link is for another tenant than [tenantId], `invalid-action-code` or `expired-action-code` for a used or old
  /// link, `invalid-email` when [email] is not the address the link was sent to, ...
  ///
  /// ```dart
  /// if (auth.isSignInWithEmailLink(link)) {
  ///   final UserCredential result = await auth.signInWithEmailLink(
  ///     email: 'ada@example.com',
  ///     emailLink: link,
  ///   );
  ///   print(result.user?.emailVerified); // true
  /// }
  /// ```
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInWithEmailLink({
    required String email,
    required String emailLink,
  }) => _named(() async {
    _checkNotDisposed();
    if (_parseEmailLink(emailLink).tenantId != tenantId) {
      throw const FirebaseAuthException(
        code: 'tenant-id-mismatch',
        message:
            "The provided tenant ID does not match the Auth instance's tenant ID.",
      );
    }
    return signInWithCredential(
      EmailAuthProvider.credentialWithLink(email: email, emailLink: emailLink),
    );
  });

  // ---- credentials ----

  /// Signs in with [credential] (`signInWithCredential`), replacing the current user like the other sign-ins:
  /// an [EmailAuthProvider] credential signs in with the password or the email link, an [OAuthCredential] (of
  /// [GoogleAuthProvider], [AppleAuthProvider], [OAuthProvider], ...) exchanges the provider's token through
  /// `accounts:signInWithIdp`; the account is created when it does not exist
  /// ([AdditionalUserInfo.isNewUser]). The result's [UserCredential.credential] holds the provider's tokens the
  /// backend returned.
  ///
  /// Throws `invalid-credential` (the backend refused the token), `account-exists-with-different-credential` (an
  /// account with the email address of the credential exists with another sign-in method:
  /// [FirebaseAuthException.email] and [FirebaseAuthException.credential] let the app sign in with that method and
  /// link the credential), `operation-not-allowed` (the provider is not enabled), `missing-or-invalid-nonce`,
  /// `user-disabled`, ...
  ///
  /// The email credentials throw what their sign-ins throw (`wrong-password`, `invalid-action-code`, ...); all
  /// throw a [FirebaseAuthMultiFactorException] when the account has a second factor.
  ///
  /// ```dart
  /// // The ID token comes from Google Sign-In (or any other way the app signs the user in with Google).
  /// final UserCredential result = await auth.signInWithCredential(
  ///   GoogleAuthProvider.credential(idToken: googleIdToken),
  /// );
  /// print(result.additionalUserInfo?.isNewUser);
  /// ```
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInWithCredential(AuthCredential credential) =>
      _named(() async {
        _checkNotDisposed();
        final _CredentialRequest request = _requestFor(credential);
        return _withoutSecretsOf(
          credential,
          () => _signIn(
            request.method,
            request.body,
            recaptcha: request.recaptcha,
          ),
        );
      });

  /// Signs in with [provider] in the system browser (desktop apps and command line tools, VM only): runs
  /// [authorizeWithOAuthLoopback] and then [signInWithCredential] with the credential of the provider's tokens. On
  /// the web it throws an [UnsupportedError].
  ///
  /// [presenter] runs the browser part (when null, the presenter of [environment] that an
  /// `OAuthFlow` ranks best: a provider app registered there for this provider, the system browser,
  /// an in-app browser, the console), [timeout] bounds the wait for the
  /// redirect, and [httpClient] is used for the code exchange (the client of this instance by default). It throws
  /// what both steps throw: `timeout`, `user-cancelled`, `invalid-oauth-response`, `invalid-credential`, ...
  ///
  /// To link or reauthenticate instead, use [linkWithOAuthLoopback] or [reauthenticateWithOAuthLoopback].
  ///
  /// ```dart
  /// final UserCredential result = await auth.signInWithOAuthLoopback(
  ///   OAuthLoopbackProvider.google(
  ///     clientId: '<the client id of a Desktop OAuth client>',
  ///     clientSecret: '<its client secret>',
  ///   ),
  /// );
  /// ```
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInWithOAuthLoopback(
    OAuthLoopbackProvider provider, {
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration timeout = const Duration(minutes: 5),
    http.Client? httpClient,
  }) => _named(() async {
    _checkNotDisposed();
    final OAuthLoopbackResult result = await authorizeWithOAuthLoopback(
      provider,
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      httpClient: httpClient ?? _http,
    );
    return signInWithCredential(result.credential);
  });

  /// Links [provider] to the signed-in user through the system browser (VM only): runs [authorizeWithOAuthLoopback]
  /// and then [linkWithCredential] with the credential of the provider's tokens. On the web it throws an
  /// [UnsupportedError].
  ///
  /// The parameters are those of [signInWithOAuthLoopback]. It throws `null-user` before the browser opens when
  /// nobody is signed in, then what both steps throw: `timeout`, `user-cancelled`, `provider-already-linked`,
  /// `credential-already-in-use`, ...
  ///
  /// A link runs only where the loopback server can check that a connection comes from this program's own
  /// account: on macOS (with `/usr/sbin/lsof`) and Linux (with a readable `/proc/net`) it accepts the browser's
  /// connections of that account only, and on Windows another account cannot read the address the browser is
  /// opened with. On Android and iOS it runs without a check: the browser is opened through the system, and apps
  /// are sandboxed from each other. Anywhere else, and where that check does not work (a sandbox without `lsof`
  /// or `/proc/net`), it
  /// throws `operation-not-supported-in-this-environment` before the browser opens: another account of the
  /// computer could complete the flow and link its identity to the signed-in user. Sign in with the provider
  /// instead ([signInWithOAuthLoopback] goes on there, holding the answer for a time), or link from a session
  /// where the check works. If you run the two steps yourself, pass `requireAccountCheck: true` to
  /// [authorizeWithOAuthLoopback] to get the same guard.
  Future<UserCredential> linkWithOAuthLoopback(
    OAuthLoopbackProvider provider, {
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration timeout = const Duration(minutes: 5),
    http.Client? httpClient,
  }) => _named(() async {
    _checkNotDisposed();
    _requireSession();
    final OAuthLoopbackResult result = await authorizeWithOAuthLoopback(
      provider,
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      httpClient: httpClient ?? _http,
      // Another account of the computer must not be able to complete a link.
      requireAccountCheck: true,
    );
    return linkWithCredential(result.credential);
  });

  /// Signs the signed-in user in again with [provider] through the system browser (VM only): runs
  /// [authorizeWithOAuthLoopback] and then [reauthenticateWithCredential] with the credential of the provider's
  /// tokens. On the web it throws an [UnsupportedError].
  ///
  /// The parameters are those of [signInWithOAuthLoopback]. It throws `null-user` before the browser opens when
  /// nobody is signed in, then what both steps throw: `timeout`, `user-cancelled`, `user-mismatch` (the user signed
  /// in to the provider with another account), ...
  ///
  /// Unlike a link, it also runs where the loopback server cannot check the account of a connection (the answer
  /// is then held for a time): a credential of another user ends in `user-mismatch`, so another account of the
  /// computer that completes the flow gains nothing.
  Future<UserCredential> reauthenticateWithOAuthLoopback(
    OAuthLoopbackProvider provider, {
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration timeout = const Duration(minutes: 5),
    http.Client? httpClient,
  }) => _named(() async {
    _checkNotDisposed();
    _requireSession();
    final OAuthLoopbackResult result = await authorizeWithOAuthLoopback(
      provider,
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      httpClient: httpClient ?? _http,
    );
    return reauthenticateWithCredential(result.credential);
  });

  /// Signs in with Facebook Login for Devices (desktop apps and command line tools on macOS, Windows and Linux):
  /// runs [flow] (a `FacebookDeviceFlow` of `package:secure_flow`: the person opens Facebook's device page on any
  /// device and types the code shown to them) and then [signInWithCredential] with
  /// `FacebookAuthProvider.credential` of the access token it gets (`accounts:signInWithIdp` with
  /// `access_token=...&providerId=facebook.com`). No browser on this machine, no loopback server, and no Facebook SDK.
  ///
  /// [presenter] shows the code: a `DeviceCodeCallbackPresenter` of the app (a dialog, a QR code), or the
  /// `ConsolePresenter`, which the flow takes from [environment] when [presenter] is null and there is a terminal.
  /// [timeout] bounds the whole wait; the code itself expires sooner (Facebook gives 420 seconds). [cancel] ends the
  /// wait when it completes. Either way polling stops at once.
  ///
  /// The project's Facebook provider must be enabled with the same Meta app (its app id and app secret go into the
  /// Firebase console, never into the app), and the Meta app needs "Login from Devices" set to Yes.
  ///
  /// **Device-code phishing.** The client token is public, so anyone can start a device sign-in for your Meta app,
  /// send its code to one of your users with Facebook's real device page ("enter this code to verify your account"),
  /// and, once the user approves it there, sign in to this Firebase project as that user. This is inherent to the
  /// device grant (RFC 8628, section 5.4); neither this method nor the flow can prevent it:
  ///
  /// * set "Login from Devices" to Yes only for a Meta app that needs it: the setting exposes every Facebook user of
  ///   that Meta app and Firebase project, not only the people who use this sign-in;
  /// * show your app's name next to the code, and tell the person to enter only a code they asked for themselves
  ///   (the text of a `DeviceCode` of `secure_flow` 0.4.1 always ends with that caution, and
  ///   `FacebookDeviceFlow(appName:)` puts the name in it);
  /// * after the sign-in, show which account signed in (the `displayName` and `email` of [UserCredential.user]).
  ///
  /// Throws a [FirebaseAuthException]: `timeout` (the code expired, or [timeout] passed), `user-cancelled` ([cancel]
  /// completed), `network-request-failed` (Facebook could not be reached), `invalid-oauth-response` (Facebook
  /// refused the request, Login from Devices is off, or the answer is unusable; the cause is the
  /// `FacebookDeviceFailure`, with its reason and Facebook's numeric error codes). Facebook documents no error for a
  /// person who declines: the sign-in then ends with `timeout` when the code expires, or with whatever error Facebook
  /// sends as `invalid-oauth-response`. Also `operation-not-supported-in-this-environment` (no presenter given and no
  /// terminal), `argument-error` (a presenter that cannot show a code), and what [signInWithCredential] throws:
  /// `invalid-credential` (expected when the project's Facebook provider is set up with another Meta app),
  /// `operation-not-allowed`, `account-exists-with-different-credential`, ...
  ///
  /// ```dart
  /// final UserCredential result = await auth.signInWithFacebookDevice(
  ///   FacebookDeviceFlow(clientAccessToken: '<app id>|<client token>'),
  /// );
  /// ```
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInWithFacebookDevice(
    FacebookDeviceFlow flow, {
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration timeout = facebookDeviceDefaultTimeout,
    Future<void>? cancel,
  }) => _named(() async {
    _checkNotDisposed();
    final FacebookDeviceToken token = await runSecureFlow<FacebookDeviceToken>(
      flow,
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      timeoutMessage:
          'The Facebook device sign-in was not approved before the code expired or the wait ended.',
      cancel: cancel,
    );
    return signInWithCredential(
      FacebookAuthProvider.credential(token.accessToken),
    );
  });

  /// Signs in with Apple ([authorizeWithApple], then [signInWithCredential] with its credential): the native sheet
  /// when a provider app that can sign in with `apple.com` is given or registered (iOS, macOS), otherwise the
  /// browser through [relay], an [AppleRelay] the app supplies (Windows, Linux, the command line). Without either
  /// ([canSignInWithApple] is false) it throws `operation-not-supported-in-this-environment` before anything is
  /// shown.
  ///
  /// The project's Apple provider must be enabled with the relay's Services ID (the audience of a web token), and,
  /// for the native sheet, the app's bundle ID. The name Apple sends on a first sign-in is on the credential
  /// ([OAuthCredential.appleFullPersonName]); to keep it, call [authorizeWithApple] and set it yourself.
  ///
  /// Throws what [authorizeWithApple] throws, and what [signInWithCredential] throws: `invalid-credential`
  /// (expected when the Apple provider is set up with another Services ID), `operation-not-allowed`,
  /// `account-exists-with-different-credential`, ...
  ///
  /// ```dart
  /// final UserCredential result = await auth.signInWithApple(
  ///   relay: AppleRelay(
  ///     servicesId: 'com.example.app.web',
  ///     returnUrl: Uri.parse('https://apple-relay.example.com/apple'),
  ///   ),
  /// );
  /// ```
  ///
  /// When the storage fails to write the session, the user is signed in all the same and this throws a
  /// [FirebaseAuthSessionNotSavedException] (`session-not-saved`): see there.
  Future<UserCredential> signInWithApple({
    AppleRelay? relay,
    List<String> scopes = const <String>['name', 'email'],
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration timeout = const Duration(minutes: 5),
    Future<void>? cancel,
  }) => _named(() async {
    _checkNotDisposed();
    final AppleSignInResult result = await authorizeWithApple(
      relay: relay,
      scopes: scopes,
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      cancel: cancel,
    );
    return signInWithCredential(result.credential);
  });

  /// Links Apple to the signed-in user: [authorizeWithApple], then [linkWithCredential]. Throws `null-user` before
  /// anything is shown when nobody is signed in; otherwise as [signInWithApple].
  ///
  /// Through a [relay] (the browser and the loopback server), a link runs only where the server can check that a
  /// connection comes from this program's own account (macOS with `/usr/sbin/lsof`, Linux with a readable
  /// `/proc/net`) and on Windows, Android and iOS, as for [linkWithOAuthLoopback]; elsewhere it throws
  /// `operation-not-supported-in-this-environment` before the browser opens, while [signInWithApple] goes on.
  /// The native sheet is not affected. If you run the two steps yourself, pass `requireAccountCheck: true` to
  /// [authorizeWithApple] to get the same guard.
  Future<UserCredential> linkWithApple({
    AppleRelay? relay,
    List<String> scopes = const <String>['name', 'email'],
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration timeout = const Duration(minutes: 5),
    Future<void>? cancel,
  }) => _named(() async {
    _checkNotDisposed();
    _requireSession();
    final AppleSignInResult result = await authorizeWithApple(
      relay: relay,
      scopes: scopes,
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      cancel: cancel,
      // Another account of the computer must not be able to complete a link.
      requireAccountCheck: true,
    );
    return linkWithCredential(result.credential);
  });

  /// Signs the signed-in user in again with Apple: [authorizeWithApple], then [reauthenticateWithCredential].
  /// Throws `null-user` before anything is shown when nobody is signed in; otherwise as [signInWithApple].
  ///
  /// Before deleting an account, use [authorizeWithApple] and [reauthenticateWithCredential] yourself, so that you
  /// have the fresh authorization code for [revokeTokenWithAuthorizationCode].
  Future<UserCredential> reauthenticateWithApple({
    AppleRelay? relay,
    List<String> scopes = const <String>['name', 'email'],
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration timeout = const Duration(minutes: 5),
    Future<void>? cancel,
  }) => _named(() async {
    _checkNotDisposed();
    _requireSession();
    final AppleSignInResult result = await authorizeWithApple(
      relay: relay,
      scopes: scopes,
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      cancel: cancel,
    );
    return reauthenticateWithCredential(result.credential);
  });

  /// Links [credential] to the signed-in user (`linkWithCredential`): the account can then sign in with it too. An
  /// anonymous user linked to an email address and a password, or to a federated provider, is no longer anonymous.
  ///
  /// Throws `null-user`, `provider-already-linked` (the user has a credential of this provider already: the
  /// account is read first), `credential-already-in-use` (another account has it; [FirebaseAuthException.credential]
  /// may carry it back), `email-already-in-use`, `requires-recent-login`, ...
  Future<UserCredential> linkWithCredential(AuthCredential credential) =>
      _named(
        () => _withoutSecretsOf(
          credential,
          () => _linkWithCredential(credential),
        ),
      );

  Future<UserCredential> _linkWithCredential(
    AuthCredential credential,
  ) => _forUser((String idToken, int generation) async {
    // _assertLinkedStatus of the JS SDK.
    await _reload(generation);
    final User? user = _session?.user;
    if (user == null || generation != _generation) {
      throw _overtaken;
    }
    if (user.providerData.any(
      (UserInfo info) => info.providerId == credential.providerId,
    )) {
      throw const FirebaseAuthException(
        code: 'provider-already-linked',
        message:
            'User can only be linked to one identity for the given provider.',
      );
    }
    final _CredentialRequest request = _requestFor(
      credential,
      userIdToken: await _idTokenOf(generation),
    );
    final Map<String, Object?> response = await _send(
      _identityToolkit(request.method),
      json: request.body,
      tenant: request.tenant,
      recaptcha: request.recaptcha,
    );
    _throwIfPhoneNumberInUse(response);
    _throwIfSecondFactorRequired(response);
    if (generation != _generation) {
      throw _overtaken;
    }
    await _updateSession(response, generation);
    await _reloadAfterChange(generation);
    return _result(response, _session?.user ?? user, OperationType.link);
  });

  /// Signs the signed-in user in again with [credential] (`reauthenticateWithCredential`), which operations such
  /// as [updatePassword] and [deleteCurrentUser] need when the last sign-in is too long ago. The user stays the
  /// same; the session continues with the new tokens.
  ///
  /// Throws `null-user`, `user-mismatch` when the credential is that of another account (or of none),
  /// `wrong-password`, `invalid-credential`, ...; and a [FirebaseAuthMultiFactorException]
  /// (`multi-factor-auth-required`) when the account has a second factor (the signed-in user stays signed in).
  Future<UserCredential> reauthenticateWithCredential(
    AuthCredential credential,
  ) => _named(
    () => _withoutSecretsOf(
      credential,
      () => _reauthenticateWithCredential(credential),
    ),
  );

  Future<UserCredential> _reauthenticateWithCredential(
    AuthCredential credential,
  ) async {
    _checkNotDisposed();
    final _Session session = _requireSession();
    final int generation = _generation;
    final _CredentialRequest request = _requestFor(
      credential,
      reauthenticate: true,
    );
    final Map<String, Object?> response;
    try {
      response = await _send(
        _identityToolkit(request.method),
        json: request.body,
        tenant: request.tenant,
        recaptcha: request.recaptcha,
      );
    } on FirebaseAuthException catch (e) {
      // VERIFY_PHONE_NUMBER_FOR_EXISTING_ERROR_MAP_ of the JS SDK: for a phone credential the
      // backend answers USER_NOT_FOUND when the number belongs to no account.
      if (e.code == 'user-not-found' ||
          (credential is PhoneAuthCredential &&
              e.serverCode == 'USER_NOT_FOUND')) {
        throw _userMismatch;
      }
      rethrow;
    }
    _throwIfSecondFactorRequired(
      response,
      finish: (Future<Map<String, Object?>> finalized) async =>
          _completeReauthentication(await finalized, session, generation),
    );
    return _completeReauthentication(response, session, generation);
  }

  /// Takes the tokens of a reauthentication [response] into the [session] of [generation], when they are those of
  /// its user.
  Future<UserCredential> _completeReauthentication(
    Map<String, Object?> response,
    _Session session,
    int generation,
  ) async {
    final Object? idToken = response['idToken'];
    if (idToken is! String) {
      throw const FirebaseAuthException(
        code: 'internal-error',
        message: 'The authentication service did not return tokens.',
      );
    }
    final IdTokenResult token = IdTokenResult(idToken);
    if ((token.claims['sub'] ?? response['localId']) != session.user.uid) {
      throw _userMismatch;
    }
    if (generation != _generation) {
      throw const FirebaseAuthException(
        code: 'cancelled',
        message:
            'The reauthentication was overtaken by another sign-in or a sign-out.',
      );
    }
    await _updateSession(response, generation);
    await _reload(generation);
    return _result(
      response,
      _session?.user ?? session.user,
      OperationType.reauthenticate,
    );
  }

  /// Removes the sign-in method of [providerId] (`password`, `google.com`, ...) from the account of the signed-in
  /// user (`unlink`), and returns the user without it. The account is read first; [userChanges] emits the new user.
  ///
  /// Throws `null-user`, `no-such-provider` (the user has no such method), `requires-recent-login`, ...
  Future<User> unlink(String providerId) => _named(
    () => _forUser((String idToken, int generation) async {
      // _assertLinkedStatus of the JS SDK.
      await _reload(generation);
      final User? user = _session?.user;
      if (user == null || generation != _generation) {
        throw _overtaken;
      }
      if (!user.providerData.any(
        (UserInfo info) => info.providerId == providerId,
      )) {
        throw const FirebaseAuthException(
          code: 'no-such-provider',
          message: 'User was not linked to an account with the given provider.',
        );
      }
      final Map<String, Object?> response = await _send(
        _identityToolkit('accounts:update'),
        json: <String, Object?>{
          'idToken': await _idTokenOf(generation),
          'deleteProvider': <String>[providerId],
        },
      );
      final User? current = _session?.user;
      if (current == null || generation != _generation) {
        throw _overtaken;
      }
      final Set<String> left = <String>{
        for (final UserInfo info in providerDataOf(
          response['providerUserInfo'],
        ))
          info.providerId,
      };
      final User updated = copyUser(
        current,
        providerData: List<UserInfo>.unmodifiable(<UserInfo>[
          for (final UserInfo info in current.providerData)
            if (left.contains(info.providerId)) info,
        ]),
        clearPhoneNumber: !left.contains('phone'),
      );
      await _updateSession(
        const <String, Object?>{},
        generation,
        user: updated,
      );
      return updated;
    }),
  );

  // ---- phone ----

  /// Sends an SMS code to [phoneNumber] (`v1/accounts:sendVerificationCode`; `verifyPhoneNumber` of
  /// the iOS SDK's `FIRPhoneAuthProvider`) and returns the verification id. Pair the id with the
  /// code the user types in ([PhoneAuthProvider.credential]) and sign in, link, reauthenticate or
  /// update the phone number with that credential. The code field is the app's own: nothing here
  /// opens a browser for it.
  ///
  /// [phoneNumber] is in E.164 form (`+15555550100`). [appVerification] proves that the request
  /// comes from a real app: a reCAPTCHA v2 token (the site key is fetched with
  /// [getRecaptchaSiteKey] first), a reCAPTCHA Enterprise token, or [AppVerification.none] for the
  /// Auth emulator. [tenantId] and [languageCode] (the language of the SMS) go with the request.
  ///
  /// Throws a [FirebaseAuthException]: `missing-phone-number` (empty, before anything is sent),
  /// `invalid-phone-number`, `missing-app-credential`, `invalid-app-credential`,
  /// `captcha-check-failed`, `quota-exceeded`, `too-many-requests`, `operation-not-allowed` (phone
  /// sign-in is not enabled), and what the source of the token throws. No error, message or log
  /// line holds the phone number, the verification id or the reCAPTCHA token.
  ///
  /// ```dart
  /// final String verificationId = await auth.verifyPhoneNumber(
  ///   '+15555550100',
  ///   appVerification: AppVerification.recaptchaV2Loopback(),
  /// );
  /// final UserCredential result = await auth.signInWithCredential(
  ///   PhoneAuthProvider.credential(
  ///     verificationId: verificationId,
  ///     verificationCode: codeFromYourTextField,
  ///   ),
  /// );
  /// ```
  Future<String> verifyPhoneNumber(
    String phoneNumber, {
    required AppVerification appVerification,
  }) => _named(() async {
    _checkNotDisposed();
    _requirePhoneNumber(phoneNumber);
    final List<String?> secrets = <String?>[phoneNumber];
    return _withoutPhoneSecrets(
      secrets,
      () => _withProof(
        appVerification,
        RecaptchaAction.sendVerificationCode,
        secrets,
        tenantId,
        (Map<String, Object?> proof) async {
          final Map<String, Object?> response = await _send(
            _identityToolkit('accounts:sendVerificationCode'),
            json: <String, Object?>{'phoneNumber': phoneNumber, ...proof},
            tenant: true,
          );
          final String verificationId = _sessionInfoOf(response['sessionInfo']);
          secrets.add(verificationId);
          return verificationId;
        },
      ),
    );
  });

  /// Sends the SMS code and asks for it, for programs without a code field of their own (command
  /// line tools, desktop apps without a UI for it; VM only): [verifyPhoneNumber] with
  /// [appVerification] (by default the reCAPTCHA v2 page of `package:secure_flow`,
  /// [AppVerification.recaptchaV2Loopback] with [codePresenter], [environment] and [timeout]), then
  /// a `CodeEntryFlow` of `package:secure_flow` that asks for the code with [prompt]: on the
  /// terminal, or on a small page in the system browser, through [codePresenter] (when null, the
  /// presenter of [environment] that the flow ranks best).
  ///
  /// Returns the credential; sign in, link, reauthenticate or update the phone number with it.
  ///
  /// Throws what [verifyPhoneNumber] throws, and for the code: `timeout` (no code within
  /// [timeout]), `operation-not-supported-in-this-environment` (no presenter fits),
  /// `argument-error` ([codePresenter] cannot ask for a code).
  ///
  /// ```dart
  /// final PhoneAuthCredential credential =
  ///     await auth.verifyPhoneNumberInteractively('+15555550100');
  /// await auth.signInWithCredential(credential);
  /// ```
  Future<PhoneAuthCredential> verifyPhoneNumberInteractively(
    String phoneNumber, {
    AppVerification? appVerification,
    SecurePresenter? codePresenter,
    SecureEnvironment? environment,
    Duration timeout = const Duration(minutes: 5),
    String prompt = 'Enter the code of the SMS:',
  }) => _named(() async {
    final String verificationId = await verifyPhoneNumber(
      phoneNumber,
      appVerification:
          appVerification ??
          AppVerification.recaptchaV2Loopback(
            presenter: codePresenter,
            environment: environment,
            timeout: timeout,
          ),
    );
    final String code = await runSecureFlow<String>(
      CodeEntryFlow(prompt: prompt),
      presenter: codePresenter,
      environment: environment,
      timeout: timeout,
      timeoutMessage:
          'No SMS code was entered within ${timeout.inSeconds} seconds.',
    );
    return PhoneAuthProvider.credential(
      verificationId: verificationId,
      verificationCode: code,
    );
  });

  /// Sets the phone number of the signed-in user to the one [credential] verified
  /// (`v1/accounts:signInWithPhoneNumber` with the ID token, as `updatePhoneNumber` of the JS SDK
  /// sends it; `updatePhoneNumber` of the iOS SDK's `FIRUser`). It adds the phone provider when the
  /// user has none and replaces the number when it has one.
  ///
  /// The session continues with the new tokens the backend returns, and the account is read again:
  /// [userChanges] emits a user whose [User.phoneNumber] is the new number.
  ///
  /// Throws `null-user`, `missing-verification-id` and `missing-verification-code` (an empty part
  /// of the credential, before anything is sent), `invalid-verification-code`,
  /// `invalid-verification-id`, `code-expired`, `credential-already-in-use` (another account has
  /// the number), `requires-recent-login`, ...
  Future<void> updatePhoneNumber(PhoneAuthCredential credential) => _named(
    () => _withoutSecretsOf(
      credential,
      () => _forUser((String idToken, int generation) async {
        final _CredentialRequest request = _requestFor(
          credential,
          userIdToken: idToken,
        );
        final Map<String, Object?> response = await _send(
          _identityToolkit(request.method),
          json: request.body,
          tenant: request.tenant,
        );
        _throwIfPhoneNumberInUse(response);
        await _updateSession(response, generation);
        await _reloadAfterChange(generation);
      }),
    ),
  );

  /// Throws `missing-phone-number` for an empty [phoneNumber], before a reCAPTCHA is asked for.
  static void _requirePhoneNumber(String phoneNumber) {
    if (phoneNumber.trim().isEmpty) {
      throw const FirebaseAuthException(
        code: AuthErrorCode.missingPhoneNumber,
        message:
            'To send verification codes, provide a phone number for the recipient.',
      );
    }
  }

  /// Runs [send] with the proof of an SMS request of [action] for [tenant]: the fields of
  /// [verification] ([_proofOf]), or, for a reCAPTCHA v2 proof when the client has a
  /// [recaptchaEnterprise] source, what the project's reCAPTCHA configuration asks for
  /// ([initializeRecaptchaConfig]). Every token goes into [secrets].
  Future<T> _withProof<T>(
    AppVerification verification,
    RecaptchaAction action,
    List<String?> secrets,
    String? tenant,
    Future<T> Function(Map<String, Object?> proof) send,
  ) async {
    if (verification is RecaptchaV2Verification &&
        recaptchaEnterprise != null) {
      return _recaptcha.sendPhone(
        tenantId: tenant,
        action: action,
        v2Fields: () => _proofOf(verification, action, secrets, tenant),
        send: send,
        secrets: secrets,
        languageCode: languageCode,
      );
    }
    return send(await _proofOf(verification, action, secrets, tenant));
  }

  /// The fields of [verification] for a request of [action]; the token goes into [secrets].
  Future<Map<String, Object?>> _proofOf(
    AppVerification verification,
    RecaptchaAction action,
    List<String?> secrets,
    String? tenant,
  ) async {
    final Map<String, Object?> fields = await appVerificationFields(
      verification,
      action: action,
      siteKey: getRecaptchaSiteKey,
      enterpriseSiteKey: _recaptcha.configOf(tenant)?.siteKey,
      languageCode: languageCode,
    );
    secrets
      ..add(fields['recaptchaToken'] as String?)
      ..add(fields['captchaResponse'] as String?);
    return fields;
  }

  /// The `sessionInfo` of an answer (the verification id), or `internal-error`.
  static String _sessionInfoOf(Object? sessionInfo) {
    if (sessionInfo is! String || sessionInfo.isEmpty) {
      throw const FirebaseAuthException(
        code: AuthErrorCode.internalError,
        message: 'The authentication service did not return a verification id.',
      );
    }
    return sessionInfo;
  }

  /// Runs [body] and rethrows its [FirebaseAuthException]s without [secrets]
  /// ([redactPhoneSecrets]). [secrets] is read when the error is thrown, so that a value added
  /// meanwhile (a token, a verification id) is left out too.
  static Future<T> _withoutPhoneSecrets<T>(
    List<String?> secrets,
    Future<T> Function() body,
  ) async {
    try {
      return await body();
    } on FirebaseAuthException catch (e, stackTrace) {
      Error.throwWithStackTrace(redactPhoneSecrets(e, secrets), stackTrace);
    }
  }

  /// [body], without the secrets of [credential] in its errors when it is a phone credential.
  static Future<T> _withoutSecretsOf<T>(
    AuthCredential credential,
    Future<T> Function() body,
  ) => credential is PhoneAuthCredential
      ? _withoutPhoneSecrets(<String?>[
          credential.verificationId,
          credential.verificationCode,
          credential.temporaryProof,
          credential.phoneNumber,
        ], body)
      : body();

  /// Like `linkWithPhoneNumber` of the JS SDK: an answer of `accounts:signInWithPhoneNumber` with a
  /// `temporaryProof` (and no tokens) means that another account has the number. The JS SDK throws
  /// `account-exists-with-different-credential`; the iOS and Android SDKs, and so FlutterFire on
  /// them, throw `credential-already-in-use`, which this follows. As in the iOS SDK, the error's
  /// [FirebaseAuthException.credential] is a [PhoneAuthCredential] of the proof and the number,
  /// which signs in to that account; its `toString` and the message show neither.
  static void _throwIfPhoneNumberInUse(Map<String, Object?> response) {
    final Object? proof = response['temporaryProof'];
    if (proof is String && proof.isNotEmpty) {
      throw FirebaseAuthException(
        code: AuthErrorCode.credentialAlreadyInUse,
        message:
            'This phone number is already associated with a different user account.',
        credential: phoneCredentialFromProof(response),
      );
    }
  }

  // ---- multi-factor authentication ----

  /// Starts enrolling an authenticator app (TOTP) as a second factor of the signed-in user
  /// (`v2/accounts/mfaEnrollment:start`; FlutterFire's `multiFactor.getSession()` and
  /// `TotpMultiFactorGenerator.generateSecret`). The user adds the returned [TotpSecret] to the app
  /// ([TotpSecret.otpauthUri] as a QR code, or [TotpSecret.secretKey] by hand), and [finalizeTotpEnrollment] finishes
  /// with a code of the app before [TotpSecret.enrollmentCompletionDeadline].
  ///
  /// The project must use Identity Platform with TOTP enabled, and the account needs a verified email address.
  /// Throws a [FirebaseAuthException] with the code `null-user`, `unverified-email`, `requires-recent-login`,
  /// `operation-not-allowed` (TOTP is not enabled), `maximum-second-factor-count-exceeded`, `unsupported-first-factor`
  /// (for example an anonymous user), ..., and `internal-error` when the answer has no secret.
  ///
  /// ```dart
  /// final TotpSecret secret = await auth.startTotpEnrollment();
  /// final Uri uri = secret.otpauthUri(issuer: 'My App'); // show it as a QR code
  /// await auth.finalizeTotpEnrollment(secret, code: codeFromTheApp, displayName: 'Phone');
  /// print(auth.currentUser?.enrolledFactors); // [MultiFactorInfo(totp, ...)]
  /// ```
  Future<TotpSecret> startTotpEnrollment() => _named(
    () => _forUser((String idToken, int generation) async {
      final String? email = _session?.user.email;
      final Map<String, Object?> response = await _multiFactor
          .startTotpEnrollment(idToken: idToken, tenantId: tenantId);
      final TotpSecret? secret = TotpSecret.fromResponse(
        response['totpSessionInfo'],
        accountName: email,
      );
      if (secret == null) {
        throw const FirebaseAuthException(
          code: 'internal-error',
          message: 'The authentication service did not return a TOTP secret.',
        );
      }
      return secret;
    }),
  );

  /// Finishes the enrolment of [secret] with [code], a code the authenticator app shows for it
  /// (`v2/accounts/mfaEnrollment:finalize`; FlutterFire's `multiFactor.enroll` with
  /// `TotpMultiFactorGenerator.getAssertionForEnrollment`). [displayName] names the factor for the user; the
  /// backend refuses an enrolment without one (`missing-display-name`).
  ///
  /// The session continues with the new tokens the backend returns, and the account is read again: [userChanges]
  /// and [idTokenChanges] emit, the session is stored, and [User.enrolledFactors] lists the new factor. From
  /// now on every sign-in of the account throws a [FirebaseAuthMultiFactorException].
  ///
  /// Throws `null-user`, `invalid-verification-code` (or another code the backend gives for a wrong code),
  /// `requires-recent-login`, `second-factor-already-in-use`, ...; and `argument-error` for a [secret] without the
  /// session information of the backend.
  Future<void> finalizeTotpEnrollment(
    TotpSecret secret, {
    required String code,
    required String displayName,
  }) => _named(
    () => _forUser((String idToken, int generation) async {
      final String? sessionInfo = totpSessionInfoOf(secret);
      if (sessionInfo == null) {
        throw const FirebaseAuthException(
          code: 'argument-error',
          message:
              'The TOTP secret has no session information: start the enrolment with startTotpEnrollment.',
        );
      }
      final Map<String, Object?> response = await _multiFactor
          .finalizeTotpEnrollment(
            idToken: idToken,
            sessionInfo: sessionInfo,
            code: code,
            displayName: displayName,
            tenantId: tenantId,
          );
      await _updateSession(response, generation);
      await _reloadAfterChange(generation);
    }),
  );

  /// Starts enrolling [phoneNumber] as an SMS second factor of the signed-in user
  /// (`v2/accounts/mfaEnrollment:start` with `phoneEnrollmentInfo`; `verifyPhoneNumber` with the
  /// session of `multiFactor.getSession` in the iOS SDK): sends an SMS code to the number and
  /// returns the verification id. Pair it with the code the user types in
  /// ([PhoneAuthProvider.credential]) and finish with [finalizePhoneEnrollment].
  ///
  /// [phoneNumber] is in E.164 form; [appVerification] is the proof of [verifyPhoneNumber]. The
  /// project must use Identity Platform with SMS multi-factor authentication enabled, and the
  /// account needs a verified email address.
  ///
  /// Throws `null-user`, `missing-phone-number` (empty, before anything is sent),
  /// `invalid-phone-number`, `unverified-email`, `requires-recent-login`, `operation-not-allowed`,
  /// `second-factor-already-in-use`, `maximum-second-factor-count-exceeded`,
  /// `unsupported-first-factor`, `invalid-app-credential`, `quota-exceeded`, ... No error holds the
  /// phone number, the verification id or the reCAPTCHA token.
  ///
  /// ```dart
  /// final String verificationId = await auth.startPhoneEnrollment(
  ///   '+15555550100',
  ///   appVerification: AppVerification.recaptchaV2Loopback(),
  /// );
  /// await auth.finalizePhoneEnrollment(
  ///   PhoneAuthProvider.credential(
  ///     verificationId: verificationId,
  ///     verificationCode: codeFromYourTextField,
  ///   ),
  ///   displayName: 'Work phone',
  /// );
  /// ```
  Future<String> startPhoneEnrollment(
    String phoneNumber, {
    required AppVerification appVerification,
  }) => _named(() async {
    _checkNotDisposed();
    _requireSession();
    _requirePhoneNumber(phoneNumber);
    final List<String?> secrets = <String?>[phoneNumber];
    // The proof is asked for once, before _forUser, which runs its operation again after a
    // rejected ID token: a second run must not show the reCAPTCHA again.
    return _withoutPhoneSecrets(
      secrets,
      () => _withProof(
        appVerification,
        RecaptchaAction.mfaSmsEnrollment,
        secrets,
        tenantId,
        (Map<String, Object?> proof) =>
            _forUser((String idToken, int generation) async {
              final Map<String, Object?> response = await _multiFactor
                  .startPhoneEnrollment(
                    idToken: idToken,
                    phoneNumber: phoneNumber,
                    appVerification: proof,
                    tenantId: tenantId,
                  );
              final String verificationId = _sessionInfoOf(
                _fieldOf(response['phoneSessionInfo'], 'sessionInfo'),
              );
              secrets.add(verificationId);
              return verificationId;
            }),
      ),
    );
  });

  /// Finishes the SMS enrolment that [startPhoneEnrollment] started, with [credential]: its
  /// verification id and the code of the SMS (`v2/accounts/mfaEnrollment:finalize` with
  /// `phoneVerificationInfo`; `multiFactor.enroll` with `PhoneMultiFactorGenerator.assertion` in
  /// the iOS SDK). [displayName] names the factor for the user; it may be left out for an SMS
  /// factor.
  ///
  /// The session continues with the new tokens the backend returns, and the account is read again,
  /// like after [finalizeTotpEnrollment]: [User.enrolledFactors] lists the new factor, and from
  /// now on every sign-in of the account throws a [FirebaseAuthMultiFactorException].
  ///
  /// Throws `null-user`, `missing-verification-id` and `missing-verification-code` (an empty part,
  /// before anything is sent), `invalid-verification-code`, `code-expired`,
  /// `invalid-verification-id`, `requires-recent-login`, `second-factor-already-in-use`, ...
  Future<void> finalizePhoneEnrollment(
    PhoneAuthCredential credential, {
    String? displayName,
  }) => _named(
    () => _withoutSecretsOf(
      credential,
      () => _forUser((String idToken, int generation) async {
        final (String verificationId, String code) = _checkPhoneCredential(
          credential,
        );
        final Map<String, Object?> response = await _multiFactor
            .finalizePhoneEnrollment(
              idToken: idToken,
              sessionInfo: verificationId,
              code: code,
              displayName: displayName,
              tenantId: tenantId,
            );
        await _updateSession(response, generation);
        await _reloadAfterChange(generation);
      }),
    ),
  );

  /// Removes the second factor [uid] (a [MultiFactorInfo.uid] of [User.enrolledFactors]) from the account of the
  /// signed-in user (`v2/accounts/mfaEnrollment:withdraw`; FlutterFire's `multiFactor.unenroll`). Works for SMS
  /// factors too.
  ///
  /// The session continues with the new tokens the backend returns, and the account is read again, like after
  /// [finalizeTotpEnrollment].
  ///
  /// Throws `null-user`, `multi-factor-info-not-found` (no such factor), `requires-recent-login`, ...
  Future<void> unenrollMultiFactor(String uid) => _named(
    () => _forUser((String idToken, int generation) async {
      final Map<String, Object?> response = await _multiFactor.withdraw(
        idToken: idToken,
        enrollmentId: uid,
        tenantId: tenantId,
      );
      await _updateSession(response, generation);
      await _reloadAfterChange(generation);
    }),
  );

  /// The request that signs in with [credential] (`_getIdTokenResponse` of the JS SDK's credentials), links it to
  /// the user of [userIdToken] (`_linkToIdToken`), or reauthenticates with it (`_getReauthenticationResolver`).
  _CredentialRequest _requestFor(
    AuthCredential credential, {
    String? userIdToken,
    bool reauthenticate = false,
  }) {
    switch (credential) {
      case EmailAuthCredential(
        signInMethod: SignInMethod.emailPassword,
        :final String email,
        :final String password?,
      ):
        if (userIdToken != null) {
          // linkEmailPassword: accounts:signUp with the ID token, without the tenant.
          return _CredentialRequest(
            'accounts:signUp',
            <String, Object?>{
              'idToken': userIdToken,
              'email': email,
              'password': password,
              'returnSecureToken': true,
            },
            tenant: false,
            recaptcha: RecaptchaAction.signUpPassword,
          );
        }
        return _CredentialRequest(
          'accounts:signInWithPassword',
          <String, Object?>{
            'email': email,
            'password': password,
            'returnSecureToken': true,
          },
          recaptcha: RecaptchaAction.signInWithPassword,
        );
      case EmailAuthCredential(
        signInMethod: SignInMethod.emailLink,
        :final String email,
        :final String emailLink?,
      ):
        return _CredentialRequest(
          'accounts:signInWithEmailLink',
          <String, Object?>{
            'idToken': ?userIdToken,
            'email': email,
            'oobCode': _parseEmailLink(emailLink).code,
          },
        );
      case OAuthCredential(
        :final String providerId,
        :final String? idToken,
        :final String? accessToken,
        :final String? secret,
        :final String? rawNonce,
        :final String? pendingToken,
      ):
        // OAuthCredential.buildRequest of the JS SDK: the provider's tokens in a form-encoded postBody, for the
        // requestUri http://localhost; a pending token of the backend instead when there is one.
        final Map<String, Object?> body = <String, Object?>{
          'requestUri': 'http://localhost',
          'returnSecureToken': true,
        };
        if (pendingToken != null && pendingToken.isNotEmpty) {
          body['pendingToken'] = pendingToken;
        } else {
          body['postBody'] = <String>[
            if (idToken != null && idToken.isNotEmpty)
              'id_token=${Uri.encodeComponent(idToken)}',
            if (accessToken != null && accessToken.isNotEmpty)
              'access_token=${Uri.encodeComponent(accessToken)}',
            if (secret != null && secret.isNotEmpty)
              'oauth_token_secret=${Uri.encodeComponent(secret)}',
            'providerId=${Uri.encodeComponent(providerId)}',
            if (rawNonce != null && rawNonce.isNotEmpty)
              'nonce=${Uri.encodeComponent(rawNonce)}',
          ].join('&');
        }
        return _CredentialRequest('accounts:signInWithIdp', <String, Object?>{
          ...body,
          'idToken': ?userIdToken,
          if (reauthenticate) 'autoCreate': false,
        });
      case PhoneAuthCredential():
        return _phoneRequest(
          credential,
          userIdToken: userIdToken,
          reauthenticate: reauthenticate,
        );
      default:
        throw ArgumentError.value(
          credential,
          'credential',
          'Not a credential of this package',
        );
    }
  }

  /// `accounts:signInWithPhoneNumber` with the verification id and code of [credential], or its
  /// temporary proof and number (`signInWithPhoneNumber`, `linkWithPhoneNumber` with the ID token,
  /// and `verifyPhoneNumberForExisting` with the operation `REAUTH` of the JS SDK). Empty values
  /// fail before anything is sent, as in the iOS SDK.
  static _CredentialRequest _phoneRequest(
    PhoneAuthCredential credential, {
    required String? userIdToken,
    required bool reauthenticate,
  }) {
    final String? proof = credential.temporaryProof;
    final String? number = credential.phoneNumber;
    final Map<String, Object?> fields;
    if (proof != null && number != null) {
      fields = <String, Object?>{
        'temporaryProof': proof,
        'phoneNumber': number,
      };
    } else {
      final (String verificationId, String code) = _checkPhoneCredential(
        credential,
      );
      fields = <String, Object?>{'sessionInfo': verificationId, 'code': code};
    }
    return _CredentialRequest(
      'accounts:signInWithPhoneNumber',
      <String, Object?>{
        'idToken': ?userIdToken,
        ...fields,
        if (reauthenticate) 'operation': 'REAUTH',
      },
    );
  }

  /// The verification id and the code of [credential]; throws `missing-verification-id` or
  /// `missing-verification-code` when one is empty or missing (a temporary proof has neither).
  static (String, String) _checkPhoneCredential(
    PhoneAuthCredential credential,
  ) {
    final String? verificationId = credential.verificationId;
    final String? code = credential.verificationCode;
    if (verificationId == null || verificationId.isEmpty) {
      throw const FirebaseAuthException(
        code: AuthErrorCode.missingVerificationId,
        message:
            'The phone auth credential was created with an empty verification ID.',
      );
    }
    if (code == null || code.isEmpty) {
      throw const FirebaseAuthException(
        code: AuthErrorCode.missingVerificationCode,
        message:
            'The phone auth credential was created with an empty SMS verification code.',
      );
    }
    return (verificationId, code);
  }

  /// The parts of an email link, or `argument-error` (`EmailAuthProvider.credentialWithLink` of the JS SDK).
  static ActionCodeURL _parseEmailLink(String emailLink) {
    final ActionCodeURL? url = ActionCodeURL.parseLink(emailLink);
    if (url == null) {
      throw const FirebaseAuthException(
        code: 'argument-error',
        message: 'The email link is not the link of an action email.',
      );
    }
    return url;
  }

  /// The result of a sign-in, a link or a reauthentication [response] for [user].
  UserCredential _result(
    Map<String, Object?> response,
    User user,
    OperationType operationType,
  ) {
    final UserCredential result = UserCredential(
      user,
      operationType: operationType,
      additionalUserInfo: additionalUserInfoOf(response),
      credential: credentialFromResponse(response),
    );
    final _Session? session = _session;
    if (session != null && identical(session.user, user)) {
      _sessionOfUser[result] = (apiKey, session);
    }
    return result;
  }

  /// Reads the data of the signed-in user from the backend again (`reload`): email address, verification, display
  /// name and photo. [userChanges] emits when something changed. Signs out when the account is disabled or the
  /// session ended.
  ///
  /// Throws `null-user`, `user-disabled`, `user-token-expired`, ...
  Future<void> reload() => _named(
    () => _forUser((String idToken, int generation) => _reload(generation)),
  );

  /// Returns the ID token of the signed-in user, refreshing it when it expires within five minutes or when
  /// [forceRefresh] is set.
  ///
  /// While a [restore] is under way and nobody is signed in yet, it waits for the restore first (its error is
  /// ignored), so that a request issued at start carries the restored user. A storage whose read does not return
  /// (a keyring prompt left open) therefore holds every such request until it does. A sign-in that completed
  /// during the read does not wait. This covers the token only: [uid] is null until the restore ends, so a
  /// Firestore write issued before that is queued for no user (await [authStateReady] before the first write).
  ///
  /// Throws a [FirebaseNoSignedInUserException] when nobody is signed in (Firestore then sends the request without
  /// a token), and a [FirebaseAuthException] when the refresh fails. When the refresh fails because the
  /// session is no longer valid (the account was deleted or disabled, the refresh token revoked), the user is
  /// signed out. Throws whatever the `write` of the storage throws when a new refresh token cannot be stored; the
  /// new token is in use all the same, and the write is tried again at the next refresh.
  ///
  /// Throws a [FirebaseAuthDisposedError] after [dispose], also when the instance is disposed while the token
  /// is refreshed: a disposed instance gives no token, so a service that still holds it as its token provider
  /// fails its requests instead of sending them for a session nobody follows any more.
  @override
  Future<IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) => _named(() async {
    _checkNotDisposed();
    if (_session == null) {
      // The stored session may still be on its way: a request issued at start waits for it instead of going
      // out without the user.
      await _waitForRestore();
      _checkNotDisposed();
    }
    final _Session? session = _session;
    if (session == null) {
      throw FirebaseNoSignedInUserException('No user is signed in.');
    }
    final String? idToken = session.idToken;
    if (!forceRefresh && idToken != null && _isFresh(session)) {
      return IdTokenResult(idToken);
    }
    final String? refreshed = await _refresh();
    _checkNotDisposed();
    if (refreshed == null) {
      // The user changed while the token was refreshed: answer for the current session.
      return getAccessToken(forceRefresh: false);
    }
    return IdTokenResult(refreshed);
  });

  /// The ID token of the signed-in user (FlutterFire's `User.getIdToken`), refreshed when it expires within five
  /// minutes or when [forceRefresh] is set. The token of [getIdTokenResult]; throws what [getAccessToken] throws.
  // ignore: avoid_positional_boolean_parameters, positional as in FlutterFire
  Future<String> getIdToken([bool forceRefresh = false]) async =>
      (await getAccessToken(forceRefresh: forceRefresh)).token;

  /// The ID token of the signed-in user with its claims (FlutterFire's `User.getIdTokenResult`), refreshed when it
  /// expires within five minutes or when [forceRefresh] is set. Throws what [getAccessToken] throws.
  // ignore: avoid_positional_boolean_parameters, positional as in FlutterFire
  Future<IdTokenResult> getIdTokenResult([bool forceRefresh = false]) =>
      getAccessToken(forceRefresh: forceRefresh);

  /// Stops the timers and closes the streams. The session stays in the storage, so a new instance can [restore]
  /// it. The HTTP client is closed unless it was passed to the constructor.
  ///
  /// It does not wait for the storage. A read or write this instance issued before may still be under way, and
  /// land afterwards; the calls of all instances on one storage key run in the order they were issued, so it lands
  /// before anything a later instance on that key reads or writes. A session write still waiting for its turn is
  /// dropped (a delete goes ahead). So does the delete of the older stored session when the write of a sign-in that
  /// was under way is refused afterwards (see [FirebaseAuthSessionNotSavedException]): the write would have
  /// replaced that session, and a new instance must not restore a user the application had replaced. A call of
  /// this instance that ends later issues nothing more ([setStorage] and a
  /// sign-in throw a [FirebaseAuthDisposedError]), with one exception: a [deleteCurrentUser] that the backend
  /// answers afterwards reads the storages of this instance and deletes the session of the deleted account from
  /// them (see there). That holds with an `httpClient` passed to the constructor. The client this instance
  /// created is closed here, which ends a request in flight with `network-request-failed`: the backend may have
  /// deleted the account all the same, and its session then stays stored until a new instance restores it and
  /// its first token refresh fails.
  ///
  /// Afterwards the instance has no user and gives no token: [currentUser], [uid] and [refreshToken] are null,
  /// and [getAccessToken], the sign-in and the account operations throw a [FirebaseAuthDisposedError] (a
  /// [StateError]). [onTokenChanged] emits a sign-out (an empty token) when a user was signed in, then ends. The
  /// instance stays the token provider of its app, and the Firestore instances that use it keep calling
  /// [getAccessToken], which fails their requests: terminate them (or delete the app) first.
  Future<void> dispose() {
    if (!_disposed) {
      _close();
    }
    return _disposal ??= _finishDispose();
  }

  /// The work of [dispose] behind [_close], once for an instance.
  Future<void>? _disposal;

  /// The work of [dispose] after the instance is marked disposed and its last events are handed over ([_close]):
  /// the timers and the subscription of the storage stop, and it waits for the streams to close.
  Future<void> _finishDispose() async {
    _cancelProactiveRefresh();
    final StreamSubscription<void>? storageChanges = _storageChanges;
    _storageChanges = null;
    await storageChanges?.cancel();
    await _streamsClosed.future;
    if (_ownsHttp) {
      _http.close();
    }
  }

  // ---- implementation ----

  static const FirebaseAuthException _userMismatch = FirebaseAuthException(
    code: 'user-mismatch',
    message:
        'The supplied credentials do not correspond to the signed-in user.',
  );

  _Session _requireSession() {
    final _Session? session = _session;
    if (session == null) {
      throw const FirebaseAuthException(
        code: 'null-user',
        message: 'No user is signed in.',
      );
    }
    return session;
  }

  /// Runs [operation] with the ID token of the signed-in user. Like `_logoutIfInvalidated` of the JS SDK, the user
  /// is signed out when the backend rejects the request with HTTP 400 because the account is disabled.
  ///
  /// When it rejects the ID token (`TOKEN_EXPIRED`, `INVALID_ID_TOKEN`), the session may still be valid, so the
  /// token is refreshed first, like `signOutIfSessionIsInvalid` of the iOS SDK: the refresh signs the user out when
  /// it fails because the session ended, and otherwise [operation] runs once more with the new token.
  Future<T> _forUser<T>(
    Future<T> Function(String idToken, int generation) operation,
  ) async {
    _checkNotDisposed();
    _requireSession();
    final int generation = _generation;
    final String idToken = await _idTokenOf(generation);
    try {
      return await operation(idToken, generation);
    } on _ChangeDone catch (done, stackTrace) {
      Error.throwWithStackTrace(done.error, stackTrace);
    } on FirebaseAuthException catch (e) {
      if (e.httpStatus != 400 ||
          generation != _generation ||
          _session == null) {
        rethrow;
      }
      if (e.code == 'user-disabled') {
        await _clearSessionForced();
        rethrow;
      }
      if (e.code != 'user-token-expired' && e.code != 'invalid-user-token') {
        rethrow;
      }
      final String? refreshed = await _refreshAfterRejection(
        idToken,
        generation,
      );
      if (refreshed == null) {
        rethrow;
      }
      return operation(refreshed, generation);
    }
  }

  /// Refreshes the ID token after the backend rejected [rejected], to check whether the session of [generation]
  /// is still valid. Returns the new token, or null when the session changed, the token was replaced since
  /// [rejected] was sent, or the refresh failed (a refresh that fails because the session ended signs out).
  Future<String?> _refreshAfterRejection(
    String rejected,
    int generation,
  ) async {
    if (_session?.idToken != rejected) {
      return null;
    }
    try {
      final String? refreshed = await _refresh();
      return generation == _generation ? refreshed : null;
    } on FirebaseAuthException catch (e) {
      Log.w(
        'FirebaseAuth',
        'The ID token was rejected and the refresh that checks the session failed: ${e.code}',
      );
      return null;
    }
  }

  /// The ID token of the session of [generation]; throws `cancelled` when another session took its place, so that
  /// a request meant for the previous user is never sent with the token of the next one.
  Future<String> _idTokenOf(int generation) async {
    final String idToken = (await getAccessToken(forceRefresh: false)).token;
    if (generation != _generation) {
      throw _overtaken;
    }
    return idToken;
  }

  Future<void> _updateEmailOrPassword(Map<String, Object?> fields) =>
      _forUser((String idToken, int generation) async {
        final Map<String, Object?> response = await _send(
          _identityToolkit('accounts:update'),
          json: <String, Object?>{
            'idToken': idToken,
            ...fields,
            'returnSecureToken': true,
          },
        );
        await _updateSession(response, generation);
        await _reloadAfterChange(generation);
      });

  /// Takes the tokens of [response] (when it has them) and [user] (when given) into the session of [generation],
  /// like `_updateTokensIfNecessary` of the JS SDK, and tells the listeners.
  Future<void> _updateSession(
    Map<String, Object?> response,
    int generation, {
    User? user,
  }) async {
    final _Session? session = _session;
    if (session == null || generation != _generation) {
      return;
    }
    final Object? idToken = response['idToken'];
    final Object? refreshToken = response['refreshToken'];
    final User newUser = user ?? session.user;
    final _Session updated = idToken is String
        ? _Session(
            newUser,
            refreshToken is String ? refreshToken : session.refreshToken,
            idToken,
            _expiry(IdTokenResult(idToken), response['expiresIn']),
            backend: session.backend,
          )
        : _Session(
            newUser,
            session.refreshToken,
            session.idToken,
            session.expiry,
            backend: session.backend,
          );
    await _setSession(
      updated,
      persist:
          updated.refreshToken != session.refreshToken ||
          newUser != session.user,
      update: true,
      user: newUser != session.user,
      token: idToken is String ? idToken : null,
    );
  }

  /// Reads the account of the signed-in user (`accounts:lookup`) and takes it into the session of [generation].
  /// [_reload] after a request of [_forUser]'s operation changed the account (the backend may have revoked the
  /// ID token it was sent with, like `_updateTokensIfNecessary` and `reload` after `withdrawMfa` in the JS SDK's
  /// `MultiFactorUser.unenroll`). A rejected token is refreshed and the account read once more here; whatever
  /// fails then is thrown as a [_ChangeDone], so that [_forUser] rethrows it instead of sending the change again.
  Future<void> _reloadAfterChange(int generation) async {
    try {
      await _reload(generation);
    } on FirebaseAuthException catch (e) {
      final String? rejected = _session?.idToken;
      final bool tokenRejected =
          e.httpStatus == 400 &&
          (e.code == 'user-token-expired' || e.code == 'invalid-user-token');
      if (e.httpStatus == 400 &&
          e.code == 'user-disabled' &&
          generation == _generation) {
        await _clearSessionForced();
      }
      if (!tokenRejected || rejected == null || generation != _generation) {
        throw _ChangeDone(e);
      }
      final String? refreshed = await _refreshAfterRejection(
        rejected,
        generation,
      );
      if (refreshed == null) {
        throw _ChangeDone(e);
      }
      try {
        await _reload(generation);
      } on FirebaseAuthException catch (again) {
        throw _ChangeDone(again);
      }
    }
  }

  Future<void> _reload(int generation) async {
    if (_session == null || generation != _generation) {
      return;
    }
    final String idToken = (await getAccessToken(forceRefresh: false)).token;
    if (generation != _generation) {
      return;
    }
    final Map<String, Object?> account = await _lookup(idToken);
    final User? user = _session?.user;
    if (user == null || generation != _generation) {
      return;
    }
    await _updateSession(
      const <String, Object?>{},
      generation,
      user: userFromAccount(account, user),
    );
  }

  /// The account of [idToken] (`accounts:lookup`).
  Future<Map<String, Object?>> _lookup(String idToken) async {
    final Map<String, Object?> response = await _send(
      _identityToolkit('accounts:lookup'),
      json: <String, Object?>{'idToken': idToken},
    );
    final Object? users = response['users'];
    final Object? account = users is List && users.isNotEmpty
        ? users.first
        : null;
    if (account is! Map<String, Object?>) {
      // What the JS SDK does when the backend has no such user.
      throw const FirebaseAuthException(
        code: 'internal-error',
        message: 'The authentication service returned no account.',
      );
    }
    return account;
  }

  bool _isFresh(_Session session) {
    final DateTime? expiry = session.expiry;
    return expiry != null && _clock().add(refreshBefore).isBefore(expiry);
  }

  Uri _identityToolkit(
    String method, {
    String version = 'v1',
    Map<String, String> query = const <String, String>{},
  }) {
    // A backend URL is resolved: the instance is used from here, before the request is sent.
    _used = true;
    final String? emulator = _emulatorOrigin;
    final Map<String, String> parameters = <String, String>{
      ...query,
      'key': apiKey,
    };
    if (emulator == null) {
      return Uri.https(
        'identitytoolkit.googleapis.com',
        '/$version/$method',
        parameters,
      );
    }
    final String queryString = parameters.entries
        .map(
          (MapEntry<String, String> e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    return Uri.parse(
      '$emulator/identitytoolkit.googleapis.com/$version/$method?$queryString',
    );
  }

  Uri get _secureToken {
    _used = true;
    final String? emulator = _emulatorOrigin;
    return emulator == null
        ? Uri.https('securetoken.googleapis.com', '/v1/token', <String, String>{
            'key': apiKey,
          })
        : Uri.parse(
            '$emulator/securetoken.googleapis.com/v1/token?key=${Uri.encodeQueryComponent(apiKey)}',
          );
  }

  /// The headers the JS SDK sends with every request (`_getAdditionalHeaders`): the client version, the app id and
  /// the App Check token. A failed App Check request is logged and the request goes out anyway, with the
  /// placeholder token the provider returned (without the header when it threw), like in the JS SDK. The log
  /// line names the runtime type of the provider's error and never its text, which may quote a token.
  Future<Map<String, String>> _additionalHeaders() async {
    final Map<String, String> headers = <String, String>{
      'X-Client-Version': clientVersion,
    };
    final String? id = appId;
    if (id != null && id.isNotEmpty) {
      headers['X-Firebase-gmpid'] = id;
    }
    final AppCheckTokenProvider? appCheck = _appCheck;
    if (appCheck != null) {
      try {
        final AppCheckTokenResult result = await appCheck.getToken(
          forceRefresh: false,
        );
        final Object? error = result.error;
        if (error != null) {
          Log.w(
            'FirebaseAuth',
            'Error while retrieving App Check token: ${error.runtimeType}',
          );
        }
        if (result.token.isNotEmpty) {
          headers['X-Firebase-AppCheck'] = result.token;
        }
      } on Object catch (e) {
        Log.w(
          'FirebaseAuth',
          'Error while retrieving App Check token: ${e.runtimeType}',
        );
      }
    }
    return headers;
  }

  /// Sends a request and returns the decoded JSON object of the answer, or throws.
  ///
  /// With [tenant], the [tenantId] goes into the [json] body unless it names one (`_addTidIfNecessary` of the JS
  /// SDK). The [languageCode] goes into `X-Firebase-Locale` of every JSON request (the JS SDK sends it from
  /// `_performApiRequest`, which the token refresh does not use). With [recaptcha], the request is
  /// one that reCAPTCHA Enterprise may protect for the email and password provider
  /// ([initializeRecaptchaConfig]).
  Future<Map<String, Object?>> _send(
    Uri url, {
    Map<String, Object?>? json,
    Map<String, String>? form,
    bool tenant = false,
    bool get = false,
    RecaptchaAction? recaptcha,
  }) async {
    // Before the first await (the App Check token): see [_used].
    _used = true;
    if (recaptcha != null && json != null) {
      return _recaptcha.sendEmailPassword(
        tenantId: this.tenantId,
        action: recaptcha,
        body: json,
        languageCode: languageCode,
        send: (Map<String, Object?> body) =>
            _send(url, json: body, tenant: tenant),
      );
    }
    final String? tenantId = this.tenantId;
    if (tenant &&
        json != null &&
        tenantId != null &&
        json['tenantId'] == null) {
      json = <String, Object?>{...json, 'tenantId': tenantId};
    }
    final Map<String, String> headers = await _additionalHeaders();
    final String? locale = languageCode;
    if ((json != null || get) && locale != null && locale.isNotEmpty) {
      headers['X-Firebase-Locale'] = locale;
    }
    final http.Response response;
    try {
      final http.Request request = http.Request(get ? 'GET' : 'POST', url);
      request.headers.addAll(headers);
      if (_apiKeyHeaders.isNotEmpty && url.host.endsWith('.googleapis.com')) {
        request
          // So that an API key limited to the app works.
          ..headers.addAll(_apiKeyHeaders)
          // The headers must not follow a redirect to another host.
          ..followRedirects = false;
      }
      request.headers['Content-Type'] = json != null || get
          ? 'application/json'
          : 'application/x-www-form-urlencoded';
      if (json != null && !get) {
        request.body = jsonEncode(json);
      } else if (form != null && !get) {
        request.bodyFields = form;
      }
      response = await _http
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw FirebaseAuthException(
        code: 'network-request-failed',
        message:
            'The request to the authentication service timed out after '
            '${_requestTimeout.inMilliseconds} ms.',
      );
    } on Object catch (_) {
      // The error of the HTTP client may quote the URL, which holds the API key.
      throw const FirebaseAuthException(
        code: 'network-request-failed',
        message:
            'The request to the authentication service failed (network error).',
      );
    }
    Object? body;
    try {
      body = jsonDecode(response.body);
    } on FormatException {
      body = null;
    }
    // Like _performFetchWithErrorHandling of the JS SDK: `needConfirmation` first, then an answer is a success
    // only when it is OK and has no `errorMessage` (signInWithIdp reports some errors with HTTP 200 and an
    // `errorMessage` next to the data of the account).
    final bool ok = response.statusCode == 200;
    if (body is Map<String, Object?>) {
      if (body.containsKey('needConfirmation')) {
        throw FirebaseAuthException.needConfirmation(
          body,
          httpStatus: response.statusCode,
        );
      }
      if (ok && !body.containsKey('errorMessage')) {
        return body;
      }
    }
    throw exceptionFromJsonError(response.statusCode, body);
  }

  Future<UserCredential> _signIn(
    String method,
    Map<String, Object?> request, {
    RecaptchaAction? recaptcha,
  }) async {
    _checkNotDisposed();
    final int attempt = ++_signInAttempt;
    final Map<String, Object?> response = await _send(
      _identityToolkit(method),
      json: request,
      tenant: true,
      recaptcha: recaptcha,
    );
    return _completeSignIn(response, attempt);
  }

  static const FirebaseAuthException _overtaken = FirebaseAuthException(
    code: 'cancelled',
    message: 'The operation was overtaken by another sign-in or a sign-out.',
  );

  /// Makes the user of a sign-in [response] the current user, like `UserCredentialImpl._fromIdTokenResponse` and
  /// `_updateCurrentUser` of the JS SDK: the account is read (`accounts:lookup`) first, so that the user is
  /// complete when it is announced.
  Future<UserCredential> _completeSignIn(
    Map<String, Object?> response,
    int attempt,
  ) async {
    // Finishing with a second factor is a sign-in of its own: it overtakes the sign-ins started before it, and
    // is overtaken by those started while its request is in flight.
    _throwIfSecondFactorRequired(
      response,
      finish: (Future<Map<String, Object?>> finalized) async {
        final int attempt = ++_signInAttempt;
        return _completeSignIn(await finalized, attempt);
      },
    );
    final Object? idToken = response['idToken'];
    final Object? refreshToken = response['refreshToken'];
    if (idToken is! String || refreshToken is! String) {
      throw const FirebaseAuthException(
        code: 'internal-error',
        message: 'The authentication service did not return tokens.',
      );
    }
    _checkNotDisposed();
    if (attempt != _signInAttempt) {
      // Another sign-in or a sign-out started meanwhile and wins.
      throw _overtaken;
    }
    final IdTokenResult token = IdTokenResult(idToken);
    final Object? localId = response['localId'];
    final Object? uid = localId is String
        ? localId
        : token.claims['user_id'] ?? token.claims['sub'];
    if (uid is! String) {
      throw const FirebaseAuthException(
        code: 'internal-error',
        message:
            'The authentication service did not return the id of the user.',
      );
    }
    final Map<String, Object?> account = await _lookup(idToken);
    _checkNotDisposed();
    if (attempt != _signInAttempt) {
      throw _overtaken;
    }
    User user = userFromAccount(
      account,
      User(uid: uid, isAnonymous: token.signInProvider == 'anonymous'),
    );
    if (user.tenantId == null) {
      final Object? firebase = token.claims['firebase'];
      final Object? tenant = firebase is Map ? firebase['tenant'] : null;
      if (tenant is String && tenant.isNotEmpty) {
        user = copyUser(user, tenantId: tenant);
      }
    }
    _checkTenant(user);
    await _runBeforeStateCallbacks(user);
    _checkNotDisposed();
    if (attempt != _signInAttempt) {
      throw _overtaken;
    }
    // The backend the request of this sign-in went to: resolving its URL fixed the configuration ([_used]).
    final _Session session = _Session(
      user,
      refreshToken,
      idToken,
      _expiry(token, response['expiresIn']),
      backend: _backend,
    );
    final int generation = await _installSession(session);
    // Disposed, or no longer current, while the session was stored: its write was dropped.
    _checkNotDisposed();
    if (generation != _generation) {
      // Signed out (or the session ended) while the session was stored.
      throw _overtaken;
    }
    await _letListenersReact();
    return _result(response, session.user, OperationType.signIn);
  }

  /// Like `_performSignInRequest` of the JS SDK: a sign-in answer with an `mfaPendingCredential` (and no tokens)
  /// means that the account has a second factor. [finish] completes the operation with the answer of
  /// `mfaSignIn:finalize` merged into [response] (`MultiFactorResolverImpl._fromError` of the JS SDK), which it gets
  /// while the request is in flight; without it the exception has no resolver.
  void _throwIfSecondFactorRequired(
    Map<String, Object?> response, {
    Future<UserCredential> Function(Future<Map<String, Object?>> response)?
    finish,
  }) {
    final FirebaseAuthMultiFactorException? error =
        FirebaseAuthMultiFactorException.fromResponse(
          response,
          httpStatus: 200,
        );
    if (error == null) {
      return;
    }
    if (finish == null) {
      throw error;
    }
    throw FirebaseAuthMultiFactorException(
      pendingCredential: error.pendingCredential,
      hints: error.hints,
      message: error.message,
      httpStatus: error.httpStatus,
      resolver: _resolverFor(error, response, finish),
    );
  }

  /// The resolver of the second-factor challenge [error] of the sign-in answer [response]: each way
  /// to finish calls `mfaSignIn:finalize` and hands its answer, merged into [response]
  /// (`MultiFactorResolverImpl._fromError` of the JS SDK), to [finish].
  MultiFactorResolver _resolverFor(
    FirebaseAuthMultiFactorException error,
    Map<String, Object?> response,
    Future<UserCredential> Function(Future<Map<String, Object?>> response)
    finish,
  ) {
    // The pending credential belongs to the tenant of the first factor.
    final String? tenant = tenantId;
    Future<UserCredential> finishWith(Future<Map<String, Object?>> finalized) =>
        finish(
          finalized.then(
            (Map<String, Object?> answer) => <String, Object?>{
              for (final MapEntry<String, Object?> entry in response.entries)
                if (entry.key != 'mfaPendingCredential' &&
                    entry.key != 'mfaInfo')
                  entry.key: entry.value,
              'idToken': answer['idToken'],
              'refreshToken': answer['refreshToken'],
            },
          ),
        );
    return createMultiFactorResolver(
      error.hints,
      pendingCredential: error.pendingCredential,
      named: _named,
      resolveTotp: (String pending, String enrollmentId, String code) {
        _checkNotDisposed();
        return finishWith(
          _multiFactor.finalizeTotpSignIn(
            pendingCredential: pending,
            enrollmentId: enrollmentId,
            code: code,
            tenantId: tenant,
          ),
        );
      },
      startPhone:
          (
            String pending,
            String enrollmentId,
            AppVerification appVerification,
          ) =>
              _startPhoneSignIn(pending, enrollmentId, appVerification, tenant),
      resolvePhone: (String pending, PhoneAuthCredential credential) {
        _checkNotDisposed();
        final (String verificationId, String code) = _checkPhoneCredential(
          credential,
        );
        return _withoutSecretsOf(
          credential,
          () => finishWith(
            _multiFactor.finalizePhoneSignIn(
              pendingCredential: pending,
              sessionInfo: verificationId,
              code: code,
              tenantId: tenant,
            ),
          ),
        );
      },
    );
  }

  /// `mfaSignIn:start` for the SMS factor [enrollmentId] of the pending sign-in [pending]: sends
  /// the SMS and returns the verification id.
  Future<String> _startPhoneSignIn(
    String pending,
    String enrollmentId,
    AppVerification appVerification,
    String? tenant,
  ) async {
    _checkNotDisposed();
    final List<String?> secrets = <String?>[];
    return _withoutPhoneSecrets(
      secrets,
      () => _withProof(
        appVerification,
        RecaptchaAction.mfaSmsSignIn,
        secrets,
        tenant,
        (Map<String, Object?> proof) async {
          final Map<String, Object?> response = await _multiFactor
              .startPhoneSignIn(
                pendingCredential: pending,
                enrollmentId: enrollmentId,
                appVerification: proof,
                tenantId: tenant,
              );
          final String verificationId = _sessionInfoOf(
            _fieldOf(response['phoneResponseInfo'], 'sessionInfo'),
          );
          secrets.add(verificationId);
          return verificationId;
        },
      ),
    );
  }

  /// The value of [key] in [object] when it is a JSON object, else null.
  static Object? _fieldOf(Object? object, String key) =>
      object is Map<String, Object?> ? object[key] : null;

  /// The standard lifetime of an ID token. It replaces a lifetime from the backend that is out of range.
  static const Duration _standardTokenLifetime = Duration(hours: 1);

  /// The longest accepted token lifetime, and the longest delay of the proactive refresh (`AuthTokenLifetime` of
  /// the iOS SDK).
  static const Duration _maximumTokenLifetime = Duration(hours: 24);

  /// The expiry of an ID token: its `exp` claim, or now plus the `expiresIn` seconds of the response. Like
  /// `AuthTokenLifetime` of the iOS SDK, a lifetime outside of (0, 24 h], missing or not a number is one hour,
  /// and an `exp` more than 24 h ahead is not trusted.
  DateTime _expiry(IdTokenResult token, Object? expiresIn) {
    final DateTime now = _clock();
    if (token.claims['exp'] is num &&
        !token.expirationTimestamp.isAfter(now.add(_maximumTokenLifetime))) {
      return token.expirationTimestamp;
    }
    final double? seconds = double.tryParse('$expiresIn');
    if (seconds == null ||
        !seconds.isFinite ||
        seconds <= 0 ||
        seconds > _maximumTokenLifetime.inSeconds) {
      return now.add(_standardTokenLifetime);
    }
    return now.add(Duration(milliseconds: (seconds * 1000).round()));
  }

  /// Exchanges the refresh token for a new ID token. One request at a time for a session. Completes with null
  /// when the session changed while the request was in flight (the token then belongs to the previous session and
  /// is dropped).
  ///
  /// A caller joins the request in flight only when it is of the current session. That of an earlier session can
  /// stay in flight long after that session ended (its forced sign-out waits for a move under way), and the next
  /// user would get its result: the `user-token-expired` of somebody else.
  Future<String?> _refresh() {
    final Future<String?>? running = _refreshing;
    if (running != null && _refreshingGeneration == _generation) {
      return running;
    }
    _refreshingGeneration = _generation;
    late final Future<String?> mine;
    mine = _doRefresh().whenComplete(() {
      if (identical(_refreshing, mine)) {
        _refreshing = null;
      }
    });
    return _refreshing = mine;
  }

  /// The session count ([_generation]) when [_refreshing] was started.
  int _refreshingGeneration = -1;

  Future<String?> _doRefresh() async {
    final _Session session = _session!;
    final int generation = _generation;
    _used = true;
    // The one place a refresh token leaves the process, checked in the step that builds the URL. The other rules
    // (the stored backend, [updateCurrentUser], [useAuthEmulator]) keep a session of another backend out of this
    // instance; if one is here all the same, it is dropped from memory and its token goes nowhere. The stored
    // value is not touched: it may be the session of the other backend.
    if (session.backend != _backend) {
      _signOutFromStorage();
      throw const FirebaseAuthException(
        code: 'internal-error',
        message:
            'The session was issued by another backend than the one this FirebaseAuth talks to; the user was '
            'signed out of this instance.',
      );
    }
    final Map<String, Object?> response;
    try {
      response = await _send(
        _secureToken,
        form: <String, String>{
          'grant_type': 'refresh_token',
          'refresh_token': session.refreshToken,
        },
      );
    } on FirebaseAuthException catch (e) {
      if (e.invalidatesSession && generation == _generation) {
        await _clearSessionForced();
      }
      rethrow;
    }
    final Object? idToken = response['id_token'];
    final Object? refreshToken = response['refresh_token'];
    if (idToken is! String) {
      throw const FirebaseAuthException(
        code: 'internal-error',
        message: 'The token service did not return an ID token.',
      );
    }
    if (generation != _generation) {
      return null;
    }
    final IdTokenResult token = IdTokenResult(idToken);
    final _Session refreshed = _Session(
      session.user,
      refreshToken is String ? refreshToken : session.refreshToken,
      idToken,
      _expiry(token, response['expires_in']),
      backend: session.backend,
    );
    await _setSession(
      refreshed,
      persist: refreshed.refreshToken != session.refreshToken,
      update: true,
      token: idToken,
    );
    if (generation != _generation) {
      return null;
    }
    _refreshFailures = 0;
    return idToken;
  }

  /// Installs the [session] of a new sign-in (or of [updateCurrentUser]) and stores it. The session count changes
  /// before the session is installed, so that no operation of the previous session writes into this one. Returns
  /// the count of this session.
  ///
  /// The session is shown and announced first ([_show]); a signed-in session without an ID token (a restored
  /// user given to [updateCurrentUser]) is announced with [tokenChangedPlaceholder].
  ///
  /// When the storage fails to write it, the user stays signed in: an older session in the item was deleted
  /// in the same turn of the lane ([_write]), the listeners get their turn ([_letListenersReact]: a write the
  /// application issues in its `catch` is queued behind Firestore's switch of the user), and a
  /// [FirebaseAuthSessionNotSavedException] is thrown with the stack trace of the error of the storage. Not
  /// when the session was overtaken or the instance disposed meanwhile: `cancelled`, or the disposed error, as
  /// after a write that worked.
  Future<int> _installSession(_Session session) async {
    final int generation = ++_generation;
    try {
      await _setSession(
        session,
        persist: true,
        install: true,
        user: true,
        token: session.idToken ?? tokenChangedPlaceholder,
        authState: true,
      );
    } on Object catch (error, stackTrace) {
      _checkNotDisposed();
      if (generation != _generation) {
        throw _overtaken;
      }
      await _letListenersReact();
      Error.throwWithStackTrace(
        FirebaseAuthSessionNotSavedException(
          user: session.user,
          storageError: error,
        ),
        stackTrace,
      );
    }
    return generation;
  }

  /// Makes [session] the current one and, when [persist] is set or an earlier write failed, stores it. The session
  /// changes in memory first, like `directlySetCurrentUser` of the JS SDK: the backend may already have replaced
  /// the refresh token, so the old session is not kept for a failed write. The error of the write is rethrown and
  /// the next session change (a token refresh, a reload, a sign-in) writes again.
  ///
  /// An [update] of the signed-in user's session in an [ObservableAuthStorage] is a conditional write
  /// ([ObservableAuthStorage.writeIf]): it is stored only over a session of the same user, and the look at the
  /// storage and the write are one step of the storage, so a sign-out or a sign-in of another tab cannot land in
  /// between and be written over. When it is not written, what the storage holds is taken over as a change
  /// reported by another tab is ([_adoptStored]): signed out, or the other user. A value this class did not
  /// write is neither written over nor taken over; the session stays in memory and is written at the next update.
  /// The one exception is a session that was never stored ([_installUnsaved]: its sign-in could not be written):
  /// the storage may still hold the previous user, so its update is written without a condition.
  ///
  /// A call that ends after [dispose] sets and writes nothing. When [session] is no longer the current one or the
  /// instance is disposed when the write has its turn, the newer operation owns the storage and [session] is not
  /// written; otherwise the old session would land after the sign-out's deletion (or over the new user) and the
  /// next [restore] would bring it back.
  ///
  /// The write itself waits in the lane of the storage key (see [_Lane]) and is dropped when, at its turn, the
  /// session count or the storage has changed (a later call writes then), or, for an [update], when the storage is
  /// known to hold the session of another user.
  ///
  /// [user], [token], [authState]: the events of the change (see [_show]). They are delivered before the storage
  /// is entered: before the write, and before the proactive refresh is
  /// scheduled. [install]: the write of a sign-in or [updateCurrentUser], which deletes an older session from the
  /// item when it fails (see [_write]).
  Future<void> _setSession(
    _Session session, {
    required bool persist,
    bool update = false,
    bool install = false,
    bool user = false,
    String? token,
    bool authState = false,
  }) async {
    if (_closed) {
      // A call that was under way at dispose (a refresh that rotated the refresh token, for example). The
      // stored session may belong to a new instance by now, with another user: nothing is written.
      return;
    }
    if (!persist) {
      // A restored session: the storage holds it, so it is the one session this instance may have left there.
      // Before the events: a listener that switches to the emulator clears it again.
      _ownOn[_itemOf(_storage)] = <String>{session.user.uid};
    }
    if (!_show(session, user: user, token: token, authState: authState) ||
        !identical(session, _session)) {
      // No longer current; or a listener of the events changed the session (a switch to the emulator inside the
      // event of a restore), and that step owns the storage.
      return;
    }
    try {
      if (persist || _unsaved) {
        if (install) {
          // Until a write of it succeeds; also while this one is under way.
          _installUnsaved = true;
        }
        final AuthStorage storage = _storage;
        // Whether the write is conditional is decided at its turn in the lane ([_write]): an install write
        // ahead of it may land or fail before then.
        final bool observed = update && storage is ObservableAuthStorage;
        _unsaved = true;
        _Found? found;
        // A write dropped at its turn leaves _unsaved as it is: set by the newer call that won, else still true.
        if (await _writeStored(
              session,
              update: update,
              install: install,
              found: observed
                  ? (String? existing) => found = _Found(existing)
                  : null,
            ) &&
            identical(session, _session)) {
          _unsaved = false;
          _installUnsaved = false;
          _failedWrites.remove(_itemOf(_storage));
          // What the storage holds is known again.
          _restoreFailed = false;
        }
        final _Found? other = found;
        if (other != null &&
            !_disposed &&
            identical(storage, _storage) &&
            identical(session, _session)) {
          // Not written: the storage holds something else than a session of this user. One path for it and for a
          // change another tab reports, so the rule of an owed delete holds here too.
          await _adoptStored(storage, other.value);
        }
      }
    } finally {
      if (_tokenChanges.hasListener) {
        _scheduleProactiveRefresh();
      }
    }
  }

  /// Writes [session] (null: deletes the stored session) to [_storage] through [_write], and records the write in
  /// [_pendingWrite] until it has finished, so that [_adoptStoredSession] does not read the value
  /// this write replaces. Returns whether it wrote; the error of the write is returned to the caller.
  ///
  /// A session write is dropped at its turn when the session count or the storage changed since; with [update]
  /// also when the storage is known to hold another user. A delete ([ownerUid]: the user signed out) is dropped
  /// only when the storage is known to hold another user than [ownerUid].
  ///
  /// Either is dropped when it had to wait for the events to be delivered ([_atIdle]) and the session count
  /// changed in that time: a later step has shown its session, and its own storage call follows.
  ///
  /// [found] (an update in an [ObservableAuthStorage]): the write is conditional, see [_write].
  Future<bool> _writeStored(
    _Session? session, {
    bool update = false,
    bool install = false,
    String? ownerUid,
    void Function(String? existing)? found,
  }) {
    final Future<bool> write = session == null
        ? _write(
            _storage,
            null,
            owner: true,
            ownerUid: ownerUid,
            shown: _generation,
          )
        : _write(
            _storage,
            session,
            generation: _generation,
            owner: update,
            ownerUid: session.user.uid,
            deleteOlderOnFailure: install,
            found: found,
          );
    final Future<void>? earlier = _pendingWrite;
    late final Future<void> pending;
    pending =
        Future.wait<void>(<Future<void>>[
          ?earlier,
          write.then<void>((_) {}, onError: (Object _) {}),
        ]).then<void>((_) {
          if (identical(_pendingWrite, pending)) {
            _pendingWrite = null;
          }
        });
    _pendingWrite = pending;
    return write;
  }

  /// The stored item [storage] keeps the session in: the storage itself, or for a [FileAuthStorage] its file, so
  /// that two objects over one file are one item.
  static Object _itemOf(AuthStorage storage) => storage is FileAuthStorage
      ? 'file:${fileAuthStorageId(storage)}'
      : storage;

  /// Reads the stored session from [storage], in the lane of the storage key: after every write issued before.
  ///
  /// [generation] (the read of a [restore]): the session count when the read was issued. When a sign-out of this
  /// instance was issued while the storage was read (the count changed and nobody is signed in), the read does not
  /// tell the lane what the item holds, and the lane forgets what it knew about it: the delete of that sign-out
  /// is next in the lane, and what was read is what it is there to delete, whoever stored it. Decided here, inside
  /// the lane, because the delete has its turn before the caller of this read runs again.
  ///
  /// The same when a write of this instance's session to the item failed and nothing was stored since ([_unsaved]
  /// and [_failedWrites]): what the storage in use holds is then this instance's own older state, not the session
  /// of somebody else. Taught as "another user", it would make the lane drop the delete of the next sign-out and
  /// the write of the next update, and the older session would come back at the next start. Unknown counts as this
  /// instance's own, so both go ahead; the cost is that a session another live instance stored in the item
  /// meanwhile is written over or deleted too. It holds when it was so at either end of the read: a move that
  /// ends while the storage is read clears both and switches the storage, and what was read is still the older
  /// state that the move is about to delete.
  Future<String?> _read(AuthStorage storage, {int? generation}) {
    final _Lane lane = _Lane.of(_storageKey);
    final Object item = _itemOf(storage);
    final bool failedAtIssue =
        _unsaved &&
        _failedWrites.contains(item) &&
        identical(storage, _storage);
    return _atIdle(
      () => lane.run(() async {
        final String? stored;
        try {
          stored = await _readFrom(storage);
        } on Object {
          lane.forgetItem(item);
          rethrow;
        }
        if ((generation != null &&
                generation != _generation &&
                _session == null) ||
            // The session this instance holds in memory could not be stored: what was read is older than that.
            failedAtIssue ||
            (_unsaved &&
                _failedWrites.contains(item) &&
                identical(storage, _storage))) {
          lane.forgetItem(item);
        } else {
          lane.learn(
            item,
            _Stored.of(stored, _backend).session?.user.uid,
            written: false,
          );
        }
        return stored;
      }),
    );
  }

  /// Writes [session] to [storage], or deletes the stored session for null, in the lane of the storage key: the
  /// write starts after every read and write of this key that any instance in the process issued before, also one
  /// that was disposed since. What decides whether it is still wanted is checked when its turn comes, not when it
  /// is issued:
  /// * [generation] (a session write of the current storage): dropped when the session count changed (a later
  ///   sign-in or sign-out has issued its own write, or another tab's state was taken over) or [storage] is no
  ///   longer in use ([setStorage] moved the session). When such a write was made without [owner] (a sign-in: it
  ///   would have replaced whatever the item holds, whoever stored it), the lane forgets what it knows about the
  ///   item, also when the instance is disposed by then: the call that overtook the write (a sign-out) takes over
  ///   its right to replace the item, so its delete meets "unknown" and goes ahead, unless another instance reads
  ///   or writes the item in between;
  /// * [owner]: dropped when [storage] is known (from the last read or write of this key) to hold the session of a
  ///   user other than [ownerUid]: another instance has signed that user in since. A failed write leaves the
  ///   content unknown, and unknown counts as this instance's own, so a delete then goes ahead;
  /// * a session write (not a delete) is dropped when the instance is disposed or no longer current by then;
  /// * [owed] (the retry of an owed delete): dropped when nothing is owed for the item any more. A write of a
  ///   session to the item that succeeded while the retry waited (a move wrote there) has settled it, and the
  ///   retry would delete that session.
  ///
  /// A delete that fails is owed ([_owedDeletes]); a write that succeeds settles the owed delete of the item, and
  /// so does a delete dropped because of [owner], unless the item is known to hold the very session whose delete
  /// is owed. Returns whether it wrote.
  ///
  /// [shown] (the delete of a sign-out): the session count when the delete was asked for. The call enters the lane
  /// when no event is waiting to be delivered ([_atIdle]). When it had to wait for that and the count changed
  /// meanwhile and a user is signed in (a listener called back in, and a later step has shown its session), the
  /// delete is not made: the write of that later step owns the item. With nobody signed in the delete goes ahead
  /// (if in doubt, delete). A session write has the same check at its turn ([generation]).
  ///
  /// [deleteOlderOnFailure] (the write of a sign-in or of [updateCurrentUser]): when the write fails and the
  /// item is not known to hold a session of this user (it holds another user's, or what it holds is not known),
  /// the item is deleted in the same turn of the lane, as the `FallbackStorage` of `firebase_auth_dart_platform`
  /// does. Otherwise the next start, and the other tabs, would bring the previous user back, while this
  /// instance stays signed in as the new one. When that delete fails too it is owed like the delete of a
  /// [signOut]: the storage in use is skipped while a user is signed in ([_retryOwedDeletes]), and a later write
  /// of the session that succeeds settles it. The error thrown is that of the write.
  ///
  /// [found] (an update of the session in an [ObservableAuthStorage]): unless the session was never stored
  /// ([_installUnsaved] at the write's turn), the write is made with
  /// [ObservableAuthStorage.writeIf], only over a stored session of the same user. When the storage holds
  /// anything else (nothing, another user, a value this class did not write) nothing is written, [found] gets
  /// what it holds, and the call returns false. The lane then forgets the item, as after a read whose value may
  /// be taken over. A storage that fails counts as a failed write: nothing is concluded about what it holds.
  Future<bool> _write(
    AuthStorage storage,
    _Session? session, {
    int? generation,
    bool owner = false,
    String? ownerUid,
    bool owed = false,
    int? shown,
    bool deleteOlderOnFailure = false,
    void Function(String? existing)? found,
  }) {
    final _Lane lane = _Lane.of(_storageKey);
    final Object item = _itemOf(storage);
    final String? value = session == null
        ? null
        : encodeSession(
            session.user,
            session.refreshToken,
            backend: session.backend,
          );
    return _atIdle(() {
      // A defence: no caller reaches it today (a sign-out yields before another step can show a session).
      if (shown != null && shown != _generation && _session != null) {
        return Future<bool>.value(false);
      }
      return lane.run(() async {
        final bool overtaken =
            generation != null &&
            (generation != _generation || !identical(storage, _storage));
        if (overtaken && !owner) {
          // A sign-in's write, overtaken by a later call of this instance. It would have replaced whatever the item
          // holds, so what the lane knows no longer says whose the item is: unknown, and unknown counts as mine.
          // Before the disposed check: a sign-out issued before dispose() still deletes.
          lane.forgetItem(item);
        }
        if (session != null && _closed) {
          // Disposed, or no longer current, while the write waited: the session is not written. A delete still goes
          // ahead (if in doubt, delete).
          return false;
        }
        if (overtaken) {
          return false;
        }
        if (owed && !_owedDeletes.containsKey(item)) {
          // The retry of an owed delete, settled while it waited: a write of a session to the item succeeded (a
          // move wrote there), or another delete did.
          return false;
        }
        // After a session write of this instance to the item failed, what a read showed there may be this
        // instance's own older session, or the session of the failed write (it may have landed). So a read that
        // shows a user this instance may have left there ([_ownOn]) does not count as another's; a session that
        // a write stored there since does, and so does a read that shows any other user.
        final Set<String>? writtenOnly = _failedWrites.contains(item)
            ? (_ownOn[item] ?? const <String>{})
            : null;
        // A delete owed without a user (whatever was there was to go) is not given up for what a read showed: the
        // session read may be the very one the delete was for. Only a session written there since is another's.
        if (owner &&
            lane.holdsOther(
              item,
              ownerUid,
              writtenOnly: writtenOnly,
              readCounts: !(owed && ownerUid == null),
            )) {
          final String? owedUid = _owedDeletes[item]?.$2;
          if (owedUid == null || lane.holdsOther(item, owedUid)) {
            // Not when the item is known to hold the very session whose delete is owed. (The fact counted
            // above, so it counts here without the set of own users.)
            _owedDeletes.remove(item);
          }
          // The item is known to hold a session this instance did not leave there: its own older sessions are
          // gone from it, and a later read that shows one of those users shows a session somebody else stored.
          _ownOn.remove(item);
          return false;
        }
        // What the item was known to hold before this write.
        final String? heldUid = lane.uidOf(item);
        final bool known = lane.knows(item);
        try {
          // Decided here, at the write's turn: a session that was never stored ([_installUnsaved], of this
          // session count: an overtaken write was dropped above) is written without a condition.
          if (found != null &&
              session != null &&
              !_installUnsaved &&
              storage is ObservableAuthStorage) {
            final String uid = session.user.uid;
            final String backend = _backend;
            _storageEntry('write');
            final ({bool written, String? existing}) result = await storage
                .writeIf(
                  _storageKey,
                  value!,
                  (String? existing) =>
                      _Stored.of(existing, backend).session?.user.uid == uid,
                );
            if (!result.written) {
              lane.forgetItem(item);
              if (identical(storage, _storage)) {
                _storageSeen = true;
              }
              found(result.existing);
              return false;
            }
          } else {
            await _writeTo(storage, value);
          }
        } on Object {
          lane.forgetItem(item);
          if (session == null) {
            _owedDeletes[item] = (storage, ownerUid);
            _changedSinceFailedDelete = false;
          } else {
            _failedWrites.add(item);
            (_ownOn[item] ??= <String>{}).add(session.user.uid);
            if (deleteOlderOnFailure &&
                !(known && heldUid == session.user.uid)) {
              // Also when the instance was disposed or the session overtaken during the write: nothing has had
              // a turn in the lane since, so what goes is the older session, or what the failed write left.
              try {
                await _writeTo(storage, null);
                lane.learn(item, null, written: true);
                _owedDeletes.remove(item);
                _failedWrites.remove(item);
                _ownOn.remove(item);
              } on Object {
                lane.forgetItem(item);
                // The user whose session it is, when that is known: a session another tab stores there later
                // for somebody else is then followed. Not known: whatever is there is to go.
                _owedDeletes[item] = (storage, heldUid);
                _changedSinceFailedDelete = false;
              }
            }
          }
          rethrow;
        }
        lane.learn(item, session?.user.uid, written: true);
        if (identical(storage, _storage)) {
          _storageSeen = true;
        }
        if (session != null &&
            generation != null &&
            generation == _generation &&
            identical(storage, _storage)) {
          // A session of the current sign-in is stored, also when a newer session object of it (a refresh, a
          // reload) is current by now: from here on its updates are conditional. Cleared here and not by the
          // caller, so that the next write in the lane already sees it.
          _installUnsaved = false;
        }
        _owedDeletes.remove(item);
        _failedWrites.remove(item);
        if (session == null) {
          _ownOn.remove(item);
        } else {
          _ownOn[item] = <String>{session.user.uid};
        }
        return true;
      });
    });
  }

  /// Looks at [storage] and deletes the session it holds when that is of one of [uids], in one turn of the
  /// lane, so that nothing comes between the look and the delete. Nothing is deleted when the storage is empty or
  /// holds another user's session or a value this class did not write (the session of another backend is one,
  /// see [_Stored]). A storage that cannot be read is emptied
  /// when [unreadable] (if in doubt, delete); otherwise it is left alone and the error of the read is thrown.
  /// Throws a [_LeftBehind] when the delete fails.
  ///
  /// Null [uids] (a move away from a storage this instance never looked at, with nobody signed in): the session
  /// of any user of this backend is deleted, unless the lane knows the storage to hold a session (another
  /// instance of this process has stored or read it since: it is that instance's, and nothing is read or
  /// deleted), as for the delete of a sign-out with nobody signed in.
  Future<void> _deleteIfOf(
    AuthStorage storage,
    Set<String>? uids, {
    required bool unreadable,
  }) {
    final _Lane lane = _Lane.of(_storageKey);
    final Object item = _itemOf(storage);
    return _atIdle(
      () => lane.run(() async {
        if (uids == null && lane.holdsOther(item, null)) {
          return;
        }
        String? found;
        try {
          final String? read = await _readFrom(storage);
          found = _Stored.of(read, _backend).session?.user.uid;
          lane.learn(item, found, written: false);
          if (found == null) {
            // Nothing is there: the write that failed did not land, or was deleted since.
            _failedWrites.remove(item);
            _ownOn.remove(item);
            return;
          }
          if (uids != null && !uids.contains(found)) {
            // Not what was just written. It may still be an older session of this instance (the mark of the failed
            // write stays), which the delete of the next sign-out or an owed delete removes. Whatever else this
            // instance may have left there is gone.
            if (_ownOn[item]?.contains(found) ?? false) {
              _ownOn[item] = <String>{found};
            } else {
              _ownOn.remove(item);
            }
            return;
          }
        } on Object {
          lane.forgetItem(item);
          if (!unreadable) {
            rethrow;
          }
        }
        try {
          await _writeTo(storage, null);
        } on Object catch (error) {
          lane.forgetItem(item);
          throw _LeftBehind(found, error);
        }
        lane.learn(item, null, written: true);
        _owedDeletes.remove(item);
        _failedWrites.remove(item);
        _ownOn.remove(item);
      }),
    );
  }

  /// Tries the deletes owed since a failed sign-out or move again, and throws the error of the first that fails
  /// again. The storage in use is skipped while a user is signed in: the session of that user replaces what it
  /// holds.
  Future<void> _retryOwedDeletes() async {
    for (final (AuthStorage storage, String? ownerUid)
        in _owedDeletes.values.toList()) {
      if (_closed) {
        return;
      }
      if (identical(storage, _storage) && _session != null) {
        continue;
      }
      await _write(storage, null, owner: true, ownerUid: ownerUid, owed: true);
      if (identical(storage, _storage) && _session == null) {
        _unsaved = false;
        _installUnsaved = false;
        _failedWrites.remove(_itemOf(_storage));
      }
    }
  }

  /// [_retryOwedDeletes] for a [signOut] that finds nobody signed in, after the writes of this instance that are
  /// still under way: the delete of another [signOut] issued just before may be among them, and it is owed only
  /// once it has failed. Without the wait this call would report a sign-out as done whose delete then fails.
  Future<void> _retryOwedAfterPendingWrites() async {
    for (
      Future<void>? pending = _pendingWrite;
      pending != null;
      pending = _pendingWrite
    ) {
      await pending;
    }
    // And after a move under way, which deletes the session that sign-out left in the storage it moves to.
    // Not awaited when there is none: an await is a step also without a future.
    final Future<void>? moving = _moving;
    if (moving != null) {
      await moving;
    }
    await _retryOwedDeletes();
  }

  /// Waits for the [restore] in progress, and for one started meanwhile; ignores its error.
  Future<void> _waitForRestore() async {
    for (
      Future<void>? restoring = _restoring;
      restoring != null;
      restoring = _restoring
    ) {
      await restoring.then<void>((_) {}, onError: (Object _) {});
      if (identical(restoring, _restoring)) {
        return;
      }
    }
  }

  /// Signs out: nobody is shown and the listeners are told ([_show]) before the delete of the stored session is
  /// issued, so the sign-out is in force before the storage is touched, whatever the storage then does.
  Future<void> _clearSession() async {
    final String? ownerUid = _session?.user.uid;
    _generation++;
    _installUnsaved = false;
    // Read before the events: a listener of the sign-out may dispose this instance, and the delete of the
    // session it was told is gone must be made all the same.
    final bool open = !_closed;
    _show(null, user: true, token: '', authState: true);
    _cancelProactiveRefresh();
    try {
      if (open) {
        // After dispose the stored session may belong to a new instance that restored it.
        _unsaved = true;
        await _writeStored(null, ownerUid: ownerUid);
        _restoreFailed = false;
      }
      _unsaved = false;
      _installUnsaved = false;
      _failedWrites.remove(_itemOf(_storage));
    } finally {
      // Signed out in memory even when the write failed, like `directlySetCurrentUser` of the JS SDK. The
      // listeners get their turn also then.
      await _letListenersReact();
    }
  }

  /// [_clearSession] for a sign-out the backend forced (the refresh token was revoked, the account disabled or
  /// deleted): the caller rethrows the error of the backend (`user-token-expired`, `user-disabled`, ...), which an
  /// app and a token consumer expect, so a storage that fails to delete the session does not replace it. The delete
  /// is owed like that of a failed [signOut], and [restore], [signOut] and [setStorage] try it again. Waits for a
  /// move under way, like [signOut].
  Future<void> _clearSessionForced() async {
    try {
      await _clearSession();
    } on Object catch (e) {
      // The type only: an error of a storage may quote what it holds.
      Log.w(
        'FirebaseAuth',
        'The storage failed to delete the session of a user the backend signed out: ${e.runtimeType}. The delete '
            'is tried again at the next signOut, setStorage or restore.',
      );
    }
    // As in [signOut]: a move under way deletes the session it has written to the storage it moves to, and the
    // call that reports the forced sign-out returns after that. A delete the move fails to make is owed.
    final Future<void>? moving = _moving;
    if (moving != null) {
      await moving;
    }
  }

  /// Follows the changes other tabs make to the session in [_storage] when it reports them
  /// ([ObservableAuthStorage]), and stops following the storage used before.
  void _followStorage() {
    final StreamSubscription<void>? previous = _storageChanges;
    _storageChanges = null;
    if (previous != null) {
      unawaited(previous.cancel());
    }
    // What the storage used before reported says nothing about this one.
    _changedSinceFailedDelete = false;
    final AuthStorage storage = _storage;
    if (storage is! ObservableAuthStorage || _disposed) {
      return;
    }
    try {
      _storageChanges = storage
          .changes(_storageKey)
          .listen(
            (_) => _onStoredSessionChanged(),
            onError: (Object error) => _logFollowError('report', error),
          );
    } on Object catch (e) {
      _logFollowError('watch', e);
    }
  }

  /// The type of [error] only: an error of a storage may quote what it read.
  static void _logFollowError(String step, Object error) => Log.w(
    'FirebaseAuth',
    'The storage failed to $step a change of the session made in another tab: ${error.runtimeType}',
  );

  void _onStoredSessionChanged() {
    _changedSinceFailedDelete = true;
    // A newer change reads at once, and the waits of the retry start over.
    _followRetry?.cancel();
    _followRetry = null;
    _followRetryDelay = _firstFollowRetry;
    _follow();
  }

  void _follow() {
    if (_following != null) {
      _followAgain = true;
      return;
    }
    _following = _followStoredSession().whenComplete(() => _following = null);
  }

  /// A read that fails is made again after 250 ms, then after twice as long each time, at most 30 s, until one
  /// succeeds, a newer change arrives or the instance is disposed: the storage reported the change once, and
  /// reports nothing more while nothing more changes.
  Future<void> _followStoredSession() async {
    bool readFailed;
    do {
      _followAgain = false;
      _followReadFailed = false;
      try {
        await _adoptStoredSession();
      } on Object catch (e) {
        _logFollowError('read', e);
      }
      readFailed = _followReadFailed;
    } while (_followAgain && !_disposed);
    if (_disposed || _followRetry != null) {
      return;
    }
    if (!readFailed) {
      _followRetryDelay = _firstFollowRetry;
      return;
    }
    final Duration delay = _followRetryDelay;
    _followRetryDelay = delay * 2 > _lastFollowRetry
        ? _lastFollowRetry
        : delay * 2;
    _followRetry = Timer(delay, () {
      _followRetry = null;
      if (!_disposed) {
        _follow();
      }
    });
  }

  /// Reads the session another tab stored and takes it over (the JS SDK's `_onStorageEvent`), after
  /// a [restore] in progress and the pending writes of this instance. A value this class did not
  /// write is ignored, as by [restore], and so is the session whose delete is owed since a failed
  /// [signOut] (the delete is tried again instead). A session of another user, or an empty storage that reported
  /// a change after the delete failed, settles the owed delete: a fresh sign-in of the same user elsewhere is
  /// followed from then on. When the session of this instance changes during the read,
  /// the value is dropped and read again (JS runs `_onStorageEvent` in `auth.queue` with the
  /// sign-ins and the sign-out for the same reason).
  Future<void> _adoptStoredSession() async {
    await _restoring?.then<void>((_) {}, onError: (Object _) {});
    // Until a write of this instance has finished, the storage may still hold the value it
    // replaces: a read now would take an older session for another tab's change.
    for (
      Future<void>? pending = _pendingWrite;
      pending != null;
      pending = _pendingWrite
    ) {
      await pending;
    }
    final AuthStorage storage = _storage;
    if (_disposed) {
      return;
    }
    final int generation = _generation;
    final _Session? before = _session;
    // Not in the lane: this tab's pending writes were awaited above, and a change made meanwhile is caught by the
    // checks below (the read is dropped and made again).
    final String? stored;
    try {
      stored = await _atIdle(() async => _readFrom(storage));
    } on Object {
      _followReadFailed = true;
      rethrow;
    } finally {
      _Lane.of(_storageKey).forgetItem(_itemOf(storage));
    }
    if (_disposed || !identical(storage, _storage)) {
      return;
    }
    if (generation != _generation || !identical(before, _session)) {
      // A sign-in, sign-out or token change of this instance ran during the read: what was read may
      // be older than its write. Read again, behind that write.
      _followAgain = true;
      return;
    }
    await _adoptStored(storage, stored);
  }

  /// Takes over [stored], which [storage] (the one in use) holds now: read after a change another tab reported,
  /// or found by an update that was not written over it ([_setSession]). See [_adoptStoredSession] for what is
  /// taken over and what is not.
  Future<void> _adoptStored(AuthStorage storage, String? stored) async {
    final _Session? current = _session;
    if (current != null &&
        stored ==
            encodeSession(
              current.user,
              current.refreshToken,
              backend: current.backend,
            )) {
      // The storage holds this instance's own session.
      _unsaved = false;
      _installUnsaved = false;
      _failedWrites.remove(_itemOf(_storage));
      return;
    }
    final _Stored read = _Stored.of(stored, _backend);
    final (AuthStorage, String?)? owed = _owedDeletes[_itemOf(storage)];
    final String? storedUid = read.session?.user.uid;
    if (owed != null &&
        storedUid != null &&
        (owed.$2 == null || owed.$2 == storedUid)) {
      // The session a failed sign-out left in the storage: its delete is owed, so it is never taken back, whatever
      // tab reported a change. With nobody signed in the delete is tried again; its error is logged by the caller.
      if (current == null) {
        await _retryOwedDeletes();
      }
      return;
    }
    if (!read.foreign) {
      if (owed != null && (storedUid != null || _changedSinceFailedDelete)) {
        // The storage no longer holds the session whose delete is owed, so nothing is left to delete or to refuse:
        // * it holds the session of another user, whose write replaced the owed one. With an owed user that is
        //   not known this is never reached (any stored session is skipped above);
        // * it is empty (another tab signed out), and it reported a change after the delete last failed. Without
        //   that change the entry is kept, and the next signOut settles it: the "nothing" may be the answer of a
        //   storage that keeps the sessions in memory since a write failed, while the storage behind it still
        //   holds the session (see [_changedSinceFailedDelete]).
        _owedDeletes.remove(_itemOf(storage));
      }
      _applyStoredSession(read.session);
    }
  }

  /// Makes the session another tab stored the current one, without writing it back: signed out for
  /// null, the tokens and data of the same user, or another user. The stored state is the newest,
  /// so a session whose write failed here ([_unsaved]) is not written again.
  void _applyStoredSession(
    ({User user, String refreshToken, String backend})? stored,
  ) {
    _unsaved = false;
    _installUnsaved = false;
    _failedWrites.remove(_itemOf(_storage));
    final _Session? current = _session;
    if (stored == null) {
      if (current != null) {
        _signOutFromStorage();
      }
      return;
    }
    if (current != null && current.user.uid == stored.user.uid) {
      // The ID token stays: it belongs to the same user and is valid until it expires. The next
      // refresh uses the stored refresh token.
      final _Session session = _Session(
        stored.user,
        stored.refreshToken,
        current.idToken,
        current.expiry,
        backend: stored.backend,
      );
      // Neither the uid nor the ID token changes: no token event.
      _show(session, user: stored.user != current.user);
      return;
    }
    _switchToStoredUser(stored.user, stored.refreshToken, stored.backend);
  }

  void _signOutFromStorage() {
    _generation++;
    _show(null, user: true, token: '', authState: true);
    _cancelProactiveRefresh();
  }

  /// Like [restore], for a user signed in by another tab; the ID token comes with the first
  /// refresh, so the token listeners get [tokenChangedPlaceholder], as after [updateCurrentUser] with a
  /// restored user.
  void _switchToStoredUser(User user, String refreshToken, String backend) {
    _generation++;
    final _Session session = _Session(
      user,
      refreshToken,
      null,
      null,
      backend: backend,
    );
    // Set, not added: the storage holds this session, so an older session of this instance is gone from it.
    _ownOn[_itemOf(_storage)] = <String>{user.uid};
    _refreshFailures = 0;
    _show(session, user: true, token: tokenChangedPlaceholder, authState: true);
    // After the events, and for the session there is now.
    _cancelProactiveRefresh();
    if (_tokenChanges.hasListener) {
      _scheduleProactiveRefresh();
    }
  }

  /// The last look of a move ([setStorage]) at the storage it leaves, after [session] was written to the new
  /// one: whether the stored session is no longer this user's because another tab signed out or signed in
  /// another user. That state is taken over then. A storage that cannot be read, or holds a value this class did
  /// not write, changes nothing.
  ///
  /// The read runs in the lane of the storage key, so that a [signOut] issued meanwhile deletes after it. It
  /// teaches the lane nothing, and makes the lane forget the item it read, and no other: it may take over what
  /// another tab stored there, so what the lane last read or wrote there may be older. What the lane knows about
  /// another item of the key (the storage the move has just written to) stays.
  Future<bool> _replacedElsewhere(_Session session) async {
    final AuthStorage storage = _storage;
    if (storage is! ObservableAuthStorage) {
      return false;
    }
    final String? stored;
    try {
      stored = await _atIdle(
        () => _Lane.of(_storageKey).run(() async => _readFrom(storage)),
      );
    } on Object {
      return false;
    } finally {
      _Lane.of(_storageKey).forgetItem(_itemOf(storage));
    }
    if (_disposed ||
        !identical(storage, _storage) ||
        !identical(session, _session)) {
      return false;
    }
    final _Stored read = _Stored.of(stored, _backend);
    if (read.foreign || read.session?.user.uid == session.user.uid) {
      return false;
    }
    _applyStoredSession(read.session);
    return true;
  }

  /// [changes], preceded by the current user once [authStateReady] completes, unless a change came first.
  Stream<User?> _startingWithCurrentUser(
    Stream<User?> changes,
  ) => Stream<User?>.multi((MultiStreamController<User?> controller) {
    bool emitted = false;
    void emitCurrent() {
      if (!emitted && !controller.isClosed) {
        emitted = true;
        // Through the checked getter: a client that is no longer current gives null.
        controller.add(currentUser);
      }
    }

    final StreamSubscription<User?> subscription = changes.listen(
      (User? user) {
        emitted = true;
        controller.add(user);
      },
      onDone: () {
        // A listener of a closed instance still gets its first event (null) before the end.
        emitCurrent();
        controller.close();
      },
    );
    controller.onCancel = subscription.cancel;

    // The restore in progress, and one that a [useAuthEmulator] starts meanwhile: the first event is the user of
    // the backend the instance ends on, not the "nobody" between the two restores.
    _waitForRestore().then<void>((_) => emitCurrent());
  });

  /// Like `_updateCurrentUser` of the JS SDK: the user of a sign-in must belong to [tenantId].
  void _checkTenant(User user) {
    if (user.tenantId != tenantId) {
      throw const FirebaseAuthException(
        code: 'tenant-id-mismatch',
        message:
            "The provided tenant ID does not match the Auth instance's tenant ID.",
      );
    }
  }

  /// Runs the [beforeAuthStateChanged] callbacks for [next] (`AuthMiddlewareQueue.runMiddleware` of the JS SDK).
  Future<void> _runBeforeStateCallbacks(User? next) async {
    final List<void Function()> onAbort = <void Function()>[];
    for (final _BeforeStateCallback entry in List<_BeforeStateCallback>.of(
      _beforeStateCallbacks,
    )) {
      try {
        await entry.callback(next);
      } on Object catch (e) {
        for (final void Function() abort in onAbort.reversed) {
          try {
            abort();
          } on Object {
            // Like the JS SDK: an onAbort that throws does not stop the others.
          }
        }
        throw FirebaseAuthException(
          code: 'login-blocked',
          message:
              'Login blocked by user-provided method: ${e is FirebaseException ? e.message : e}',
        );
      }
      final void Function()? abort = entry.onAbort;
      if (abort != null) {
        onAbort.add(abort);
      }
    }
  }

  /// Gives the listeners of the token (and whatever they forward the change to) a turn of the event loop before a
  /// sign-in or sign-out call completes. Firestore queues the switch of the user when it hears about it; a write
  /// that the application issues right after `await signIn...()` must be queued behind that switch, or it would
  /// be recorded for the previous user.
  Future<void> _letListenersReact() => Future<void>.delayed(Duration.zero);

  /// While somebody follows the token, it is refreshed ahead of its expiry, so that a long-lived stream never
  /// holds an expired token.
  void _scheduleProactiveRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    final _Session? session = _session;
    if (session == null || _disposed) {
      return;
    }
    final DateTime? expiry = session.expiry;
    Duration delay = expiry == null
        ? Duration.zero
        : expiry.subtract(refreshBefore).difference(_clock());
    if (_refreshFailures > 0) {
      // After a failed attempt: 30 s, 1 min, 2 min, ... up to 16 min.
      final int exponent = _refreshFailures > 6 ? 5 : _refreshFailures - 1;
      final Duration backoff = Duration(seconds: 30 * (1 << exponent));
      delay = delay > backoff ? delay : backoff;
    }
    // Like `boundedRefreshDelay` of the iOS SDK: a delay beyond the longest token lifetime comes from an expiry
    // that is out of range, and refreshes right away.
    if (delay.isNegative || delay > _maximumTokenLifetime) {
      delay = Duration.zero;
    }
    _refreshTimer = _createTimer(delay, () {
      _refreshTimer = null;
      if (_session == null || _disposed || !_tokenChanges.hasListener) {
        return;
      }
      _refresh().then<void>(
        (String? _) {},
        onError: (Object error) {
          // Any error but the end of the session (a network error, a failing storage, ...) is retried later.
          final bool sessionEnded =
              error is FirebaseAuthException && error.invalidatesSession;
          if (!sessionEnded &&
              _session != null &&
              !_disposed &&
              _tokenChanges.hasListener) {
            _refreshFailures++;
            _scheduleProactiveRefresh();
          }
        },
      );
    });
  }

  void _cancelProactiveRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  /// Runs [body], an operation of the public API, and gives every [FirebaseAuthException] it throws the name of
  /// [app] ([FirebaseAuthException.appName], the JS SDK's `customData.appName`). Without an app (an instance made
  /// with the constructor) [body] runs as it is, with its own timing; an error that has a name already passes
  /// unchanged.
  Future<T> _named<T>(Future<T> Function() body) {
    if (_app == null) {
      return body();
    }
    FirebaseAuthException named(FirebaseAuthException error) {
      final String? name = _app?.name;
      return name == null || error.appName != null
          ? error
          : withAppName(error, name);
    }

    try {
      return body().onError<FirebaseAuthException>(
        (FirebaseAuthException error, StackTrace stackTrace) =>
            Error.throwWithStackTrace(named(error), stackTrace),
      );
    } on FirebaseAuthException catch (error, stackTrace) {
      Error.throwWithStackTrace(named(error), stackTrace);
    }
  }

  void _checkNotDisposed() {
    if (_closed) {
      throw FirebaseAuthDisposedError();
    }
  }

  /// Whether the instance is disposed, or no longer current: the first `false` (or throw) of [_isCurrent] marks the
  /// instance disposed at once, so this call already answers true, and finishes [dispose] in a microtask.
  /// [_disposed] is tested first and latches the answer: `isCurrent` is not asked again, also not by a listener of
  /// the sign-out event that [dispose] emits synchronously.
  bool get _closed {
    if (_disposed) {
      return true;
    }
    final bool Function()? isCurrent = _isCurrent;
    if (isCurrent == null) {
      return false;
    }
    bool current;
    try {
      current = isCurrent();
    } on Object {
      current = false;
    }
    if (current || _disposed) {
      return _disposed;
    }
    // Marked disposed now; the sign-out event and the closing of the streams follow in a microtask: this read
    // comes from inside a getter, which must not run listeners.
    _close(later: true);
    return true;
  }

  /// When the proactive refresh is due, for tests.
  @visibleForTesting
  bool get hasRefreshTimer => _refreshTimer != null;
}

/// The request of a credential: the Identity Toolkit method, the body, and whether the tenant goes in it.
class _CredentialRequest {
  _CredentialRequest(
    this.method,
    this.body, {
    this.tenant = true,
    this.recaptcha,
  });

  final String method;
  final Map<String, Object?> body;
  final bool tenant;

  /// The reCAPTCHA Enterprise action of a password request, else null.
  final RecaptchaAction? recaptcha;
}

class _BeforeStateCallback {
  _BeforeStateCallback(this.callback, this.onAbort);

  final FutureOr<void> Function(User? user) callback;
  final void Function()? onAbort;
}

class _Session {
  const _Session(
    this.user,
    this.refreshToken,
    this.idToken,
    this.expiry, {
    required this.backend,
  });

  final User user;
  final String refreshToken;

  /// The backend that issued the session: `productionBackend`, or the origin of an Auth emulator. That of the
  /// request of the sign-in; copied by a token refresh and an update of the user; for a restored or taken-over
  /// session the one that was stored with it, after it was compared with the backend of the instance.
  final String backend;

  /// Null after [FirebaseAuth.restore], until the first refresh.
  final String? idToken;
  final DateTime? expiry;
}

/// A value read from the storage: the [session] in it (null for none), or [foreign] when this class
/// did not write it or it is the session of another backend than the one of the instance that reads.
class _Stored {
  _Stored(this.session, {required this.foreign});

  /// [backend]: that of the reading instance, read after the storage has answered. The session of another
  /// backend is treated exactly like a value this class did not write: never loaded, never deleted by a sign-out
  /// with nobody signed in, written over by a later sign-in.
  factory _Stored.of(String? stored, String backend) {
    if (stored == null) {
      return _Stored(null, foreign: false);
    }
    final ({User user, String refreshToken, String backend})? session =
        decodeSession(stored);
    return session == null || session.backend != backend
        ? _Stored(null, foreign: true)
        : _Stored(session, foreign: false);
  }

  final ({User user, String refreshToken, String backend})? session;
  final bool foreign;
}

/// The order of the storage calls of every [FirebaseAuth] in the process (an isolate) on one storage key:
/// first in, first out, whatever storage object they go through. So a write that an instance issued before its
/// `dispose()` lands before anything a later instance on the same key reads or writes, also when each instance has
/// its own wrapper over one stored item (the `FallbackStorage` of `firebase_auth_dart_platform`, a new object of a
/// storage factory). Keyed by the key alone, not by the item: two storages with the same key wait for each other,
/// which is slower but never out of order.
///
/// It also remembers which user the item it last read or wrote holds, so that a sign-out or an update of one
/// instance does not touch the session another live instance has stored since. It records the user, not the
/// instance that stored the session. What it knows is dropped ([forgetItem]) when a sign-in's write is overtaken
/// by a later call of its instance, and not learnt from a restore read that a sign-out overtook: in both cases
/// the delete behind it is meant for whatever the item holds.
class _Lane {
  static final Map<String, _Lane> _lanes = <String, _Lane>{};

  static _Lane of(String key) => _lanes.putIfAbsent(key, _Lane.new);

  Future<void> _tail = Future<void>.value();

  /// The calls issued and not yet finished.
  int _pending = 0;

  /// What each item is known to hold; no entry when it is not known. A storage object is held weakly (an
  /// instance that is gone takes its entry along), a file by its id.
  final Expando<_Held> _objects = Expando<_Held>();
  final Map<String, _Held> _files = <String, _Held>{};

  _Held? _held(Object item) => item is String ? _files[item] : _objects[item];

  /// Whether what [item] holds is known.
  bool knows(Object item) => _held(item) != null;

  /// The user whose session [item] is known to hold; null when it holds none, or when that is not known
  /// ([knows]).
  String? uidOf(Object item) => _held(item)?.uid;

  /// Runs [call] after the calls issued before it have finished (successfully or not). A call that never finishes
  /// holds up the key for good.
  ///
  /// With none pending, [call] starts at once, in the same microtask: the storage is called as early as without the
  /// lane (a storage may hand out a future made before the call, whose error would otherwise be reported as
  /// unhandled before anybody listens to it).
  Future<T> run<T>(Future<T> Function() call) {
    final Future<T> result = _pending == 0
        ? Future<T>.sync(call)
        : _tail.then((_) => call());
    _pending++;
    _tail = result
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _pending--);
    return result;
  }

  /// After a read or a successful write: [item] holds the session of [uid] (null: none, or a value this class
  /// did not write). [written]: a write stored it there; false after a read.
  void learn(Object item, String? uid, {required bool written}) {
    final _Held? known = _held(item);
    final _Held held = _Held(
      uid,
      written: written || (known != null && known.written && known.uid == uid),
    );
    if (item is String) {
      _files[item] = held;
    } else {
      _objects[item] = held;
    }
  }

  /// After a failed call on [item] (its content may have changed, or not), or when what is known about it no
  /// longer says whose it is. What is known about another item stays.
  void forgetItem(Object item) {
    if (item is String) {
      _files.remove(item);
    } else {
      _objects[item] = null;
    }
  }

  /// Whether [item] is known to hold the session of a user other than [uid]. With [writtenOnly], only when a
  /// write stored that session there, or a read showed a user not in that set. Without [readCounts], only when
  /// a write stored it: what a read showed does not count at all.
  bool holdsOther(
    Object item,
    String? uid, {
    Set<String>? writtenOnly,
    bool readCounts = true,
  }) {
    final _Held? held = _held(item);
    return held != null &&
        held.uid != null &&
        held.uid != uid &&
        (held.written ||
            (readCounts &&
                (writtenOnly == null || !writtenOnly.contains(held.uid))));
  }
}

/// What the lane knows about one item: the user whose session it holds, and whether a write put it there.
class _Held {
  _Held(this.uid, {required this.written});

  final String? uid;
  final bool written;
}

/// A delete of [FirebaseAuth]'s `_deleteIfOf` that failed: the user whose session was seen there (null when
/// the storage could not be read) and the error of the storage.
class _LeftBehind implements Exception {
  _LeftBehind(this.uid, this.error);

  final String? uid;
  final Object error;
}

/// The error of the account read after a change of the account: [FirebaseAuth]'s `_forUser` rethrows it
/// without sending the change again.
class _ChangeDone implements Exception {
  _ChangeDone(this.error);

  final FirebaseAuthException error;
}

/// What an update that was not written found in the storage (null: nothing).
class _Found {
  _Found(this.value);

  final String? value;
}
