/// Builds a `FirebaseApp` with valid options and a `FirebaseAppCheck` over the fakes of
/// `fakes.dart`, for a debug or a custom provider.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/provider.dart'
    show uncheckedRecaptchaEnterpriseProvider;
import 'package:firebase_app_dart/firebase_app_dart.dart';

import 'fakes.dart';

/// A valid-looking API key that is obviously fake: "A" and 38 more characters.
final String fakeApiKey = 'AIzaFakeAppCheckApiKey'.padRight(39, '0');

/// A valid app id.
const String fakeAppId = '1:1234567890:web:0123456789abcdef';

/// A valid project id.
const String fakeProjectId = 'demo-app-check';

/// A debug token in the version 4 UUID form, obviously fake. Tests that look for a leaked debug
/// token search for this string (in any case).
const String fakeDebugToken = 'deb00000-0000-4000-8000-00000000dead';

/// A reCAPTCHA Enterprise site key in the form Google gives them, obviously fake.
const String fakeSiteKey = '6LcFakeAppCheckSiteKey-for_tests_00000001';

/// The App Check token the exchange of a test usually returns.
const String fakeAppCheckToken = 'fake-app-check-token-1';

/// Valid options for an app: [fakeApiKey], [fakeAppId] and [fakeProjectId].
FirebaseOptions fakeOptions() => FirebaseOptions(
  apiKey: fakeApiKey,
  appId: fakeAppId,
  projectId: fakeProjectId,
);

/// The callback type of `CustomAppCheckProvider`.
typedef GetToken = AppCheckTokenCallback;

int _apps = 0;

/// A new app name, unique in this isolate: `app-check-test-<n>`.
String uniqueAppName() => 'app-check-test-${_apps++}';

/// A `FirebaseApp` with [fakeOptions] (or `options`) under a unique name (or `name`), and a
/// `FirebaseAppCheck` over fakes.
///
/// Every fake is a public field, so a test scripts and inspects them directly:
/// - [client]: the `http.Client` of a debug provider; script the exchange answers with
///   `ScriptStep`s before the first token call. A custom provider is given the client too, and
///   must not send anything on it.
/// - [clocks]: the wall and monotonic clocks, passed as `clock:` and `elapsed:`.
/// - [logger]: every log line.
/// - [store]: the `KeyValueStore`, a [ScriptedStore] unless the test passed its own or none.
///
/// Randomness is [fixedRandom] `0.5` unless `random` is given.
///
/// Create the rig inside `fakeAsync` when the test drives time, and pass the `FakeAsync` as
/// `fakeTime` so the clocks follow it (see `FakeClocks.following`).
///
/// Tear-down deletes the app, which also closes the `FirebaseAppCheck`:
/// - outside `fakeAsync`: `addTearDown(rig.tearDown)`;
/// - inside `fakeAsync`: call `rig.tearDownInFake(async)` at the end of the body (it does not
///   await the deletion, as `fake_async` requires).
final class AppCheckRig {
  /// A rig whose `FirebaseAppCheck` uses a `DebugAppCheckProvider` with [debugToken].
  ///
  /// [script] seeds [client]. With [useStore] false no store is passed. [clocks] replaces the
  /// rig's own clocks; otherwise they follow [fakeTime] when given.
  factory AppCheckRig.debug({
    String debugToken = fakeDebugToken,
    List<ScriptStep> script = const <ScriptStep>[],
    FakeAsync? fakeTime,
    FakeClocks? clocks,
    KeyValueStore? store,
    bool useStore = true,
    bool autoRefresh = true,
    bool install = true,
    double Function()? random,
    Uri? serverOrigin,
    FirebaseOptions? options,
    String? name,
  }) => AppCheckRig._(
    provider: DebugAppCheckProvider(debugToken: debugToken),
    client: ScriptedClient(script),
    fakeTime: fakeTime,
    clocks: clocks,
    store: store,
    useStore: useStore,
    autoRefresh: autoRefresh,
    install: install,
    random: random,
    serverOrigin: serverOrigin,
    options: options,
    name: name,
  );

  /// A rig whose `FirebaseAppCheck` uses a `CustomAppCheckProvider` calling [getToken].
  ///
  /// The other parameters are those of [AppCheckRig.debug].
  factory AppCheckRig.custom({
    required GetToken getToken,
    FakeAsync? fakeTime,
    FakeClocks? clocks,
    KeyValueStore? store,
    bool useStore = true,
    bool autoRefresh = true,
    bool install = true,
    double Function()? random,
    FirebaseOptions? options,
    String? name,
  }) => AppCheckRig._(
    provider: CustomAppCheckProvider(getToken: getToken),
    client: ScriptedClient(),
    fakeTime: fakeTime,
    clocks: clocks,
    store: store,
    useStore: useStore,
    autoRefresh: autoRefresh,
    install: install,
    random: random,
    serverOrigin: null,
    options: options,
    name: name,
  );

  /// A rig whose `FirebaseAppCheck` uses a reCAPTCHA Enterprise provider for [siteKey] and gets
  /// its reCAPTCHA tokens from [presenter] (a new [FakeRecaptchaPresenter] without one).
  ///
  /// The provider is made without the web-page check, so the rig works on the VM and in a
  /// browser alike. [script] seeds [client]; the other parameters are those of
  /// [AppCheckRig.debug].
  factory AppCheckRig.recaptcha({
    String siteKey = fakeSiteKey,
    FakeRecaptchaPresenter? presenter,
    List<ScriptStep> script = const <ScriptStep>[],
    FakeAsync? fakeTime,
    FakeClocks? clocks,
    KeyValueStore? store,
    bool useStore = true,
    bool autoRefresh = true,
    bool install = true,
    double Function()? random,
    Uri? serverOrigin,
    FirebaseOptions? options,
    String? name,
  }) => AppCheckRig._(
    provider: uncheckedRecaptchaEnterpriseProvider(siteKey),
    client: ScriptedClient(script),
    presenter: presenter ?? FakeRecaptchaPresenter(),
    fakeTime: fakeTime,
    clocks: clocks,
    store: store,
    useStore: useStore,
    autoRefresh: autoRefresh,
    install: install,
    random: random,
    serverOrigin: serverOrigin,
    options: options,
    name: name,
  );

  AppCheckRig._({
    required this.provider,
    required this.client,
    this.presenter,
    required FakeAsync? fakeTime,
    required FakeClocks? clocks,
    required KeyValueStore? store,
    required bool useStore,
    required bool autoRefresh,
    required bool install,
    required double Function()? random,
    required Uri? serverOrigin,
    required FirebaseOptions? options,
    required String? name,
  }) : clocks =
           clocks ??
           (fakeTime == null ? FakeClocks() : FakeClocks.following(fakeTime)),
       store = useStore ? store ?? ScriptedStore() : null {
    app = FirebaseApp.withOptions(
      options ?? fakeOptions(),
      name: name ?? uniqueAppName(),
    );
    appCheck = FirebaseAppCheck.test(
      app,
      provider: provider,
      store: this.store,
      autoRefresh: autoRefresh,
      install: install,
      httpClient: client,
      logger: logger.log,
      serverOrigin: serverOrigin,
      clock: this.clocks.wallNow,
      elapsed: this.clocks.elapsedNow,
      random: random ?? fixedRandom(0.5),
      recaptchaPresenter: presenter,
    );
  }

  /// The provider given to the constructor.
  final AppCheckProvider provider;

  /// The scripted HTTP client given to the constructor.
  final ScriptedClient client;

  /// The reCAPTCHA presenter given to the constructor: set by [AppCheckRig.recaptcha] only.
  final FakeRecaptchaPresenter? presenter;

  /// The clocks given to the constructor.
  final FakeClocks clocks;

  /// The store given to the constructor, or null when the rig was built with `useStore: false`.
  final KeyValueStore? store;

  /// The logger given to the constructor.
  final RecordingLogger logger = RecordingLogger();

  /// The app.
  late final FirebaseApp app;

  /// The instance under test.
  late final FirebaseAppCheck appCheck;

  /// [store] as a [ScriptedStore]. Throws a [StateError] when the rig has another store or none.
  ScriptedStore get scriptedStore {
    final KeyValueStore? store = this.store;
    if (store is ScriptedStore) {
      return store;
    }
    throw StateError('This rig has no ScriptedStore (store: $store).');
  }

  /// Closes [appCheck] and deletes the app. Idempotent. For `addTearDown` outside `fakeAsync`.
  Future<void> tearDown() async {
    await appCheck.close();
    await app.delete();
  }

  /// Closes [appCheck] and deletes the app inside `fakeAsync` without awaiting, then flushes
  /// microtasks so the close completes.
  void tearDownInFake(FakeAsync async) {
    unawaited(appCheck.close());
    unawaited(app.delete());
    async.flushMicrotasks();
  }
}
