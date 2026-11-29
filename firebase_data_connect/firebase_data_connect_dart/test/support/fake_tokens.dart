/// Fake Auth, App Check and limited-use App Check providers, and the apps they go on.
///
/// Each provider counts its calls, records every `forceRefresh`, and answers at once with a token,
/// or throws, hangs (until the test completes a held call) or gives a placeholder, as the test
/// sets. Put an Auth fake on an app with [installAuth], never with `app.authProvider = …`
/// directly: the setter's warm-up call would show in [FakeAuthProvider.calls].
library;

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';

/// The Auth token a [FakeAuthProvider] gives by default. Not a real token.
const String fakeAuthToken = 'FAKE-DC-AUTH-TOKEN';

/// The session token a [FakeAppCheckProvider] gives by default. Not a real token.
const String fakeAppCheckToken = 'FAKE-DC-APPCHECK-TOKEN';

/// The limited-use token a [FakeLimitedUseProvider] gives by default. Not a real token.
const String fakeLimitedUseToken = 'FAKE-DC-APPCHECK-LIMITED-TOKEN';

/// The app id of [newTestApp] by default. Not a real app id.
const String fakeAppId = '1:1234567890:web:dataconnecttest';

/// The API key of [newTestApp] by default. Not a real key.
const String fakeApiKey = 'fake-dc-api-key';

/// The project id of [newTestApp] by default.
const String fakeProjectId = 'demo-dc-test';

int _appCount = 0;

/// A new app with a unique name and no token provider.
///
/// Pass `null` for [appId] or [apiKey] to leave the option empty (as `FirebaseOptions` holds it).
FirebaseApp newTestApp({
  String? appId = fakeAppId,
  String? apiKey = fakeApiKey,
  String projectId = fakeProjectId,
}) => FirebaseApp.withOptions(
  FirebaseOptions(
    apiKey: apiKey ?? '',
    appId: appId ?? '',
    projectId: projectId,
  ),
  name: 'dc-test-${_appCount++}',
);

/// Installs [auth] on [app] and forgets the warm-up call the app's setter makes
/// (`getAccessToken(forceRefresh: true)`), so [FakeAuthProvider.calls] and
/// [FakeAuthProvider.waiting] hold only the calls of the code under test.
void installAuth(FirebaseApp app, FakeAuthProvider auth) {
  // Test fake: the tests set answer to positional closures, as in the other packages.
  // ignore: avoid_positional_boolean_parameters
  final Future<GetTokenResult> Function(bool) answer = auth.answer;
  auth.answer = (bool _) async => GetTokenResult('');
  app.authProvider = auth;
  auth
    ..answer = answer
    ..calls.clear()
    ..waiting.clear();
}

/// An Auth provider whose answer and user id a test sets.
final class FakeAuthProvider extends AuthTokenProvider {
  /// A provider that gives [token] at once, for the user [uid].
  FakeAuthProvider([String token = fakeAuthToken, this.uid])
    : answer = ((bool _) async => GetTokenResult(token));

  /// A provider that answers every call with [answer].
  FakeAuthProvider.answering(this.answer, {this.uid});

  /// A provider whose every call throws [error] (asynchronously, as a failed future).
  FakeAuthProvider.throwing(Object error, {this.uid})
    : answer = ((bool _) => Future<GetTokenResult>.error(error));

  /// What a call returns; it may throw synchronously.
  // Test fake: the tests set answer to positional closures, as in the other packages.
  // ignore: avoid_positional_boolean_parameters
  Future<GetTokenResult> Function(bool forceRefresh) answer;

  @override
  String? uid;

  /// The `forceRefresh` argument of every call, in order.
  final List<bool> calls = <bool>[];

  /// The completers of the calls made after [holdCalls], in order.
  final List<Completer<GetTokenResult>> waiting = <Completer<GetTokenResult>>[];

  final StreamController<AuthTokenChange> _changes =
      StreamController<AuthTokenChange>.broadcast(sync: true);

  /// How many times `getAccessToken` was called.
  int get callCount => calls.length;

  /// How many calls asked for a forced refresh.
  int get forcedCount => calls.where((bool forced) => forced).length;

  /// Makes every later call give [token].
  void giveToken(String token) =>
      answer = (bool _) async => GetTokenResult(token);

  /// Makes every later call fail with [error].
  void throwOnCall(Object error) =>
      answer = (bool _) => Future<GetTokenResult>.error(error);

  /// Makes every later call wait until the test completes its entry of [waiting]; a call left
  /// uncompleted hangs.
  void holdCalls() {
    answer = (bool _) {
      final Completer<GetTokenResult> completer = Completer<GetTokenResult>();
      waiting.add(completer);
      return completer.future;
    };
  }

  /// Sets [uid] and announces [token] on [onTokenChanged] (a sign-in, sign-out or user switch).
  void changeUser(String? uid, [String token = fakeAuthToken]) {
    this.uid = uid;
    _changes.add(AuthTokenChange(token));
  }

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) {
    calls.add(forceRefresh);
    return answer(forceRefresh);
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged => _changes.stream;
}

/// An App Check provider that cannot mint limited-use tokens.
base class FakeAppCheckProvider extends AppCheckTokenProvider {
  /// A provider that gives [token] at once.
  FakeAppCheckProvider([String token = fakeAppCheckToken])
    : answer = ((bool _) async => AppCheckTokenResult(token));

  /// A provider that answers every `getToken` call with [answer].
  FakeAppCheckProvider.answering(this.answer);

  /// A provider whose every `getToken` call throws [error] (as a failed future).
  FakeAppCheckProvider.throwing(Object error)
    : answer = ((bool _) => Future<AppCheckTokenResult>.error(error));

  /// A provider whose every `getToken` call gives `AppCheckTokenResult.failure(error)`: the
  /// placeholder token with [error].
  FakeAppCheckProvider.placeholder([
    Object error = const _FakeAttestationError(),
  ]) : answer = ((bool _) async => AppCheckTokenResult.failure(error));

  /// What `getToken` returns; it may throw synchronously.
  // Test fake: the tests set answer to positional closures, as in the other packages.
  // ignore: avoid_positional_boolean_parameters
  Future<AppCheckTokenResult> Function(bool forceRefresh) answer;

  /// The `forceRefresh` argument of every `getToken` call, in order.
  final List<bool> calls = <bool>[];

  /// The completers of the `getToken` calls made after [holdCalls], in order.
  final List<Completer<AppCheckTokenResult>> waiting =
      <Completer<AppCheckTokenResult>>[];

  final StreamController<AppCheckTokenResult> _changes =
      StreamController<AppCheckTokenResult>.broadcast(sync: true);

  /// How many times `getToken` was called.
  int get callCount => calls.length;

  /// How many `getToken` calls asked for a forced refresh.
  int get forcedCount => calls.where((bool forced) => forced).length;

  /// Makes every later `getToken` call give [token].
  void giveToken(String token) =>
      answer = (bool _) async => AppCheckTokenResult(token);

  /// Makes every later `getToken` call fail with [error].
  void throwOnCall(Object error) =>
      answer = (bool _) => Future<AppCheckTokenResult>.error(error);

  /// Makes every later `getToken` call give the placeholder token with [error].
  void givePlaceholder([Object error = const _FakeAttestationError()]) =>
      answer = (bool _) async => AppCheckTokenResult.failure(error);

  /// Makes every later `getToken` call wait until the test completes its entry of [waiting]; a
  /// call left uncompleted hangs.
  void holdCalls() {
    answer = (bool _) {
      final Completer<AppCheckTokenResult> completer =
          Completer<AppCheckTokenResult>();
      waiting.add(completer);
      return completer.future;
    };
  }

  /// Announces [token] on [onTokenChanged].
  void announce(String token) => _changes.add(AppCheckTokenResult(token));

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) {
    calls.add(forceRefresh);
    return answer(forceRefresh);
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged => _changes.stream;
}

/// An App Check provider that can also mint limited-use tokens.
base class FakeLimitedUseProvider extends FakeAppCheckProvider
    implements LimitedUseAppCheckTokenProvider {
  /// A provider that gives [token] as its session token and [limitedToken] for each mint.
  FakeLimitedUseProvider({
    String token = fakeAppCheckToken,
    String limitedToken = fakeLimitedUseToken,
  }) : limitedAnswer = (() async => AppCheckTokenResult(limitedToken)),
       super(token);

  /// What `getLimitedUseToken` returns; it may throw synchronously.
  Future<AppCheckTokenResult> Function() limitedAnswer;

  /// How many times `getLimitedUseToken` was called.
  int limitedCalls = 0;

  /// The completers of the `getLimitedUseToken` calls made after [holdLimitedCalls], in order.
  final List<Completer<AppCheckTokenResult>> limitedWaiting =
      <Completer<AppCheckTokenResult>>[];

  /// Makes every later `getLimitedUseToken` call fail with [error].
  void throwOnLimitedCall(Object error) =>
      limitedAnswer = () => Future<AppCheckTokenResult>.error(error);

  /// Makes every later `getLimitedUseToken` call give the placeholder token with [error].
  void giveLimitedPlaceholder([Object error = const _FakeAttestationError()]) =>
      limitedAnswer = () async => AppCheckTokenResult.failure(error);

  /// Makes every later `getLimitedUseToken` call wait for its entry of [limitedWaiting].
  void holdLimitedCalls() {
    limitedAnswer = () {
      final Completer<AppCheckTokenResult> completer =
          Completer<AppCheckTokenResult>();
      limitedWaiting.add(completer);
      return completer.future;
    };
  }

  @override
  Future<AppCheckTokenResult> getLimitedUseToken() {
    limitedCalls++;
    return limitedAnswer();
  }
}

/// The default error of a placeholder answer.
final class _FakeAttestationError implements Exception {
  const _FakeAttestationError();

  @override
  String toString() => 'FakeAttestationError';
}
