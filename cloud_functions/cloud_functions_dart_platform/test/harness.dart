// What the test files share: the fake server, the registration, new apps and
// fake token providers.

import 'dart:async';

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart'
    show FlutterFireAppCheckProvider;
import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

const String projectId = 'demo-unit';

const FirebaseOptions options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: projectId,
);

final FakeServer server = FakeServer();

/// The tokens handed out per app name; an app without one sends no user.
final Map<String, String> tokens = <String, String>{};

/// The App Check provider of each app name; an app without one has no App
/// Check.
final Map<String, dart_app.AppCheckTokenProvider> appChecks =
    <String, dart_app.AppCheckTokenProvider>{};

/// The FCM registration token per app name; an app without one sends no
/// `Firebase-Instance-ID-Token` header.
final Map<String, String> messagingTokens = <String, String>{};

int _apps = 0;

/// A new app, so that every test starts with fresh instances.
Future<FirebaseApp> newApp({FirebaseOptions appOptions = options}) =>
    Firebase.initializeApp(name: 'app${_apps++}', options: appOptions);

/// Registers the package as an app on Linux would, against [server].
void registerForTests() {
  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseFunctionsDart.use(
      httpClient: server.client,
      useDartCore: true,
      tokenProviderFor: (FirebaseApp app) {
        final String? token = tokens[app.name];
        return token == null ? NoUser() : FixedToken(token);
      },
      appCheckProviderFor: (FirebaseApp app) => appChecks[app.name],
      messagingTokenFor: (FirebaseApp app) async => messagingTokens[app.name],
    );
  });
  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });
  setUp(server.reset);
}

/// Throws FlutterFire's [FirebaseFunctionsException] with [code].
Matcher throwsFunctionsCode(String code) => throwsA(isFunctionsCode(code));

TypeMatcher<FirebaseFunctionsException> isFunctionsCode(String code) =>
    isA<FirebaseFunctionsException>()
        .having(
          (FirebaseFunctionsException e) => e.plugin,
          'plugin',
          'firebase_functions',
        )
        .having((FirebaseFunctionsException e) => e.code, 'code', code);

/// A provider with one token.
class FixedToken extends dart_app.AuthTokenProvider {
  FixedToken(this.token);

  final String token;

  @override
  Future<dart_app.IdTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.IdTokenResult(token);

  @override
  String? get uid => 'user';

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

/// A provider with nobody signed in: what the factory of the tests returns
/// for an app without a token, as a factory must not return null.
class NoUser extends dart_app.AuthTokenProvider {
  @override
  Future<dart_app.IdTokenResult> getAccessToken({required bool forceRefresh}) =>
      Future<dart_app.IdTokenResult>.error(
        const dart_app.FirebaseNoSignedInUserException('No user is signed in.'),
      );

  @override
  String? get uid => null;

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

/// The App Check of `firebase_app_check` as the README wires it: a
/// `FlutterFireAppCheckProvider` over `getToken` and `onTokenChange`.
FlutterFireAppCheckProvider flutterFireAppCheck(String token) =>
    FlutterFireAppCheckProvider(
      getToken: (bool forceRefresh) async => token,
      onTokenChange: const Stream<String?>.empty(),
    );

/// An App Check provider that also gives limited-use tokens.
class LimitedUseAppCheck extends dart_app.AppCheckTokenProvider
    implements dart_app.LimitedUseAppCheckTokenProvider {
  LimitedUseAppCheck(this.session, this.limited);

  final String session;
  final String limited;

  @override
  Future<dart_app.AppCheckTokenResult> getToken({
    required bool forceRefresh,
  }) async => dart_app.AppCheckTokenResult(session);

  @override
  Future<dart_app.AppCheckTokenResult> getLimitedUseToken() async =>
      dart_app.AppCheckTokenResult(limited);

  @override
  Stream<dart_app.AppCheckTokenResult> get onTokenChanged =>
      const Stream<dart_app.AppCheckTokenResult>.empty();
}

/// `FirebaseFunctions.instanceFor(app: app, region: region)`.
FirebaseFunctions functionsOf(FirebaseApp app, [String? region]) =>
    FirebaseFunctions.instanceFor(app: app, region: region);
