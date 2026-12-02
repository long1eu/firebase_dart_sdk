// FirebaseUserAuth(isCurrent:): a client that is no longer current (its app was deleted, for example) serves
// nothing from the first read that notices it: no user, no token, no further event, and a new listener of the
// state streams gets null. The control runs the same steps with isCurrent staying true.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' show AuthTokenChange;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';
import 'harness.dart';

void main() {
  late FakeBackend backend;
  late bool current;
  late int asked;
  late FirebaseUserAuth auth;
  late List<String> tokens;
  late List<String?> states;
  late List<String?> idTokens;
  late List<String?> users;

  setUp(() async {
    backend = FakeBackend();
    current = true;
    asked = 0;
    auth = backend.create(
      isCurrent: () {
        asked++;
        return current;
      },
    );
    addTearDown(auth.dispose);
    tokens = <String>[];
    states = <String?>[];
    idTokens = <String?>[];
    users = <String?>[];
    auth.onTokenChanged.listen((AuthTokenChange c) => tokens.add(c.token));
    auth.authStateChanges().listen((AuthUser? u) => states.add(u?.uid));
    auth.idTokenChanges().listen((AuthUser? u) => idTokens.add(u?.uid));
    auth.userChanges().listen((AuthUser? u) => users.add(u?.uid));
    await auth.signInAnonymously();
    await pump();
    expect(auth.uid, 'anon-user');
  });

  /// The first event of a listener that starts now.
  Future<List<String?>> firstEvents() async => <String?>[
    (await auth.authStateChanges().first)?.uid,
    (await auth.idTokenChanges().first)?.uid,
  ];

  test('control: while isCurrent is true everything is served', () async {
    final int tokensBefore = tokens.length;
    expect(auth.uid, 'anon-user');
    expect(auth.currentUser?.uid, 'anon-user');
    expect(auth.refreshToken, isNotNull);
    expect((await auth.getAccessToken(forceRefresh: true)).token, isNotEmpty);
    await pump();
    expect(tokens.length, greaterThan(tokensBefore));
    expect(await firstEvents(), <String?>['anon-user', 'anon-user']);
    await auth.updateProfile(displayName: 'Ada');
    await pump();
    expect(users.last, 'anon-user');
    expect(asked, greaterThan(0));
  });

  test('a new listener of a stale client gets null first', () async {
    current = false;
    // The listen is the first touch after the client went stale.
    expect(await firstEvents(), <String?>[null, null]);
    expect(auth.uid, isNull);
  });

  test('a stale client serves nothing from the first read on', () async {
    current = false;
    expect(auth.uid, isNull, reason: 'the read that notices it');
    final int checks = asked;
    expect(auth.currentUser, isNull);
    expect(auth.refreshToken, isNull);
    expect(asked, checks, reason: 'latched: isCurrent is not asked again');
    current = true;
    expect(auth.uid, isNull, reason: 'stays closed');
    await expectLater(
      auth.getAccessToken(forceRefresh: false),
      throwsA(isA<FirebaseUserAuthDisposedError>()),
    );
    await expectLater(
      auth.signInAnonymously(),
      throwsA(isA<FirebaseUserAuthDisposedError>()),
    );
    await pump();
    // dispose's sign-out token event, then nothing.
    expect(tokens.last, '');
    final int tokenEvents = tokens.length;
    final int stateEvents = states.length;
    final int idTokenEvents = idTokens.length;
    final int userEvents = users.length;
    await pump();
    expect(tokens, hasLength(tokenEvents));
    expect(states, hasLength(stateEvents));
    expect(idTokens, hasLength(idTokenEvents));
    expect(users, hasLength(userEvents));
  });

  test(
    'a refresh under way when the client goes stale emits nothing',
    () async {
      final Completer<void> gate = Completer<void>();
      backend.overrides['token'] = (Map<String, Object?> body) async {
        await gate.future;
        return jsonResponse(<String, Object?>{
          'id_token': idToken(
            'anon-user',
            expires: backend.clock.now.add(const Duration(hours: 1)),
            tag: 'late',
          ),
          'refresh_token': 'refresh:anon-user',
          'expires_in': '3600',
        });
      };
      final Future<void> refresh = expectLater(
        auth.getAccessToken(forceRefresh: true),
        throwsA(isA<FirebaseUserAuthDisposedError>()),
      );
      await pump();
      final int tokenEvents = tokens.length;
      final int idTokenEvents = idTokens.length;
      current = false;
      gate.complete();
      await refresh;
      await pump();
      expect(idTokens, hasLength(idTokenEvents));
      // At most dispose's sign-out (an empty token), never the refreshed one.
      expect(tokens.skip(tokenEvents), everyElement(''));
      expect(auth.uid, isNull);
    },
  );

  test('isCurrent that throws counts as not current', () async {
    final FirebaseUserAuth other = backend.create(
      isCurrent: () => throw StateError('no app'),
    );
    addTearDown(other.dispose);
    expect(other.uid, isNull);
    await expectLater(
      other.signInAnonymously(),
      throwsA(isA<FirebaseUserAuthDisposedError>()),
    );
  });
}
