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
}
