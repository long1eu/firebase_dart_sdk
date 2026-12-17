/// An implementation of FlutterFire's Firebase Auth platform interface on top
/// of the pure-Dart client `firebase_auth_providers_dart`.
///
/// An app keeps the official `firebase_auth` API
/// (`FirebaseAuth.instance.signInWithEmailAndPassword(...)`), and
/// `FirebaseAuth` of `firebase_auth_providers_dart` does the work
/// underneath, over the Firebase Auth REST API:
///
/// * On Linux, where neither `firebase_auth` nor `firebase_core` has an
///   implementation, adding this package is enough: Flutter calls
///   [FirebaseAuthDart.registerWith] before `main`.
/// * On Windows and macOS, the same when the app lists this package as a
///   direct dependency: it replaces FlutterFire's native `firebase_auth`
///   plugin, which should leave the build (proven on Windows only; not
///   yet run on macOS). `firebase_core` stays native.
/// * On Android, iOS and the web, call [FirebaseAuthDart.use] at the start of
///   `main`, before the first use of Firebase, to replace the official
///   implementation.
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   FirebaseAuthDart.use();
///   await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
///   await FirebaseAuth.instance.signInAnonymously();
/// }
/// ```
///
/// @docImport 'src/storage.dart';
library;

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_app_identity/flutterfire.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show
        AppVerification,
        FirebaseAuth,
        InMemoryAuthStorage,
        OAuthLoopbackProvider,
        RecaptchaEnterpriseVerification,
        SecurePresenter;
import 'package:firebase_core/firebase_core.dart';
import 'package:http/http.dart' as http;

import 'src/convert.dart' show guard, passwordValidationStatusOf;
import 'src/core.dart';
import 'src/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/src/phone.dart';

import 'src/multi_factor.dart';
import 'src/storage.dart' show runningUnderFlutterTest;

export 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show
        AppVerification,
        CallbackPresenter,
        ConsolePresenter,
        OAuthAuthorizationCode,
        OAuthCodeExchange,
        OAuthLoopbackProvider,
        RecaptchaClientType,
        RecaptchaEnterpriseRequest,
        RecaptchaEnterpriseVerification,
        SecurePresenter,
        SystemBrowserPresenter;
export 'package:secure_flow/secure_flow.dart'
    show InPageRecaptchaPresenter, RecaptchaFlow;

export 'src/convert.dart' show DartFirebaseAuthException;
export 'src/firebase_auth.dart'
    show AuthStorageFactory, DartFirebaseAuth, OAuthProvidersFactory;
export 'src/storage.dart' show defaultSessionFile;

/// Selects `firebase_auth_providers_dart` as the implementation of the official
/// `firebase_auth` package.
abstract final class FirebaseAuthDart {
  static DartFirebaseAuth? _registered;

  /// Whether [use] (or [registerWith]) made this package the Firebase Auth
  /// implementation, and nothing replaced it since.
  static bool get isRegistered {
    final DartFirebaseAuth? registered = _registered;
    return registered != null &&
        identical(FirebaseAuthPlatform.instance, registered);
  }

  /// Called by Flutter's plugin registrant on the platforms this package
  /// declares in its pubspec (Linux, macOS and Windows), before `main`
  /// runs. Same as [use]
  /// without arguments.
  ///
  /// Under `flutter test` (`FLUTTER_TEST` is set) it installs neither the
  /// Dart `firebase_core`, so that `setupFirebaseCoreMocks` keeps working, nor
  /// the default storage: each app keeps its session in memory, so that tests
  /// need no secure storage plugin. A test that wants either calls [use].
  static void registerWith() {
    if (runningUnderFlutterTest()) {
      use(
        storageFor: (FirebaseApp app) => InMemoryAuthStorage(),
        useDartCore: false,
      );
    } else {
      use();
    }
  }

  /// Makes `firebase_auth_providers_dart` the implementation of
  /// `firebase_auth` on any platform. Call it at the start of `main`, before
  /// `Firebase` or `FirebaseAuth` is used; calling it again changes the
  /// configuration.
  ///
  /// * [storageFor] returns where the session (the refresh token) of a
  ///   FlutterFire app is kept; whatever it returns replaces the default.
  ///   By default it is the secure store of the platform (the Keychain, the
  ///   Android Keystore, libsecret, DPAPI) through
  ///   `firebase_auth_secure_storage_flutter`. A session left in the file of
  ///   earlier versions ([defaultSessionFile]) moves there at its first read.
  ///   When a probe (write, read back, delete) before the first operation
  ///   finds the store unavailable (no Secret Service, a locked keyring, a
  ///   macOS build without the keychain entitlement), the session is kept in
  ///   memory until the program ends, never in a file: the user signs in
  ///   again at the next start, and one line says so. On the web it is the
  ///   best storage of the browser. A session is written to a file only when
  ///   this returns one, for example `FileAuthStorage(defaultSessionFile()!)`.
  /// * [httpClient] sends the requests (for tests and proxies); by default
  ///   each app's client creates its own.
  /// * [useDartCore] replaces the default (method channel) implementation of
  ///   `firebase_core` with a small pure-Dart one. By default (null) that
  ///   happens only on Linux; pass true to do it on any platform (for example
  ///   in tests), false to never do it. Any other implementation is kept, also
  ///   with true: the core another adapter of this repository installed
  ///   first, with its apps, or one of the application's own.
  /// * [oauthProviders] back `signInWithProvider`, `User.linkWithProvider` and
  ///   `User.reauthenticateWithProvider` with the loopback OAuth flow of the
  ///   client (the system browser and a redirect to 127.0.0.1): the call with
  ///   a `GoogleAuthProvider` uses the [OAuthLoopbackProvider] whose
  ///   `providerId` is `google.com`, and so on. The scopes and custom
  ///   parameters of the FlutterFire provider are added to its request. A
  ///   provider id without one throws `unimplemented`. Two providers with one
  ///   id throw an [ArgumentError].
  /// * [oauthProvidersFor] returns the providers of one FlutterFire app, for an
  ///   app with several Firebase projects that each have their own OAuth
  ///   client: it is called once, when the instance of the app is created.
  ///   With both, an app has the providers of [oauthProviders] and its own,
  ///   and its own replace those of [oauthProviders] with the same id. Two of
  ///   its providers with one id throw an [ArgumentError] then, at the first
  ///   use of that app's `FirebaseAuth`.
  /// * [presenter] runs the browser part of those flows: shows the
  ///   authorization URL and takes the redirect on 127.0.0.1. By default the
  ///   system browser on macOS, Linux and Windows (the URL on stderr over SSH
  ///   or without a display). On Android and iOS pass one, for example
  ///   `CallbackPresenter((Uri url) => launchUrl(url))` with `url_launcher`.
  /// * [appVerification] is the proof that the phone requests
  ///   (`verifyPhoneNumber`, `signInWithPhoneNumber`,
  ///   `User.linkWithPhoneNumber`, the SMS second factor) come from a real
  ///   app. By default `AppVerification.recaptchaV2Loopback()`: a reCAPTCHA v2
  ///   page on 127.0.0.1 in the system browser, once per request. With the
  ///   Auth emulator, or after
  ///   `setSettings(appVerificationDisabledForTesting: true)`, no proof is
  ///   sent unless one is passed here. On the web, without one, the
  ///   `RecaptchaVerifier` the app passes to `signInWithPhoneNumber` (or the
  ///   invisible one `firebase_auth` makes) renders the reCAPTCHA v2 widget in
  ///   the page and gives the token.
  /// * [recaptchaEnterprise] makes the reCAPTCHA Enterprise tokens of the
  ///   requests the project protects with reCAPTCHA Enterprise (password
  ///   sign-in and sign-up, password reset and email link emails, SMS), as
  ///   `FirebaseAuth.recaptchaEnterprise` describes. On the web it is
  ///   reCAPTCHA Enterprise in the app's page by default; elsewhere there is
  ///   none unless one is passed here (for example
  ///   `RecaptchaEnterpriseVerification((r) => RecaptchaFlow.enterprise(siteKey:
  ///   r.siteKey!, action: r.action.value).run())`, a page on localhost in the
  ///   system browser, whose key must allow `localhost`).
  ///
  /// It also replaces the multi-factor generators of `firebase_auth` (TOTP and
  /// SMS) and the `RecaptchaVerifier` factory (on the web the reCAPTCHA v2
  /// widget in the page; elsewhere it renders nothing and the proof is
  /// [appVerification]) with those of this package.
  ///
  /// On Android it also has `Firebase.initializeApp` read the running app's
  /// package name and signing SHA-1 first (`firebase_app_identity`), so that
  /// an API key limited to the app accepts the requests: call it before
  /// `Firebase.initializeApp`.
  ///
  /// **The signed-in user of the other products.** This call also makes the
  /// user of each app the default user of the Firestore, Storage and Realtime
  /// Database platform packages of this repository
  /// (`cloud_firestore_dart_platform`, `firebase_storage_dart_platform`,
  /// `firebase_database_dart_platform`): a package that was given no
  /// `tokenProviderFor` sends its requests as the user of
  /// `FirebaseAuth.instanceFor(app: app)`, also when the product is used
  /// before `FirebaseAuth` (the instance is created then, and its stored
  /// session restored). [shareUserWithAdapters] is the opt-out: return false
  /// for a FlutterFire app whose products send no user. The unit is the app,
  /// not the product: for one product without a user next to one with, use a
  /// second app (`Firebase.initializeApp(name: ...)`). The opt-outs add up:
  /// an app that this call, an earlier call or another registration
  /// (`FlutterFireBridge.useAuthForAdapters`) opted out stays without the
  /// default user, whichever registration came last. A `tokenProviderFor`
  /// given to any product package of the app still applies to all of them:
  /// the opt-out keeps the default user away, not a provider of the
  /// application. Analytics is not part
  /// of it: a relay request carries the ID token only with
  /// `FirebaseAnalyticsDart.configure(tokenProviderFor: ...)`.
  ///
  /// Requests issued while the stored session is still read wait for it (a
  /// storage read that does not return, such as a keyring prompt left open,
  /// holds them). One case is not covered: a Firestore **write** (`set`,
  /// `add`, `update`, `delete`, a batch) issued before the restore ends is
  /// queued for no user and is not sent as the restored user. Await
  /// `FirebaseAuth.instance.authStateChanges().first` before the first
  /// Firestore write of a start.
  ///
  /// When `firebase_core` loses the app under a product (its delete started),
  /// the product fails with `no-app` and does not start; when `firebase_core`
  /// has the app but cannot say which app it is (see [userAuthFor]), the
  /// product fails with `unsupported-core`. After a delete of
  /// the default app outside the web, which always fails, the products keep
  /// the disposed client and send nothing as a user until the restart.
  ///
  /// Throws a [StateError] when the instance of an app has already been
  /// created (the configuration is read then), or when one of those products
  /// was already used: the source of its user is fixed at its first use.
  static void use({
    AuthStorageFactory? storageFor,
    http.Client? httpClient,
    bool? useDartCore,
    Iterable<OAuthLoopbackProvider> oauthProviders =
        const <OAuthLoopbackProvider>[],
    OAuthProvidersFactory? oauthProvidersFor,
    SecurePresenter? presenter,
    AppVerification? appVerification,
    RecaptchaEnterpriseVerification? recaptchaEnterprise,
    bool Function(FirebaseApp app)? shareUserWithAdapters,
  }) {
    final Map<String, OAuthLoopbackProvider> byId = providersById(
      oauthProviders,
      'oauthProviders',
    );
    if (DartFirebaseAuth.anyStarted) {
      throw StateError(
        'FirebaseAuthDart.use must be called before the first use of '
        'FirebaseAuth, Firestore, Storage and Realtime Database.',
      );
    }
    // Before anything changes: it throws once a product read the resolver.
    // The opt-out goes in apart: it stays when another registration
    // replaces the resolver.
    dart_app.HostAuth.register(
      _userOf,
      share: shareUserWithAdapters == null
          ? null
          : (Object hostApp) =>
                hostApp is! FirebaseApp || shareUserWithAdapters(hostApp),
    );
    DartFirebaseAuth.config = DartAuthConfig(
      storageFor: storageFor,
      httpClient: httpClient,
      oauthProviders: byId,
      oauthProvidersFor: oauthProvidersFor,
      presenter: presenter,
      appVerification: appVerification,
      recaptchaEnterprise: recaptchaEnterprise,
    );
    installCoreIfNeeded(force: useDartCore);
    readAppIdentityAtInitializeApp();
    if (!isRegistered) {
      final DartFirebaseAuth platform = DartFirebaseAuth();
      FirebaseAuthPlatform.instance = platform;
      _registered = platform;
    }
    PhoneMultiFactorGeneratorPlatform.instance =
        DartPhoneMultiFactorGenerator();
    TotpMultiFactorGeneratorPlatform.instance = DartTotpMultiFactorGenerator();
    RecaptchaVerifierFactoryPlatform.instance = DartRecaptchaVerifierFactory();
  }

  /// The default user of the product adapters for [hostApp] (`HostAuth` of
  /// `firebase_app_dart`): the client of the app, created now when
  /// `FirebaseAuth` was not used yet.
  static dart_app.AuthTokenProvider? _userOf(Object hostApp) {
    if (hostApp is! FirebaseApp) {
      throw StateError(
        'firebase_auth_dart_platform was asked for the user of '
        '${hostApp.runtimeType}, which is not a FirebaseApp of firebase_core.',
      );
    }
    if (!isRegistered) {
      throw StateError(
        'firebase_auth_dart_platform is no longer the FirebaseAuth '
        'implementation (FirebaseAuthPlatform.instance was replaced after '
        'FirebaseAuthDart.use): there is no user to send. Pass '
        'tokenProviderFor to the product, or register one auth '
        'implementation.',
      );
    }
    return DartFirebaseAuth.forApp(hostApp).client;
  }

  /// The `FirebaseAuth` of `firebase_auth_providers_dart` behind the official
  /// `FirebaseAuth.instanceFor(app: app)`, for
  /// what the official API does not have (`authStateReady`,
  /// `beforeAuthStateChanged`, `validatePassword` with a tenant, ...), and as
  /// a token provider for `cloud_firestore_dart`, and for
  /// `signInWithOAuthLoopback`, the provider sign-in of a desktop app. Only
  /// for an app whose `FirebaseAuth` this package implements.
  ///
  /// The client serves only the app it was made for, the app that
  /// `firebase_core` has under the name of [app] at this call (also when
  /// [app] is an object kept from an earlier app of that name). Once that app
  /// is deleted, or deleted and made again, the client is disposed at its
  /// next use at the latest: it has no user and its `getAccessToken` throws,
  /// so a service that still holds it as its token provider fails its
  /// requests. Ask again for the new app of that name.
  ///
  /// Throws a [FirebaseException] with the code `no-app` when `firebase_core`
  /// has no app of that name, and one with the code `unsupported-core` when
  /// `firebase_core` has the app but cannot say which app it is: its `app()`
  /// returns a new object at each call and there is no JavaScript app of the
  /// name (a test fake, or a `firebase_core_web` this version does not know),
  /// or the app it identifies has other options than [app]'s (a replaced
  /// `FirebasePlatform.instance`). No client is made then. Anything else
  /// `Firebase.app` throws is rethrown.
  static FirebaseAuth userAuthFor(FirebaseApp app) =>
      DartFirebaseAuth.forApp(app).client;

  /// Checks [password] against the password policy of the project of [app]
  /// (of its tenant when `FirebaseAuth.tenantId` is set), with the result type
  /// of `FirebaseAuth.validatePassword`.
  ///
  /// Use it instead of `FirebaseAuth.validatePassword`, which fetches the
  /// policy itself from the production endpoint: this one goes through the
  /// app's client, so it uses the emulator, the tenant and the HTTP client
  /// configured here, and caches the policy as the JS SDK does.
  ///
  /// Throws a [FirebaseAuthException] with the code `invalid-password` when
  /// [password] is empty, as `FirebaseAuth.validatePassword` does.
  static Future<PasswordValidationStatus> validatePassword(
    FirebaseApp app,
    String password,
  ) async {
    if (password.isEmpty) {
      throw FirebaseAuthException(
        code: 'invalid-password',
        message: 'Password cannot be null or empty',
      );
    }
    final DartFirebaseAuth auth = DartFirebaseAuth.forApp(app);
    return guard(
      auth,
      () async => passwordValidationStatusOf(
        await auth.client.validatePassword(password),
      ),
    );
  }
}
