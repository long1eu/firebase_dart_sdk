import 'dart:async';

// FirebaseAuthException.appName, the JS SDK's customData.appName: every error of an instance made by forApp
// carries the name of its app; an instance made with the constructor leaves it null.

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'harness.dart';

Matcher _named(String code, String? appName) => throwsA(
  isA<FirebaseAuthException>()
      .having((FirebaseAuthException e) => e.code, 'code', code)
      .having((FirebaseAuthException e) => e.appName, 'appName', appName),
);

void main() {
  late FakeBackend backend;
  late FirebaseApp app;
  late FirebaseUserAuth auth;

  setUp(() async {
    backend = FakeBackend();
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: apiKey,
        appId: '1:1:web:1',
        projectId: 'demo',
      ),
      name: 'app-name-${DateTime.now().microsecondsSinceEpoch}',
    );
    auth = await FirebaseUserAuth.forApp(
      app,
      storage: InMemoryAuthStorage(),
      httpClient: MockClient((http.Request request) {
        backend.requests.add(request);
        return backend.handler(request);
      }),
    );
  });

  tearDown(() async {
    await auth.dispose();
    await app.delete();
  });

  test('an error of the backend carries the name of the app', () async {
    backend.on(
      'accounts:signInWithPassword',
      (Map<String, Object?> body) => errorResponse('INVALID_PASSWORD'),
    );
    await expectLater(
      auth.signInWithEmailAndPassword(email: 'a@example.com', password: 'p'),
      _named('wrong-password', app.name),
    );
  });

  test('an error found before any request carries it too', () async {
    await expectLater(
      auth.signInWithEmailLink(email: 'a@example.com', emailLink: 'nope'),
      _named('argument-error', app.name),
    );
    await expectLater(auth.reload(), _named('null-user', app.name));
  });

  test(
    'the rest of the exception is kept, and toString is unchanged',
    () async {
      backend.on(
        'accounts:signUp',
        (Map<String, Object?> body) => jsonResponse(<String, Object?>{
          'error': <String, Object?>{
            'code': 400,
            'message': 'EMAIL_EXISTS',
            'errors': <Object?>[],
          },
          'email': 'a@example.com',
        }, 400),
      );
      final FirebaseAuthException e = await auth
          .createUserWithEmailAndPassword(
            email: 'a@example.com',
            password: 'pw1234',
          )
          .then<FirebaseAuthException>(
            (_) => fail('no error'),
            onError: (Object e) => e as FirebaseAuthException,
          );
      expect(e.appName, app.name);
      expect(e.code, 'email-already-in-use');
      expect(e.serverCode, 'EMAIL_EXISTS');
      expect(e.httpStatus, 400);
      expect(e.plugin, 'firebase_auth');
      expect(e.toString(), isNot(contains(app.name)));
    },
  );

  test('a multi-factor error keeps its type and resolver, and the resolver '
      'names its errors', () async {
    backend.on(
      'accounts:signInWithPassword',
      (Map<String, Object?> body) => jsonResponse(<String, Object?>{
        'mfaPendingCredential': 'pending:u1',
        'mfaInfo': <Object?>[
          <String, Object?>{
            'mfaEnrollmentId': 'totp-1',
            'totpInfo': <String, Object?>{},
          },
        ],
      }),
    );
    backend.on(
      'mfaSignIn:finalize',
      (Map<String, Object?> body) =>
          errorResponse('INVALID_MFA_PENDING_CREDENTIAL'),
    );
    final FirebaseAuthMultiFactorException e = await auth
        .signInWithEmailAndPassword(email: 'a@example.com', password: 'p')
        .then<FirebaseAuthMultiFactorException>(
          (_) => fail('no error'),
          onError: (Object e) => e as FirebaseAuthMultiFactorException,
        );
    expect(e.appName, app.name);
    expect(e.pendingCredential, 'pending:u1');
    expect(e.hints.single.uid, 'totp-1');
    expect(e.resolver, isNotNull);
    await expectLater(
      e.resolver!.resolveSignInWithTotp('123456'),
      _named('invalid-multi-factor-session', app.name),
    );
    await expectLater(
      e.resolver!.startPhoneSignIn(
        appVerification: const AppVerification.none(),
      ),
      _named('multi-factor-info-not-found', app.name),
    );
  });

  test('an instance made with the constructor has no app name', () async {
    final FirebaseUserAuth plain = backend.create();
    addTearDown(plain.dispose);
    backend.on(
      'accounts:signInWithPassword',
      (Map<String, Object?> body) => errorResponse('INVALID_PASSWORD'),
    );
    await expectLater(
      plain.signInWithEmailAndPassword(email: 'a@example.com', password: 'p'),
      _named('wrong-password', null),
    );
  });

  test('an instance without an app keeps the timing of its calls', () async {
    // An instance without an app runs the body of a call as it is (no onError step). The microtasks a signOut
    // of a signed-out instance takes are pinned here. Dart passes a
    // completion through a chained future in the same microtask, so the step would not show on this path
    // either; the pin guards against a wrapper that adds an await.
    final FirebaseUserAuth plain = backend.create(
      storage: InMemoryAuthStorage(),
    );
    addTearDown(plain.dispose);
    await plain.restore();
    expect(await _microtasksOf(plain.signOut), _signOutMicrotasks);
  });
}

/// The microtasks of a signOut of a signed-out instance, as [_microtasksOf] counts them.
const int _signOutMicrotasks = 2;

/// How many microtasks run before [call]'s future completes: a chain of microtasks, one scheduled by the other,
/// counts until the future's listener runs.
Future<int> _microtasksOf(Future<void> Function() call) {
  final Completer<int> result = Completer<int>();
  int count = 0;
  bool done = false;
  void tick() {
    if (done) {
      return;
    }
    count++;
    scheduleMicrotask(tick);
  }

  scheduleMicrotask(tick);
  call().then((_) {
    done = true;
    result.complete(count);
  });
  return result.future;
}
