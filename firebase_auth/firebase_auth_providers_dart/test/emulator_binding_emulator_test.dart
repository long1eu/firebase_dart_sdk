// A stored session is bound to the backend that issued it, against the Firebase Auth emulator and the real
// FileAuthStorage.
//
//     tool/start_auth_emulators.sh        # repository root; prints the export
//     FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9197 dart test test/emulator_binding_emulator_test.dart
//
// Skipped unless FIREBASE_AUTH_EMULATOR_HOST is set. Never talks to the real service: the instances without an
// emulator host get an HTTP client that records the request and answers 500 itself.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart'
    show AuthTokenChange, IdTokenResult;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _apiKey = 'fake-api-key';
const String _key = 'firebase_auth_providers_dart:$_apiKey';

/// Sends through [_inner] and keeps the URLs.
class _Recording extends http.BaseClient {
  final http.Client _inner = http.Client();
  final List<Uri> urls = <Uri>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    urls.add(request.url);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  final String? host = FirebaseAuth.emulatorHostFromEnvironment;
  final String? skip = host == null
      ? 'FIREBASE_AUTH_EMULATOR_HOST is not set (start the emulators with tool/start_auth_emulators.sh)'
      : null;

  late Directory root;
  late FileAuthStorage file;
  final List<FirebaseAuth> created = <FirebaseAuth>[];
  final List<http.Request> toProduction = <http.Request>[];

  FirebaseAuth onEmulator({http.Client? httpClient}) {
    final FirebaseAuth auth = FirebaseAuth(
      apiKey: _apiKey,
      emulatorHost: host,
      storage: FileAuthStorage(file.path),
      httpClient: httpClient,
    );
    created.add(auth);
    return auth;
  }

  /// An instance of the real service that cannot reach it.
  FirebaseAuth onProduction() {
    final FirebaseAuth auth = FirebaseAuth(
      apiKey: _apiKey,
      storage: FileAuthStorage(file.path),
      httpClient: MockClient((http.Request request) async {
        toProduction.add(request);
        return http.Response('{}', 500);
      }),
    );
    created.add(auth);
    return auth;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('emulator_binding_');
    file = FileAuthStorage('${root.path}/session.json');
    toProduction.clear();
  });

  tearDown(() async {
    for (final FirebaseAuth auth in created) {
      await auth.dispose();
    }
    created.clear();
    root.deleteSync(recursive: true);
  });

  group('Auth emulator, the backend of a stored session', () {
    test(
      'a session of the emulator in the file: an instance of the real '
      'service has no user and sends nothing; the emulator restores it',
      () async {
        final FirebaseAuth first = onEmulator();
        final User user = await first.signInAnonymously();
        await first.dispose();
        final String stored = (await file.read(_key))!;
        final Map<String, Object?> json =
            jsonDecode(stored) as Map<String, Object?>;
        expect(json['version'], 3);
        expect(json['backend'], FirebaseAuth.emulatorOrigin(host!));

        final FirebaseAuth production = onProduction();
        final List<AuthTokenChange> changes = <AuthTokenChange>[];
        production.onTokenChanged.listen(changes.add);
        await production.restore();
        expect(production.currentUser, isNull);
        await expectLater(
          production.getAccessToken(forceRefresh: true),
          throwsA(anything),
        );
        await production.signOut();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(toProduction, isEmpty);
        expect(await file.read(_key), stored);
        await production.dispose();

        // The file is intact: the emulator still refreshes the session.
        final FirebaseAuth again = onEmulator();
        await again.restore();
        expect(again.currentUser!.uid, user.uid);
        final IdTokenResult token = await again.getAccessToken(
          forceRefresh: true,
        );
        expect(token.claims['user_id'], user.uid);
      },
      skip: skip,
    );

    test('a session of the real service in the file: an instance of the '
        'emulator with a token listener makes no securetoken call', () async {
      // What an instance of the real service stores (version 3); the refresh token is made up.
      final String stored = jsonEncode(<String, Object?>{
        'version': 3,
        'backend': 'production',
        'uid': 'production-user',
        'email': 'p@example.com',
        'isAnonymous': false,
        'emailVerified': true,
        'refreshToken': 'made-up-production-refresh-token',
      });
      await file.write(_key, stored);
      // The same value as an older release stored it (version 2, no backend).
      for (final String value in <String>[
        stored,
        jsonEncode(<String, Object?>{
          'version': 2,
          'uid': 'production-user',
          'refreshToken': 'made-up-production-refresh-token',
        }),
      ]) {
        await file.write(_key, value);
        final _Recording client = _Recording();
        final FirebaseAuth auth = onEmulator(httpClient: client);
        final List<AuthTokenChange> changes = <AuthTokenChange>[];
        // A listener starts the proactive refresh of a signed-in user.
        auth.onTokenChanged.listen(changes.add);
        await auth.restore();
        expect(auth.currentUser, isNull);
        await expectLater(
          auth.getAccessToken(forceRefresh: true),
          throwsA(anything),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(client.urls, isEmpty);
        await auth.signOut();
        expect(await file.read(_key), value);
        await auth.dispose();
        client.close();
      }

      // The instance still works, and its sign-in writes over the stored session.
      final _Recording client = _Recording();
      final FirebaseAuth auth = onEmulator(httpClient: client);
      await auth.restore();
      final User user = await auth.signInAnonymously();
      await auth.getAccessToken(forceRefresh: true);
      expect(
        client.urls.where((Uri u) => u.path.contains('securetoken')),
        hasLength(1),
      );
      final Map<String, Object?> now =
          jsonDecode((await file.read(_key))!) as Map<String, Object?>;
      expect(now['uid'], user.uid);
      expect(now['backend'], FirebaseAuth.emulatorOrigin(host!));
      client.close();
    }, skip: skip);

    test('useAuthEmulator before the instance is used, then after', () async {
      final FirebaseAuth first = onEmulator();
      final User user = await first.signInAnonymously();
      await first.dispose();

      final FirebaseAuth auth = onProduction();
      await auth.restore();
      expect(auth.currentUser, isNull);
      auth.useAuthEmulator(host!);
      await auth.authStateReady();
      expect(auth.currentUser!.uid, user.uid);
      expect(toProduction, isEmpty);
      expect(
        () => auth.useAuthEmulator('127.0.0.1:1'),
        returnsNormally,
        reason: 'restored, not used yet',
      );
      auth.useAuthEmulator(host);
      await auth.authStateReady();
      expect(auth.currentUser!.uid, user.uid);
      await auth.signOut();
      expect(
        () => auth.useAuthEmulator('127.0.0.1:1'),
        throwsA(
          isA<FirebaseAuthException>().having(
            (FirebaseAuthException e) => e.code,
            'code',
            'emulator-config-failed',
          ),
        ),
      );
      expect(toProduction, isEmpty);
    }, skip: skip);
  });
}
