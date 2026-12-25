// A phone sign-in, and an SMS second factor, whose session the storage refuses to write: the error
// is the FirebaseAuthSessionNotSavedException the other sign-ins throw, with its user and what the
// storage threw. The errors of the phone requests are rebuilt without their secrets
// (redactPhoneSecrets); that exception is the one kind that keeps its class, and an exception of
// any other subclass is still rebuilt.

@TestOn('vm')
library;

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_providers_dart/src/phone_auth.dart'
    show redactPhoneSecrets;
import 'package:test/test.dart';

import 'harness.dart';
import 'phone_harness.dart';

final StateError _refused = StateError('read-only');

/// A storage that holds nothing and refuses every write.
class _ReadOnlyStorage implements AuthStorage {
  @override
  String? read(String key) => null;

  @override
  void write(String key, String? value) => throw _refused;
}

/// An exception an application's own code throws, with the phone number in its text.
class _AppException extends FirebaseAuthException {
  const _AppException(String message)
    : super(code: 'app-error', message: message);
}

/// An application's own subclass of the session exception.
class _AppSessionException extends FirebaseAuthSessionNotSavedException {
  const _AppSessionException({
    required super.user,
    required super.storageError,
    super.message,
  });
}

Future<Object?> errorOf(Future<Object?> operation) async {
  try {
    await operation;
  } on Object catch (e) {
    return e;
  }
  return null;
}

void main() {
  late PhoneBackend server;
  late FakeBackend backend;
  late FirebaseAuth auth;

  AppVerification verification() =>
      AppVerification.recaptchaV2((_) => 'v2-token-1');

  void expectNotSaved(Object? error, {String? of}) {
    expect(error, isA<FirebaseAuthSessionNotSavedException>());
    error as FirebaseAuthSessionNotSavedException;
    expect(error.code, 'session-not-saved');
    expect(error.message, FirebaseAuthSessionNotSavedException.defaultMessage);
    expect(error.user.uid, of ?? uid);
    expect(error.user, same(auth.currentUser));
    expect(error.storageError, same(_refused));
  }

  setUp(() {
    server = PhoneBackend();
    backend = server.backend;
  });
  tearDown(() => auth.dispose());

  group('a storage that refuses the session', () {
    setUp(() => auth = backend.create(storage: _ReadOnlyStorage()));

    test('control: a password sign-in', () async {
      expectNotSaved(
        await errorOf(
          auth.signInWithEmailAndPassword(email: email, password: 'pw'),
        ),
      );
    });

    test('a phone sign-in', () async {
      final String id = await auth.verifyPhoneNumber(
        phone,
        appVerification: verification(),
      );
      final Object? error = await errorOf(
        auth.signInWithCredential(
          PhoneAuthProvider.credential(
            verificationId: id,
            verificationCode: code,
          ),
        ),
      );
      expectNotSaved(error, of: 'uid-of-$phone');
      // What the documentation shows: the clause matches.
      try {
        throw error! as Exception;
      } on FirebaseAuthSessionNotSavedException catch (e) {
        expect(e.user.phoneNumber, phone);
      }
    });

    test('an SMS second factor', () async {
      server.addPhoneFactor(phone);
      final Object? first = await errorOf(
        auth.signInWithEmailAndPassword(email: email, password: 'pw'),
      );
      final MultiFactorResolver resolver =
          (first! as FirebaseAuthMultiFactorException).resolver!;
      final String id = await resolver.startPhoneSignIn(
        appVerification: verification(),
      );
      expectNotSaved(
        await errorOf(
          resolver.resolveSignInWithPhone(
            PhoneAuthProvider.credential(
              verificationId: id,
              verificationCode: code,
            ),
          ),
        ),
      );
    });
  });

  group('which exceptions keep their class', () {
    late User user;

    setUp(() async {
      auth = backend.create();
      user = (await auth.signInWithEmailAndPassword(
        email: email,
        password: 'pw',
      )).user!;
    });

    test('the session exception of the package is returned as it is', () {
      final FirebaseAuthSessionNotSavedException error =
          FirebaseAuthSessionNotSavedException(
            user: user,
            storageError: _refused,
            appName: 'app-1',
          );
      expect(redactPhoneSecrets(error, <String?>[phone, code]), same(error));
    });

    test('a session exception with a secret in its message loses only '
        'the secret', () {
      final FirebaseAuthException error = redactPhoneSecrets(
        FirebaseAuthSessionNotSavedException(
          user: user,
          storageError: _refused,
          message: 'Not saved for $phone.',
          appName: 'app-1',
        ),
        <String?>[phone],
      );
      expect(error.runtimeType, FirebaseAuthSessionNotSavedException);
      error as FirebaseAuthSessionNotSavedException;
      expect(error.message, 'Not saved for <redacted>.');
      expect(error.toString(), isNot(contains(phone)));
      expect(error.user, same(user));
      expect(error.storageError, same(_refused));
      expect(error.appName, 'app-1');
    });

    test('a subclass an application made is rebuilt as a plain exception, '
        'without the phone number', () {
      final FirebaseAuthException error = redactPhoneSecrets(
        _AppException('Could not text $phone, nor 0712 345 678.'),
        <String?>[phone],
      );
      expect(error.runtimeType, FirebaseAuthException);
      expect(error.code, 'app-error');
      expect(error.message, 'Could not text <redacted>, nor <redacted>.');
    });

    test('so is an application subclass of the session exception', () {
      final FirebaseAuthException error = redactPhoneSecrets(
        _AppSessionException(
          user: user,
          storageError: _refused,
          message: 'Not saved for $phone.',
        ),
        <String?>[phone],
      );
      expect(error.runtimeType, FirebaseAuthException);
      expect(error.code, 'session-not-saved');
      expect(error.message, 'Not saved for <redacted>.');
    });

    test('an exception thrown by the callback of an application during a '
        'phone request is rebuilt too', () async {
      final Object? error = await errorOf(
        auth.verifyPhoneNumber(
          phone,
          appVerification: AppVerification.recaptchaV2(
            (_) => throw _AppException('No token for $phone.'),
          ),
        ),
      );
      expect(error.runtimeType, FirebaseAuthException);
      expect(error.toString(), isNot(contains(phone)));
      expect((error! as FirebaseAuthException).code, 'app-error');
    });
  });
}
