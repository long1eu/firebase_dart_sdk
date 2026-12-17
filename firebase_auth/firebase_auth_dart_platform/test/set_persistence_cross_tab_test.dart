// A move of the session (`setPersistence`, `setStorage`) against what happens meanwhile: a sign-out or a sign-in
// in another tab, a sign-out, a restore, a token refresh or another move of this instance, a dispose.
//
// The real `FirebaseAuth` over the fake backend, each case with plain storages and behind the real
// `FallbackStorage` (one wrapper per client and storage, as `forApp` builds them). The stores are the only fakes:
// they hold single calls, refuse them, and play the other tabs of a browser. They do NOT order their calls (a held
// call lands when released), so a test that passes here passes because of the client.
//
// A test named ACCEPTED pins a result that is known and was left as it is. The names in brackets (X1, N4a2, A1,
// ...) are those of the cases in the design of this change and in its two reviews.

import 'dart:async';

import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show
        AuthPersistence,
        AuthStorage,
        FirebaseAuth,
        FirebaseAuthDisposedError,
        FirebaseAuthSessionNotSavedException,
        ObservableAuthStorage;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'fake_backend.dart';

const String _apiKey = 'AIzaApiKeyKeptOutOfTheLogs';
const String _uidB = 'uid-of-b@example.com';
const String _uidC = 'uid-of-c@example.com';

class _Refused implements Exception {
  const _Refused(this.operation);

  final String operation;

  @override
  String toString() => 'refused $operation';
}

/// What a sign-in throws whose session the storage refused to write: the user is signed in all the same.
final Matcher _notSaved = isA<FirebaseAuthSessionNotSavedException>().having(
  (FirebaseAuthSessionNotSavedException e) => e.storageError,
  'storageError',
  isA<_Refused>(),
);

/// Holds the next call of its kind (`read`, `write`: of a session, `delete`) until released.
class _Gate {
  _Gate(this.kind);

  final String kind;
  bool used = false;
  final Completer<void> entered = Completer<void>();
  final Completer<void> release = Completer<void>();
}

/// A store that does not report changes (the Keychain, a file, the `sessionStorage` of one tab).
class _Plain implements AuthStorage {
  final Map<String, String> values = <String, String>{};

  /// The calls as they arrive: `read`, `write b` (the session of `uid-of-b@example.com`) or `delete`.
  final List<String> calls = <String>[];
  bool failWrites = false;
  bool failDeletes = false;
  bool failReads = false;
  final List<_Gate> _gates = <_Gate>[];

  _Gate hold(String kind) {
    final _Gate gate = _Gate(kind);
    _gates.add(gate);
    return gate;
  }

  static String _letter(String value) =>
      RegExp('"uid":"uid-of-(.)@').firstMatch(value)?[1] ?? '?';

  /// `a`, `b` or `c` for the user whose session is stored under [key], or null.
  String? user(String key) =>
      values[key] == null ? null : _letter(values[key]!);

  Future<void> _wait(String kind) async {
    for (final _Gate gate in _gates) {
      if (!gate.used && gate.kind == kind) {
        gate.used = true;
        gate.entered.complete();
        await gate.release.future;
        return;
      }
    }
  }

  @override
  Future<String?> read(String key) async {
    calls.add('read');
    await _wait('read');
    if (failReads) {
      throw const _Refused('read');
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    calls.add(value == null ? 'delete' : 'write ${_letter(value)}');
    await _wait(value == null ? 'delete' : 'write');
    if (value == null) {
      if (failDeletes) {
        throw const _Refused('delete');
      }
      values.remove(key);
      return;
    }
    if (failWrites) {
      throw const _Refused('write');
    }
    values[key] = value;
  }
}

/// [_Plain] as the storage the tabs of a browser share: it reports what another tab stores.
class _Store extends _Plain implements ObservableAuthStorage {
  final StreamController<String> _changes = StreamController<String>.broadcast(
    sync: true,
  );

  /// Another tab stored [value] (null: signed out). Without [notify] its event is not delivered yet.
  void elsewhere(String key, String? value, {bool notify = true}) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    if (notify) {
      _changes.add(key);
    }
  }

  void notify(String key) => _changes.add(key);

  @override
  Stream<void> changes(String key) =>
      _changes.stream.where((String changed) => changed == key);
}

/// A storage whose write of a session awaits [onWrite] once.
class _Reentrant extends _Plain {
  Future<void> Function()? onWrite;

  @override
  Future<void> write(String key, String? value) async {
    await super.write(key, value);
    final Future<void> Function()? call = onWrite;
    if (call != null && value != null) {
      onWrite = null;
      await call();
    }
  }
}

/// A storage whose next delete calls [onDelete] first, in the call.
class _CallsBack extends _Plain {
  void Function()? onDelete;

  @override
  Future<void> write(String key, String? value) {
    final void Function()? call = onDelete;
    if (call != null && value == null) {
      onDelete = null;
      call();
    }
    return super.write(key, value);
  }
}

/// What became of a call so far.
class _Outcome {
  bool done = false;
  Object? error;
}

final FakeBackend _backend = FakeBackend();

Future<void> _settle() async {
  for (int i = 0; i < 15; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

String _sessionOf(String uid, String refreshToken) =>
    '{"version":2,"uid":"$uid","refreshToken":"$refreshToken"}';

int _serialOfKey = 0;

void main() {
  final List<FirebaseAuth> clients = <FirebaseAuth>[];
  late String key;

  setUp(() {
    // The lane of the client is per storage key, for the life of the process: each test has its own.
    key = 'move:${_serialOfKey++}';
    int serial = 5000;
    // Every token refresh rotates the refresh token, so that the client stores the session again.
    _backend.override = (http.Request request) {
      if (request.url.host != 'securetoken.googleapis.com') {
        return null;
      }
      final String uid = request.bodyFields['refresh_token']!.split(':')[1];
      serial++;
      return jsonResponse(<String, Object?>{
        'id_token': idToken(uid, serial: serial),
        'refresh_token': 'refresh:$uid:$serial',
        'expires_in': '3600',
        'user_id': uid,
      });
    };
  });

  tearDown(() async {
    for (final FirebaseAuth client in clients) {
      await client.dispose();
    }
    clients.clear();
    _backend.override = null;
  });

  FirebaseAuth make(
    AuthStorage storage, {
    AuthStorage? session,
    AuthPersistence persistence = AuthPersistence.local,
  }) {
    final FirebaseAuth client = FirebaseAuth(
      apiKey: _apiKey,
      storage: storage,
      sessionStorage: session,
      persistence: persistence,
      storageKey: key,
      httpClient: _backend.client,
    );
    clients.add(client);
    return client;
  }

  Future<void> signIn(FirebaseAuth client, String who) => client
      .signInWithEmailAndPassword(email: '$who@example.com', password: 'pw');

  /// The error of [call], or null.
  Future<Object?> res(Future<Object?> call) =>
      call.then<Object?>((_) => null, onError: (Object e) => e);

  _Outcome watch(Future<Object?> call) {
    final _Outcome outcome = _Outcome();
    call.then<void>(
      (_) => outcome.done = true,
      onError: (Object e) {
        outcome
          ..done = true
          ..error = e;
      },
    );
    return outcome;
  }

  String? letter(String? uid) => uid?.substring(7, 8);

  for (final bool shim in <bool>[false, true]) {
    final String how = shim ? 'behind FallbackStorage' : 'plain storages';
    AuthStorage wrap(_Plain store) => shim ? FallbackStorage(store) : store;

    Future<FirebaseAuth> signedInB(_Plain local, _Plain session) async {
      final FirebaseAuth one = make(wrap(local), session: wrap(session));
      await one.restore();
      await signIn(one, 'b');
      return one;
    }

    /// The user a start of the program restores (a reload of the tab).
    Future<String?> restart(
      _Plain local, [
      _Plain? session,
      AuthPersistence persistence = AuthPersistence.local,
    ]) async {
      final FirebaseAuth next = make(
        wrap(local),
        session: session == null ? null : wrap(session),
        persistence: persistence,
      );
      await next.restore();
      final String? user = letter(next.uid);
      await next.dispose();
      return user;
    }

    void expectState(
      FirebaseAuth one,
      _Plain local,
      _Plain session, {
      required String? user,
      required String? inLocal,
      required String? inSession,
    }) {
      expect(letter(one.uid), user, reason: 'the user of this tab');
      expect(local.user(key), inLocal, reason: 'the local storage');
      expect(session.user(key), inSession, reason: 'the session storage');
    }

    group('$how:', () {
      group('a sign-out in another tab that the move overtakes', () {
        test(
          'control (X0): read before the move ends: signed out, both empty',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate write = session.hold('write');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            local.elsewhere(key, null);
            await _settle();
            expect(one.uid, isNull, reason: 'control: this tab followed');
            write.release.complete();
            expect(await moved, isNull);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        // X1 is "after the move returned", X1r "before the write to the session storage".
        for (final String at in <String>[
          'before the write to the session storage',
          'during the last look',
          'during the delete of the local storage',
          'after the move returned',
        ]) {
          test(
            'X1: the read of its event is under way, released $at: signed out, both empty',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              final _Gate write = session.hold('write');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await write.entered.future;
              final _Gate followerRead = local.hold('read');
              local.elsewhere(key, null);
              await followerRead.entered.future;
              if (at.startsWith('before')) {
                followerRead.release.complete();
                await _settle();
                write.release.complete();
              } else {
                final _Gate look = local.hold('read');
                final _Gate delete = local.hold('delete');
                write.release.complete();
                await look.entered.future;
                if (at == 'during the last look') {
                  followerRead.release.complete();
                  await _settle();
                }
                look.release.complete();
                await delete.entered.future;
                if (at.startsWith('during the delete')) {
                  followerRead.release.complete();
                  await _settle();
                }
                delete.release.complete();
              }
              expect(await moved, isNull);
              if (at.startsWith('after')) {
                followerRead.release.complete();
              }
              await _settle();
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
              expect(session.calls, <String>['write b', 'delete']);
              await one.dispose();
              expect(
                await restart(local, session, AuthPersistence.session),
                isNull,
                reason: 'a reload of the tab restores nobody',
              );
            },
          );

          test(
            'U1: no event yet, the read of a token refresh is under way, released $at: signed out, '
            'the refresh throws and writes nothing',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              local.elsewhere(key, null, notify: false);
              final _Gate refreshRead = local.hold('read');
              final Future<Object?> refreshed = res(
                one.getAccessToken(forceRefresh: true),
              );
              await refreshRead.entered.future;
              final _Gate write = session.hold('write');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await write.entered.future;
              if (at.startsWith('before')) {
                refreshRead.release.complete();
                await _settle();
                write.release.complete();
              } else {
                final _Gate look = local.hold('read');
                final _Gate delete = local.hold('delete');
                write.release.complete();
                await look.entered.future;
                if (at == 'during the last look') {
                  refreshRead.release.complete();
                  await _settle();
                }
                look.release.complete();
                await delete.entered.future;
                if (at.startsWith('during the delete')) {
                  refreshRead.release.complete();
                  await _settle();
                }
                delete.release.complete();
              }
              expect(await moved, isNull);
              if (at.startsWith('after')) {
                refreshRead.release.complete();
              }
              expect('${await refreshed}', contains('no-signed-in-user'));
              await _settle();
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
              expect(session.calls, <String>[
                'write b',
                'delete',
              ], reason: 'nothing is written after the delete');
            },
          );
        }

        test(
          'control (U0): without a move, the refresh takes the sign-out over',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, null, notify: false);
            expect(
              '${await res(one.getAccessToken(forceRefresh: true))}',
              contains('no-signed-in-user'),
            );
            expect(one.uid, isNull);
          },
        );

        test(
          'X2: its event is not delivered before the move ends, and nothing reads: signed out, both '
          'empty',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, null, notify: false);
            expect(
              await res(one.setPersistence(AuthPersistence.session)),
              isNull,
            );
            local.notify(key);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
            expect(session.calls, <String>['write b', 'delete']);
          },
        );

        test(
          'X3: another tab switched to C: this tab is C, on the session storage',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate write = session.hold('write');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            final _Gate followerRead = local.hold('read');
            local.elsewhere(key, _sessionOf(_uidC, 'refresh:$_uidC:other-tab'));
            await followerRead.entered.future;
            write.release.complete();
            await _settle();
            followerRead.release.complete();
            expect(await moved, isNull);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: 'c',
              inLocal: null,
              inSession: 'c',
            );
            expect(session.calls, <String>['write b', 'write c']);
          },
        );

        test(
          'X4, fail closed: signed out here, another tab signs B in and the move overtakes the read of '
          'that change: this tab stays signed out and the move deletes',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await one.restore();
            // With nobody signed in the move writes nothing to the session storage, so there is no step of it
            // to hold: the change is reported first, and the move starts while its read is under way.
            final _Gate followerRead = local.hold('read');
            local.elsewhere(key, _sessionOf(_uidB, 'refresh:$_uidB:other-tab'));
            await followerRead.entered.future;
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await _settle();
            followerRead.release.complete();
            expect(await moved, isNull);
            await _settle();
            expect(session.calls, isEmpty);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        test(
          'X6: the same user got new tokens in another tab: stays signed in, its own session is '
          'moved, one write',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate write = session.hold('write');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            final _Gate followerRead = local.hold('read');
            local.elsewhere(key, _sessionOf(_uidB, 'refresh:$_uidB:other-tab'));
            await followerRead.entered.future;
            write.release.complete();
            await _settle();
            followerRead.release.complete();
            expect(await moved, isNull);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
            expect(session.calls, <String>['write b']);
            expect(session.values[key], isNot(contains('other-tab')));
          },
        );

        test(
          'N8: another tab signed out and signed B in again before the last look: stays B, own '
          'tokens',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, null, notify: false);
            local.elsewhere(
              key,
              _sessionOf(_uidB, 'refresh:$_uidB:other-tab'),
              notify: false,
            );
            expect(
              await res(one.setPersistence(AuthPersistence.session)),
              isNull,
            );
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
            expect(session.values[key], isNot(contains('other-tab')));
          },
        );

        test(
          'N9: a value this class did not write at the last look is ignored',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, 'not a session', notify: false);
            expect(
              await res(one.setPersistence(AuthPersistence.session)),
              isNull,
            );
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
          },
        );

        test(
          'X7: and the session storage refuses the delete: setPersistence throws, signed out, the '
          'next signOut deletes',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, null, notify: false);
            session.failDeletes = true;
            expect(
              await res(one.setPersistence(AuthPersistence.session)),
              isA<_Refused>(),
            );
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: 'b',
            );
            session.failDeletes = false;
            expect(await res(one.signOut()), isNull);
            expect(session.user(key), isNull);
            expect(session.calls, <String>['write b', 'delete', 'delete']);
          },
        );

        test(
          'X10: from a session storage that reports changes, to none: signed out',
          () async {
            final _Store local = _Store();
            final _Store session = _Store();
            final FirebaseAuth one = await signedInB(local, session);
            await one.setPersistence(AuthPersistence.session);
            final _Gate followerRead = session.hold('read');
            session.elsewhere(key, null);
            await followerRead.entered.future;
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.none),
            );
            await _settle();
            followerRead.release.complete();
            expect(await moved, isNull);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        test(
          'N10: found at the last look, then C stored elsewhere during the delete of the session '
          'storage: this tab is C there',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, null, notify: false);
            final _Gate delete = session.hold('delete');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await delete.entered.future;
            local.elsewhere(key, _sessionOf(_uidC, 'refresh:$_uidC:other-tab'));
            await _settle();
            delete.release.complete();
            expect(await moved, isNull);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: 'c',
              inLocal: null,
              inSession: 'c',
            );
            expect(session.calls, <String>['write b', 'delete', 'write c']);
          },
        );

        test(
          'pinned (X8, N4f): the old storage cannot be read at the last look: the move goes on and '
          'the tab stays signed in',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, null, notify: false);
            local.failReads = true;
            expect(
              await res(one.setPersistence(AuthPersistence.session)),
              isNull,
            );
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
          },
        );

        test(
          'control (U2): a session that never reached the old storage is moved, the older stored '
          'one is not taken over',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await one.restore();
            await signIn(one, 'a');
            local.failWrites = true;
            // Behind FallbackStorage the refused write is not an error: the session stays in memory.
            expect(await res(signIn(one, 'b')), shim ? isNull : _notSaved);
            local.failWrites = false;
            expect(
              await res(one.setPersistence(AuthPersistence.session)),
              isNull,
            );
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
          },
        );

        test(
          'ACCEPTED (N1): after a refused write of a token refresh, a sign-out elsewhere whose event '
          'is not delivered is not found: B stays',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.failWrites = true;
            await res(one.getAccessToken(forceRefresh: true));
            local.failWrites = false;
            local.elsewhere(key, null, notify: false);
            expect(
              await res(one.setPersistence(AuthPersistence.session)),
              isNull,
            );
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
          },
        );

        // FallbackStorage keeps the sessions in memory since the refused write, and drops the events.
        if (!shim) {
          test(
            'N1 with the event delivered: the tab is signed out before the move',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              local.failWrites = true;
              await res(one.getAccessToken(forceRefresh: true));
              local.failWrites = false;
              local.elsewhere(key, null);
              await _settle();
              expect(
                await res(one.setPersistence(AuthPersistence.session)),
                isNull,
              );
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
            },
          );
        }
      });

      group('the last look and the other calls of this instance', () {
        for (final bool released in <bool>[false, true]) {
          test(
            'N4a2: signOut() during the look${released ? ', issued as the look is released' : ''}: '
            'both storages are empty when it returns',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              final _Gate look = local.hold('read');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await look.entered.future;
              expect(
                session.user(key),
                'b',
                reason: 'control: the move wrote it',
              );
              if (released) {
                look.release.complete();
              }
              (String?, String?)? atReturn;
              final Future<Object?> out = res(
                one.signOut().then<void>((_) {
                  atReturn = (local.user(key), session.user(key));
                }),
              );
              if (!released) {
                await _settle();
                expect(
                  atReturn,
                  isNull,
                  reason: 'the sign-out waits for the look',
                );
                look.release.complete();
              }
              expect(await out, isNull);
              expect(atReturn, (null, null));
              expect(await moved, isNull);
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
            },
          );
        }

        test(
          'review 2, F1: signOut() during the look, the new storage deletes slowly: it returns only '
          'once that delete is done',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate look = local.hold('read');
            final _Gate delete = session.hold('delete');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await look.entered.future;
            final _Outcome out = watch(one.signOut());
            await _settle();
            look.release.complete();
            await delete.entered.future;
            await _settle();
            expect(
              out.done,
              isFalse,
              reason: 'the session storage still holds B',
            );
            expect(session.user(key), 'b');
            delete.release.complete();
            expect(await moved, isNull);
            await _settle();
            expect(out.done, isTrue);
            expect(out.error, isNull);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        test(
          'review 2, F2: signOut() while the move writes to the new storage, which deletes slowly: '
          'it returns only once that delete is done',
          () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate write = session.hold('write');
            final _Gate delete = session.hold('delete');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            final _Outcome out = watch(one.signOut());
            await _settle();
            write.release.complete();
            await delete.entered.future;
            await _settle();
            expect(out.done, isFalse);
            expect(session.user(key), 'b');
            delete.release.complete();
            expect(await moved, isNull);
            await _settle();
            expect(out.done, isTrue);
            expect(out.error, isNull);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        for (final String call in <String>[
          'deleteCurrentUser()',
          'a sign-out the backend forces (a revoked refresh token)',
        ]) {
          test(
            '$call during the look, the new storage deletes slowly: it returns only once that delete '
            'is done',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              final _Gate look = local.hold('read');
              final _Gate delete = session.hold('delete');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await look.entered.future;
              final bool deletes = call.startsWith('delete');
              _backend.override = (http.Request request) {
                if (deletes && request.url.path.endsWith('accounts:delete')) {
                  return jsonResponse(<String, Object?>{});
                }
                if (!deletes &&
                    request.url.host == 'securetoken.googleapis.com') {
                  return errorResponse('TOKEN_EXPIRED');
                }
                return null;
              };
              final _Outcome out = watch(
                deletes
                    ? one.deleteCurrentUser()
                    : one.getAccessToken(forceRefresh: true),
              );
              await _settle();
              expect(one.uid, isNull, reason: 'control: signed out in memory');
              look.release.complete();
              await delete.entered.future;
              await _settle();
              expect(
                out.done,
                isFalse,
                reason: 'the session storage still holds B',
              );
              expect(session.user(key), 'b');
              delete.release.complete();
              expect(await moved, isNull);
              await _settle();
              expect(out.done, isTrue);
              if (deletes) {
                expect(out.error, isNull);
              } else {
                expect('${out.error}', contains('user-token-expired'));
              }
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
            },
          );
        }

        for (final String at in <String>['look', 'write']) {
          test(
            'code review F1: deleteCurrentUser() during the $at of the move, the new storage refuses the '
            'delete at once: it throws, and the next signOut() deletes',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              final _Gate gate = at == 'look'
                  ? local.hold('read')
                  : session.hold('write');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await gate.entered.future;
              session.failDeletes = true;
              _backend.override = (http.Request request) =>
                  request.url.path.endsWith('accounts:delete')
                  ? jsonResponse(<String, Object?>{})
                  : null;
              final _Outcome out = watch(one.deleteCurrentUser());
              await _settle();
              expect(one.uid, isNull, reason: 'control: signed out in memory');
              gate.release.complete();
              expect('${await moved}', contains('refused delete'));
              await _settle();
              expect(out.done, isTrue);
              expect('${out.error}', contains('refused delete'));
              expect(session.user(key), 'b', reason: 'control: still stored');
              session.failDeletes = false;
              expect(await res(one.signOut()), isNull);
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
            },
          );
        }

        test(
          'code review F1: deleteCurrentUser() overtaken by a signOut() in the same turn returns only '
          'once the move has deleted',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate write = session.hold('write');
            final _Gate delete = session.hold('delete');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            _backend.override = (http.Request request) =>
                request.url.path.endsWith('accounts:delete')
                ? jsonResponse(<String, Object?>{})
                : null;
            final _Outcome deleted = watch(one.deleteCurrentUser());
            final _Outcome out = watch(one.signOut());
            await _settle();
            write.release.complete();
            await delete.entered.future;
            await _settle();
            expect(deleted.done, isFalse);
            expect(out.done, isFalse);
            expect(session.user(key), 'b');
            delete.release.complete();
            expect(await moved, isNull);
            await _settle();
            expect(deleted.done, isTrue);
            expect(deleted.error, isNull);
            expect(out.done, isTrue);
            expect(out.error, isNull);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        test(
          'code review F2: a forced sign-out of B waits for the move, C signs in meanwhile: a fresh '
          'token asked for C is the token of C, not the error of B',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final http.Response? Function(http.Request) rotate =
                _backend.override!;
            final _Gate write = session.hold('write');
            final _Gate delete = session.hold('delete');
            final _Outcome moved = watch(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            _backend.override = (http.Request request) =>
                request.url.host == 'securetoken.googleapis.com'
                ? errorResponse('TOKEN_EXPIRED')
                : null;
            final _Outcome forced = watch(
              one.getAccessToken(forceRefresh: true),
            );
            await _settle();
            expect(one.uid, isNull, reason: 'control: signed out in memory');
            write.release.complete();
            await delete.entered.future;
            await _settle();
            expect(
              forced.done,
              isFalse,
              reason: 'control: the forced sign-out waits for the move',
            );
            _backend.override = rotate;
            final _Outcome signedIn = watch(signIn(one, 'c'));
            await _settle();
            expect(letter(one.uid), 'c');
            final _Outcome asked = watch(
              one.getAccessToken(forceRefresh: true),
            );
            await _settle();
            // Its write of the rotated session waits behind the delete of the move.
            expect(asked.error, isNull);
            delete.release.complete();
            await _settle();
            await _settle();
            expect(asked.done, isTrue);
            expect(asked.error, isNull);
            expect(moved.done, isTrue);
            expect(signedIn.done, isTrue);
            expect(signedIn.error, isNull);
            expect(forced.done, isTrue);
            expect('${forced.error}', contains('user-token-expired'));
            expectState(
              one,
              local,
              session,
              user: 'c',
              inLocal: null,
              inSession: 'c',
            );
          },
        );

        test(
          'code review: a storage that starts a move from inside the first call of a move: the second '
          'runs after the first',
          () async {
            final _CallsBack local = _CallsBack();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(
              wrap(local),
              session: wrap(session),
              persistence: AuthPersistence.session,
            );
            await one.restore();
            await signIn(one, 'b');
            expect(session.user(key), 'b', reason: 'control');
            Future<Object?>? inner;
            local.onDelete = () {
              inner = res(one.setPersistence(AuthPersistence.session));
            };
            final Future<Object?> outer = res(
              one.setPersistence(AuthPersistence.none),
            );
            expect(inner, isNotNull, reason: 'control: issued in the call');
            expect(await outer, isNull);
            expect(await inner, isNull);
            await _settle();
            // Started at once it would find the session storage in use and do nothing, and the first would then
            // empty it.
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
          },
        );

        test(
          'a second signOut() issued behind the first waits for the move as well',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate look = local.hold('read');
            final _Gate delete = session.hold('delete');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await look.entered.future;
            final _Outcome first = watch(one.signOut());
            await _settle();
            expect(
              one.uid,
              isNull,
              reason: 'control: signed out in memory already',
            );
            final _Outcome second = watch(one.signOut());
            look.release.complete();
            await delete.entered.future;
            await _settle();
            expect(first.done, isFalse);
            expect(second.done, isFalse);
            delete.release.complete();
            expect(await moved, isNull);
            await _settle();
            expect((first.done, first.error), (true, null));
            expect((second.done, second.error), (true, null));
            expect(session.user(key), isNull);
          },
        );

        test(
          'signOut() during the look, the new storage refuses the delete: the move and the sign-out '
          'throw, the next signOut deletes',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate look = local.hold('read');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await look.entered.future;
            session.failDeletes = true;
            final Future<Object?> out = res(one.signOut());
            await _settle();
            look.release.complete();
            expect(await moved, isA<_Refused>());
            expect(await out, isA<_Refused>(), reason: 'not reported as done');
            expect(
              session.user(key),
              'b',
              reason: 'control: the store kept it',
            );
            session.failDeletes = false;
            expect(await res(one.signOut()), isNull);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        test(
          'N4b: a sign-in of C during the look, after a sign-out elsewhere: it waits for the look; '
          'this tab is C on the session storage',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            local.elsewhere(key, null, notify: false);
            final _Gate look = local.hold('read');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await look.entered.future;
            final _Outcome signedIn = watch(signIn(one, 'c'));
            await _settle();
            expect(
              signedIn.done,
              isFalse,
              reason: 'its write waits behind the look',
            );
            look.release.complete();
            expect(await moved, isNull);
            await _settle();
            expect((signedIn.done, signedIn.error), (true, null));
            expectState(
              one,
              local,
              session,
              user: 'c',
              inLocal: null,
              inSession: 'c',
            );
            expect(session.calls, <String>['write b', 'write c']);
          },
        );

        test(
          'N4c: dispose during the look: the move throws the disposed error, and the session is in '
          'both storages',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate look = local.hold('read');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await look.entered.future;
            await one.dispose();
            look.release.complete();
            expect(await moved, isA<FirebaseAuthDisposedError>());
            expect(local.user(key), 'b');
            expect(session.user(key), 'b');
            expect(session.calls, <String>['write b']);
          },
        );

        test(
          'N4d: a token refresh during the look, then a sign-out elsewhere: the second pass looks '
          'again and finds it',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate look = local.hold('read');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await look.entered.future;
            // The second pass of the move: the refreshed session, written to the session storage.
            final _Gate secondWrite = session.hold('write');
            final Future<Object?> refreshed = res(
              one.getAccessToken(forceRefresh: true),
            );
            await _settle();
            look.release.complete();
            await secondWrite.entered.future;
            await _settle();
            local.elsewhere(key, null, notify: false);
            secondWrite.release.complete();
            expect(await moved, isNull);
            expect(await refreshed, isNull);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
            expect(session.calls, <String>['write b', 'write b', 'delete']);
          },
        );

        test(
          'pinned (N4e), the cost of the look: a look that never returns holds setPersistence and '
          'the calls of the key behind it',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate look = local.hold('read');
            final _Outcome moved = watch(
              one.setPersistence(AuthPersistence.session),
            );
            await look.entered.future;
            final _Outcome out = watch(one.signOut());
            await Future<void>.delayed(const Duration(milliseconds: 100));
            expect(moved.done, isFalse);
            expect(out.done, isFalse);
            expect(local.calls.last, 'read', reason: 'no delete was sent');
            // Not left hanging for the tests that follow.
            look.release.complete();
            await _settle();
            expect((moved.done, out.done), (true, true));
          },
        );
      });

      group('a session another instance signed in on the new storage (Q5)', () {
        /// B on the local storage, the move held at its last look after a sign-out elsewhere (not yet reported),
        /// and a second instance on the session storage. Without the shim both use one storage object.
        Future<
          (
            FirebaseAuth one,
            FirebaseAuth two,
            _Store local,
            _Plain session,
            Future<Object?> moved,
            _Gate look,
          )
        >
        heldAtTheLook() async {
          final _Store local = _Store();
          final _Plain session = _Plain();
          final AuthStorage shared = wrap(session);
          final FirebaseAuth one = make(wrap(local), session: shared);
          await one.restore();
          await signIn(one, 'b');
          final FirebaseAuth two = make(
            wrap(_Store()),
            session: shim ? wrap(session) : shared,
            persistence: AuthPersistence.session,
          );
          local.elsewhere(key, null, notify: false);
          final _Gate look = local.hold('read');
          final Future<Object?> moved = res(
            one.setPersistence(AuthPersistence.session),
          );
          await look.entered.future;
          return (one, two, local, session, moved, look);
        }

        void expectCStays(FirebaseAuth two, _Plain session) {
          expect(letter(two.uid), 'c');
          if (shim) {
            // ACCEPTED: each FallbackStorage wrapper is its own item for the client, so it cannot know that the
            // other instance stored C there. Fails closed: the other instance is C in memory with nothing stored.
            expect(session.user(key), isNull);
            expect(session.calls, <String>['write b', 'write c', 'delete']);
          } else {
            expect(session.user(key), 'c');
            expect(session.calls, <String>['write b', 'write c']);
          }
        }

        test('X9: it signs C in during the look: C stays', () async {
          final (
            FirebaseAuth one,
            FirebaseAuth two,
            _,
            _Plain session,
            Future<Object?> moved,
            _Gate look,
          ) = await heldAtTheLook();
          final Future<Object?> signedIn = res(signIn(two, 'c'));
          await _settle();
          look.release.complete();
          expect(await moved, isNull);
          expect(await signedIn, isNull);
          expect(one.uid, isNull);
          expectCStays(two, session);
        });

        test(
          'N2: and a read of this tab of the sign-out elsewhere returns in that window: C stays',
          () async {
            final (
              FirebaseAuth one,
              FirebaseAuth two,
              _Store local,
              _Plain session,
              Future<Object?> moved,
              _Gate look,
            ) = await heldAtTheLook();
            final _Gate followerRead = local.hold('read');
            local.notify(key);
            await followerRead.entered.future;
            final Future<Object?> signedIn = res(signIn(two, 'c'));
            await _settle();
            followerRead.release.complete();
            await _settle();
            look.release.complete();
            expect(await moved, isNull);
            expect(await signedIn, isNull);
            expect(one.uid, isNull);
            expectCStays(two, session);
          },
        );

        // The two tests below fail with a full forget after a read outside the lane (R2).
        // One storage object for both instances: only without the shim.
        if (!shim) {
          test(
            'a read of the old storage for an event, returning after the move, leaves what is known about '
            'the new storage: a signOut here keeps C',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              final FirebaseAuth two = make(
                _Store(),
                session: session,
                persistence: AuthPersistence.session,
              );
              final _Gate followerRead = local.hold('read');
              local.notify(key);
              await followerRead.entered.future;
              expect(
                await res(one.setPersistence(AuthPersistence.session)),
                isNull,
              );
              await signIn(two, 'c');
              expect(session.user(key), 'c');
              followerRead.release.complete();
              await _settle();
              expect(letter(one.uid), 'b');
              expect(await res(one.signOut()), isNull);
              expect(session.user(key), 'c');
              expect(session.calls, isNot(contains('delete')));
            },
          );
        }

        if (!shim) {
          test(
            'the read of a token refresh, returning after the move, leaves what is known about the new '
            'storage: the refreshed session is not written over C',
            () async {
              final _Store local = _Store();
              final _Plain session = _Plain();
              final FirebaseAuth one = await signedInB(local, session);
              final FirebaseAuth two = make(
                _Store(),
                session: session,
                persistence: AuthPersistence.session,
              );
              final _Gate refreshRead = local.hold('read');
              final Future<Object?> refreshed = res(
                one.getAccessToken(forceRefresh: true),
              );
              await refreshRead.entered.future;
              expect(
                await res(one.setPersistence(AuthPersistence.session)),
                isNull,
              );
              await signIn(two, 'c');
              refreshRead.release.complete();
              expect(await refreshed, isNull);
              await _settle();
              expect(session.user(key), 'c');
              expect(session.calls, <String>['write b', 'write c']);
            },
          );
        }
      });

      group('an owed delete on the storage the move goes to (N6)', () {
        /// B on the local storage again, after a move to the session storage and back whose delete of the session
        /// storage was refused: that delete is owed.
        Future<(FirebaseAuth, _Store local, _Store session)> owed() async {
          final _Store local = _Store();
          final _Store session = _Store();
          final FirebaseAuth one = await signedInB(local, session);
          await one.setPersistence(AuthPersistence.session);
          session.failDeletes = true;
          expect(
            await res(one.setPersistence(AuthPersistence.local)),
            isA<_Refused>(),
          );
          session.failDeletes = false;
          expect(session.user(key), 'b', reason: 'control: left behind, owed');
          local.calls.clear();
          session.calls.clear();
          return (one, local, session);
        }

        test(
          'restore() during the write of the move: the retried delete is dropped, the storage keeps '
          'the session, and the move back keeps the user',
          () async {
            final (FirebaseAuth one, _Store local, _Store session) =
                await owed();
            final _Gate write = session.hold('write');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            final Future<Object?> restored = res(one.restore());
            await _settle();
            write.release.complete();
            expect(await moved, isNull);
            expect(await restored, isNull);
            await _settle();
            expect(session.calls, <String>['write b']);
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );

            expect(
              await res(one.setPersistence(AuthPersistence.local)),
              isNull,
            );
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: 'b',
              inSession: null,
            );
          },
        );

        test(
          'control: restore() issued before the move: the retry deletes first, then the session is '
          'written',
          () async {
            final (FirebaseAuth one, _Store local, _Store session) =
                await owed();
            final Future<Object?> restored = res(one.restore());
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            expect(await restored, isNull);
            expect(await moved, isNull);
            expect(session.calls, <String>['delete', 'write b']);
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
          },
        );

        test(
          'control: the write of the move is refused: the entry stays and the retry deletes',
          () async {
            final (FirebaseAuth one, _Store local, _Store session) =
                await owed();
            final _Gate write = session.hold('write');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            final Future<Object?> restored = res(one.restore());
            await _settle();
            session.failWrites = true;
            write.release.complete();
            // Behind FallbackStorage the refused write is not an error: the session moves to its memory.
            expect(await moved, shim ? isNull : isA<_Refused>());
            expect(await restored, isNull);
            session.failWrites = false;
            await _settle();
            // The client sees the refused write and looks at the storage, which the retry has emptied.
            expect(session.calls, <String>[
              'write b',
              'delete',
              if (!shim) 'read',
            ]);
            expect(session.user(key), isNull);
            expect(letter(one.uid), 'b');
            expect(local.user(key), shim ? isNull : 'b');
            expect(await res(one.signOut()), isNull);
            expect(local.user(key), isNull);
            expect(session.user(key), isNull);
          },
        );

        for (final String at in <String>[
          'during the look',
          'during the delete of the old storage',
        ]) {
          test('restore() $at: the storage keeps the session', () async {
            final (FirebaseAuth one, _Store local, _Store session) =
                await owed();
            final _Gate held = at == 'during the look'
                ? local.hold('read')
                : local.hold('delete');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await held.entered.future;
            final Future<Object?> restored = res(one.restore());
            await _settle();
            held.release.complete();
            expect(await moved, isNull);
            expect(await restored, isNull);
            await _settle();
            expect(session.calls, isNot(contains('delete')));
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: 'b',
            );
            expect(await res(one.signOut()), isNull);
            expect(session.user(key), isNull);
          });
        }

        test(
          'restore() during the write, and a sign-out elsewhere found by the look: both storages end '
          'empty',
          () async {
            final (FirebaseAuth one, _Store local, _Store session) =
                await owed();
            final _Gate write = session.hold('write');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await write.entered.future;
            final Future<Object?> restored = res(one.restore());
            await _settle();
            local.elsewhere(key, null, notify: false);
            write.release.complete();
            expect(await moved, isNull);
            expect(await restored, isNull);
            await _settle();
            expect(session.calls, <String>['write b', 'delete']);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );
      });

      group('the moves of one instance run one after the other', () {
        const Map<String, AuthPersistence> byName = <String, AuthPersistence>{
          'local': AuthPersistence.local,
          'session': AuthPersistence.session,
          'none': AuthPersistence.none,
        };
        // "from>calls issued in one turn". "session!": the write to the session storage is refused until that move
        // has failed. "none!L": the local storage refuses deletes.
        for (final String spec in <String>[
          'local>session,local',
          'local>session,none',
          'local>none,session',
          'local>none,local',
          'local>session,session',
          'local>local,session',
          'local>session,local,session',
          'local>session,none,local',
          'local>session,local,none',
          'local>none,session,local',
          'session>local,none',
          'session>none,local',
          'session>local,session',
          'session>none,session',
          'session>local,none,session',
          'local>session!,none',
          'local>session!,local',
          'local>session,none!L',
          'local>session,local,signOut',
          'local>session,none,signOut',
        ]) {
          test('$spec: the tab ends on the storage of the last call, which alone holds the '
              'session', () async {
            final _Store local = _Store();
            final _Store session = _Store();
            final FirebaseAuth one = await signedInB(local, session);
            final List<String> steps = spec.split('>')[1].split(',');
            if (spec.startsWith('session>')) {
              await one.setPersistence(AuthPersistence.session);
            }
            final List<Future<Object?>> results = <Future<Object?>>[];
            for (final String step in steps) {
              if (step == 'signOut') {
                results.add(res(one.signOut()));
                continue;
              }
              if (step.endsWith('!')) {
                session.failWrites = true;
              }
              if (step.endsWith('!L')) {
                local.failDeletes = true;
              }
              results.add(
                res(
                  one.setPersistence(
                    byName[step.replaceAll(RegExp('!.*'), '')]!,
                  ),
                ),
              );
            }
            if (spec.contains('!,')) {
              unawaited(results.first.then((_) => session.failWrites = false));
            }
            final List<Object?> errors = <Object?>[
              for (final Future<Object?> result in results) await result,
            ];
            await _settle();

            final bool signedOut = steps.contains('signOut');
            final String last = steps
                .where((String step) => step != 'signOut')
                .last
                .replaceAll(RegExp('!.*'), '');
            if (spec.contains('!L')) {
              expect(errors, everyElement(isA<_Refused>()));
            } else if (spec.contains('!,')) {
              // Behind FallbackStorage a refused write of a session is not an error.
              expect(errors.first, shim ? isNull : isA<_Refused>());
              expect(
                errors.skip(1),
                everyElement(isNull),
                reason: 'the error of the first move does not reach the second',
              );
            } else {
              expect(errors, everyElement(isNull));
            }
            expectState(
              one,
              local,
              session,
              user: signedOut ? null : 'b',
              // The local storage that refuses deletes keeps the session until the sign-out below.
              inLocal: !signedOut && (last == 'local' || spec.contains('!L'))
                  ? 'b'
                  : null,
              inSession: !signedOut && last == 'session' ? 'b' : null,
            );
            if (!signedOut && last != 'none') {
              expect(
                await restart(local, session, byName[last]!),
                'b',
                reason: 'a start on the storage of the last call',
              );
            }

            local.failDeletes = false;
            expect(await res(one.signOut()), isNull);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          });
        }

        test(
          'N7, Z1: setPersistence(session) and setPersistence(none) in one turn: the session '
          'storage is emptied',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final Future<Object?> first = res(
              one.setPersistence(AuthPersistence.session),
            );
            final Future<Object?> second = res(
              one.setPersistence(AuthPersistence.none),
            );
            expect(await first, isNull);
            expect(await second, isNull);
            expectState(
              one,
              local,
              session,
              user: 'b',
              inLocal: null,
              inSession: null,
            );
            expect(session.calls, <String>['write b', 'delete']);
            expect(
              await restart(local, session, AuthPersistence.session),
              isNull,
            );
          },
        );

        test(
          'Z1 with the first move held and a signOut() behind both',
          () async {
            final _Store local = _Store();
            final _Plain session = _Plain();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate write = session.hold('write');
            final Future<Object?> first = res(
              one.setPersistence(AuthPersistence.session),
            );
            final Future<Object?> second = res(
              one.setPersistence(AuthPersistence.none),
            );
            final Future<Object?> out = res(one.signOut());
            await _settle();
            write.release.complete();
            expect(await first, isNull);
            expect(await second, isNull);
            expect(await out, isNull);
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        test(
          'two setStorage() in one turn: the second starts from the storage of the first',
          () async {
            final _Store local = _Store();
            final _Plain x = _Plain();
            final _Plain y = _Plain();
            final FirebaseAuth one = await signedInB(local, _Plain());
            final Future<Object?> first = res(one.setStorage(wrap(x)));
            final Future<Object?> second = res(one.setStorage(wrap(y)));
            expect(await first, isNull);
            expect(await second, isNull);
            expect(local.user(key), isNull);
            expect(x.user(key), isNull);
            expect(x.calls, <String>['write b', 'delete']);
            expect(y.user(key), 'b');
            expect(await res(one.signOut()), isNull);
            expect(y.user(key), isNull);
          },
        );

        test(
          'the first move held, a second waiting, then a sign-out elsewhere on the old storage: both '
          'return, signed out, all empty',
          () async {
            final _Store local = _Store();
            final _Store session = _Store();
            final FirebaseAuth one = await signedInB(local, session);
            final _Gate write = session.hold('write');
            final Future<Object?> first = res(
              one.setPersistence(AuthPersistence.session),
            );
            final Future<Object?> second = res(
              one.setPersistence(AuthPersistence.local),
            );
            await write.entered.future;
            local.elsewhere(key, null, notify: false);
            write.release.complete();
            expect(await first, isNull);
            expect(await second, isNull);
            await _settle();
            expectState(
              one,
              local,
              session,
              user: null,
              inLocal: null,
              inSession: null,
            );
          },
        );

        test(
          'a stored session, setPersistence(session) and restore() in one turn, either order: it ends '
          'on the session storage',
          () async {
            for (final bool moveFirst in <bool>[true, false]) {
              final _Store local = _Store();
              final _Store session = _Store();
              local.values[key] = _sessionOf(_uidB, 'refresh:$_uidB:1');
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              final List<Future<Object?>> calls = moveFirst
                  ? <Future<Object?>>[
                      res(one.setPersistence(AuthPersistence.session)),
                      res(one.restore()),
                    ]
                  : <Future<Object?>>[
                      res(one.restore()),
                      res(one.setPersistence(AuthPersistence.session)),
                    ];
              expect(await Future.wait(calls), <Object?>[null, null]);
              await _settle();
              expectState(
                one,
                local,
                session,
                user: 'b',
                inLocal: null,
                inSession: 'b',
              );
              await one.dispose();
            }
          },
        );

        group('dispose (review 2, F2)', () {
          Future<(FirebaseAuth, AuthStorage, _Plain local, _Plain session)>
          onTheSessionStorage() async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final AuthStorage sharedLocal = wrap(local);
            final FirebaseAuth one = make(sharedLocal, session: wrap(session));
            await one.restore();
            await signIn(one, 'b');
            await one.setPersistence(AuthPersistence.session);
            local.calls.clear();
            return (one, sharedLocal, local, session);
          }

          test(
            'a move that waited issues nothing after dispose(): the session a new instance stores '
            'meanwhile stays',
            () async {
              final (
                FirebaseAuth one,
                AuthStorage sharedLocal,
                _Plain local,
                _,
              ) = await onTheSessionStorage();
              final _Gate write = local.hold('write');
              final Future<Object?> first = res(
                one.setPersistence(AuthPersistence.local),
              );
              await write.entered.future;
              final Future<Object?> second = res(
                one.setPersistence(AuthPersistence.none),
              );
              await one.dispose();
              final FirebaseAuth two = make(
                sharedLocal,
                session: wrap(_Plain()),
              );
              final Future<Object?> signedIn = res(signIn(two, 'c'));
              await _settle();
              write.release.complete();
              expect(await first, isA<FirebaseAuthDisposedError>());
              expect(await second, isA<FirebaseAuthDisposedError>());
              expect(await signedIn, isNull);
              await _settle();
              expect(local.calls, <String>['write b', 'write c']);
              expect(local.user(key), 'c');
              expect(await restart(local), 'c');
            },
          );

          test(
            'a move with none under way starts in the call: setPersistence(none) and dispose() in '
            'one turn still send the delete to the local storage',
            () async {
              final (
                FirebaseAuth one,
                AuthStorage sharedLocal,
                _Plain local,
                _,
              ) = await onTheSessionStorage();
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.none),
              );
              expect(
                local.calls,
                <String>['delete'],
                reason: 'issued in the call, before anything else of this turn',
              );
              await one.dispose();
              final FirebaseAuth two = make(
                sharedLocal,
                session: wrap(_Plain()),
              );
              expect(await res(signIn(two, 'c')), isNull);
              expect(await moved, isA<FirebaseAuthDisposedError>());
              expect(local.calls, <String>['delete', 'write c']);
              expect(local.user(key), 'c');
            },
          );
        });

        group('re-entrancy', () {
          test(
            'D1: an authStateChanges listener awaits setPersistence when the look signs the tab '
            'out: no deadlock',
            () async {
              final _Store local = _Store();
              final _Store session = _Store();
              final FirebaseAuth one = await signedInB(local, session);
              final Completer<Object?> inner = Completer<Object?>();
              final StreamSubscription<Object?> listening = one
                  .authStateChanges()
                  .listen((Object? user) {
                    if (user == null && !inner.isCompleted) {
                      inner.complete(
                        res(one.setPersistence(AuthPersistence.local)),
                      );
                    }
                  });
              await _settle();
              local.elsewhere(key, null, notify: false);
              expect(
                await res(one.setPersistence(AuthPersistence.session)),
                isNull,
              );
              expect(await inner.future, isNull);
              await listening.cancel();
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
            },
          );

          test(
            'D2: a beforeAuthStateChanged callback of a signOut awaits setPersistence while a '
            'move is held: no deadlock',
            () async {
              final _Store local = _Store();
              final _Store session = _Store();
              final FirebaseAuth one = await signedInB(local, session);
              Object? inner = 'not called';
              one.beforeAuthStateChanged((Object? user) async {
                inner = await res(one.setPersistence(AuthPersistence.none));
              });
              final _Gate write = session.hold('write');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await write.entered.future;
              final Future<Object?> out = res(one.signOut());
              await _settle();
              write.release.complete();
              expect(await moved, isNull);
              expect(await out, isNull);
              expect(inner, isNull);
              expectState(
                one,
                local,
                session,
                user: null,
                inLocal: null,
                inSession: null,
              );
            },
          );

          test(
            'pinned (D3), the cost of the queue: a storage whose write awaits a move of the same '
            'instance hangs both',
            () async {
              final _Store local = _Store();
              final _Reentrant session = _Reentrant();
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await one.restore();
              await signIn(one, 'b');
              final _Outcome inner = _Outcome();
              session.onWrite = () async {
                inner.error = await res(
                  one.setPersistence(AuthPersistence.local),
                );
                inner.done = true;
              };
              final _Outcome moved = watch(
                one.setPersistence(AuthPersistence.session),
              );
              await Future<void>.delayed(const Duration(milliseconds: 100));
              expect(moved.done, isFalse);
              expect(inner.done, isFalse);
              expect(session.calls, <String>['write b']);
            },
          );
        });

        test(
          'review 2, F3: the error of a move nobody awaits reaches the zone',
          () async {
            final List<Object> zoneErrors = <Object>[];
            final _Store local = _Store();
            final _Plain session = _Plain();
            await runZonedGuarded(() async {
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await one.restore();
              await signIn(one, 'b');
              // The delete from the old storage: an error also behind FallbackStorage.
              local.failDeletes = true;
              unawaited(one.setPersistence(AuthPersistence.session));
              await _settle();
            }, (Object e, StackTrace _) => zoneErrors.add(e));
            await _settle();
            expect(zoneErrors, <Matcher>[isA<_Refused>()]);
          },
        );
      });

      group(
        'a sign-in that could not be stored, then restore() and signOut() (P-1)',
        () {
          // Y1 of the code review. Without the shim the refused write is thrown (session-not-saved) and the client
          // deletes the earlier session A in the same turn; behind the shim the write is not an error and the
          // sessions are in memory from then on.
          for (final String mode in <String>[
            'restore',
            'no restore',
            'owed + restore',
            'owed, no restore',
            'restore twice, then a token refresh',
          ]) {
            test(
              'Y1, $mode: the earlier session is gone after the sign-out (without the shim: already with '
              'the refused write), the next start restores nobody',
              () async {
                final _Plain local = _Plain();
                final FirebaseAuth one = make(wrap(local));
                await signIn(one, 'a');
                if (mode.startsWith('owed')) {
                  local.failDeletes = true;
                  expect(await res(one.signOut()), isA<_Refused>());
                  local.failDeletes = false;
                }
                local.failWrites = true;
                expect(await res(signIn(one, 'b')), shim ? isNull : _notSaved);
                local.failWrites = false;
                if (!shim) {
                  expect(
                    local.user(key),
                    isNull,
                    reason: 'the earlier session went with the refused write',
                  );
                }
                if (mode.contains('restore') && !mode.contains('no restore')) {
                  expect(await res(one.restore()), isNull);
                }
                if (mode.startsWith('restore twice')) {
                  expect(await res(one.restore()), isNull);
                  expect(
                    await res(one.getAccessToken(forceRefresh: true)),
                    isNull,
                  );
                  await _settle();
                  if (!shim) {
                    expect(
                      local.user(key),
                      'b',
                      reason: 'the refreshed session is written',
                    );
                  }
                }
                expect(letter(one.uid), 'b');
                expect(await res(one.signOut()), isNull);
                await _settle();
                expect(local.user(key), isNull);
                expect(local.calls.last, 'delete');
                expect(await res(one.signOut()), isNull);
                expect(await restart(local), isNull);
              },
            );
          }

          // The cases below need the refused write to reach the client and a read of the store: without the shim.
          if (!shim) {
            group('', () {
              test(
                'review 2, A1: a token-refresh write is waiting when the read of the restore returns: it '
                'is written, and the sign-out deletes',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(local);
                  await signIn(one, 'a');
                  local.failWrites = true;
                  expect(await res(signIn(one, 'b')), _notSaved);
                  local.failWrites = false;
                  final _Gate read = local.hold('read');
                  final Future<Object?> restored = res(one.restore());
                  await read.entered.future;
                  final Future<Object?> refreshed = res(
                    one.getAccessToken(forceRefresh: true),
                  );
                  await _settle();
                  read.release.complete();
                  expect(await restored, isNull);
                  expect(await refreshed, isNull);
                  await _settle();
                  expect(local.calls, <String>[
                    'write a',
                    'write b',
                    // Of the earlier session, in the turn of the refused write.
                    'delete',
                    'read',
                    'write b',
                  ]);
                  expect(local.user(key), 'b');
                  expect(await res(one.signOut()), isNull);
                  expect(local.calls.last, 'delete');
                  expect(local.user(key), isNull);
                  expect(await restart(local), isNull);
                },
              );

              test(
                'review 2, A1o: the same with the delete of A owed',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(local);
                  await signIn(one, 'a');
                  local.failDeletes = true;
                  expect(await res(one.signOut()), isA<_Refused>());
                  local.failDeletes = false;
                  local.failWrites = true;
                  expect(await res(signIn(one, 'b')), _notSaved);
                  local.failWrites = false;
                  final _Gate read = local.hold('read');
                  final Future<Object?> restored = res(one.restore());
                  await read.entered.future;
                  final Future<Object?> refreshed = res(
                    one.getAccessToken(forceRefresh: true),
                  );
                  await _settle();
                  read.release.complete();
                  expect(await restored, isNull);
                  expect(await refreshed, isNull);
                  await _settle();
                  expect(local.user(key), 'b');
                  expect(await res(one.signOut()), isNull);
                  expect(local.user(key), isNull);
                  expect(await restart(local), isNull);
                },
              );

              test(
                'review 2, A2: restore() issued while the refused write is under way: the delete of the '
                'earlier session comes before its read, and the sign-out deletes',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(local);
                  await signIn(one, 'a');
                  final _Gate write = local.hold('write');
                  final Future<Object?> signedIn = res(signIn(one, 'b'));
                  await write.entered.future;
                  local.failWrites = true;
                  final Future<Object?> restored = res(one.restore());
                  await _settle();
                  write.release.complete();
                  expect(await signedIn, _notSaved);
                  local.failWrites = false;
                  expect(await restored, isNull);
                  await _settle();
                  expect(letter(one.uid), 'b');
                  expect(
                    local.user(key),
                    isNull,
                    reason: 'the earlier session went with the refused write',
                  );
                  expect(await res(one.signOut()), isNull);
                  expect(local.calls, <String>[
                    'write a',
                    'write b',
                    'delete',
                    'read',
                    'delete',
                  ]);
                  expect(await restart(local), isNull);
                },
              );

              test(
                'control for the second line (H1): the delete of A is owed, another instance restores A, '
                'the dropped delete keeps the owed entry and the sign-out deletes. ACCEPTED: the other '
                'instance stays A in memory',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(local);
                  await signIn(one, 'a');
                  local.failDeletes = true;
                  expect(await res(one.signOut()), isA<_Refused>());
                  local.failWrites = true;
                  // The delete of the earlier session that follows the refused write is refused too: A stays.
                  expect(await res(signIn(one, 'b')), _notSaved);
                  local
                    ..failDeletes = false
                    ..failWrites = false;
                  final FirebaseAuth two = make(local);
                  await two.restore();
                  expect(letter(two.uid), 'a');
                  expect(await res(one.signOut()), isNull);
                  await _settle();
                  expect(local.calls, <String>[
                    'write a',
                    'delete',
                    'write b',
                    'delete',
                    'read',
                    'delete',
                  ]);
                  expect(local.user(key), isNull);
                  expect(letter(two.uid), 'a');
                  expect(await restart(local), isNull);
                },
              );

              // Review 2, A3. The earlier session A is deleted with the refused write, so nothing of this instance
              // is stored and what another instance stores afterwards is left alone. When that delete is refused
              // too it is owed, and an owed delete cannot tell the C of the other instance from what it owes.
              for (final bool deleted in <bool>[true, false]) {
                final String premise = deleted
                    ? 'the earlier session went with the refused write'
                    : 'the delete of the earlier session was refused too';
                test(
                  '${deleted ? '' : 'ACCEPTED '}(review 2, A3), $premise: another instance signed C in on the '
                  'same storage since: the sign-out here ${deleted ? 'leaves C' : 'deletes C'}',
                  () async {
                    final _Plain local = _Plain();
                    final FirebaseAuth one = make(local);
                    await signIn(one, 'a');
                    local
                      ..failWrites = true
                      ..failDeletes = !deleted;
                    expect(await res(signIn(one, 'b')), _notSaved);
                    local
                      ..failWrites = false
                      ..failDeletes = false;
                    expect(local.user(key), deleted ? null : 'a');
                    final FirebaseAuth two = make(local);
                    await signIn(two, 'c');
                    expect(await res(one.restore()), isNull);
                    expect(local.user(key), 'c');
                    expect(await res(one.signOut()), isNull);
                    await _settle();
                    expect(local.user(key), deleted ? 'c' : null);
                    expect(
                      letter(two.uid),
                      'c',
                      reason: deleted ? null : 'in memory, nothing stored',
                    );
                    expect(await restart(local), deleted ? 'c' : null);
                  },
                );

                test(
                  '${deleted ? '' : 'ACCEPTED '}(review 2, A3), $premise: the same, and a token refresh here: '
                  'the session that could not be stored is ${deleted ? 'not ' : ''}written over C',
                  () async {
                    final _Plain local = _Plain();
                    final FirebaseAuth one = make(local);
                    await signIn(one, 'a');
                    local
                      ..failWrites = true
                      ..failDeletes = !deleted;
                    expect(await res(signIn(one, 'b')), _notSaved);
                    local
                      ..failWrites = false
                      ..failDeletes = false;
                    final FirebaseAuth two = make(local);
                    await signIn(two, 'c');
                    expect(await res(one.restore()), isNull);
                    expect(
                      await res(one.getAccessToken(forceRefresh: true)),
                      isNull,
                    );
                    await _settle();
                    expect(local.user(key), deleted ? 'c' : 'b');
                    expect(letter(one.uid), 'b');
                    expect(await res(one.signOut()), isNull);
                    await _settle();
                    expect(local.user(key), deleted ? 'c' : null);
                    expect(letter(two.uid), 'c');
                  },
                );
              }

              test(
                'code review F3: the refused write was followed by a sign-out whose delete was dropped and '
                'a restore that took over the session of another instance: nothing is unsaved any more, '
                'and a token refresh does not write over a newer sign-in of that instance',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(local);
                  await one.restore();
                  await signIn(one, 'a');
                  local.failWrites = true;
                  await res(one.getAccessToken(forceRefresh: true));
                  local.failWrites = false;
                  final FirebaseAuth two = make(local);
                  await signIn(two, 'c');
                  expect(await res(one.signOut()), isNull);
                  await one.restore();
                  expect(letter(one.uid), 'c', reason: 'control: took C over');
                  expect(local.user(key), 'c', reason: 'control: not deleted');
                  // In the order of the lane: two signs B in, the read of a restore of one, its token refresh.
                  final _Gate write = local.hold('write');
                  final Future<Object?> signedIn = res(signIn(two, 'b'));
                  await write.entered.future;
                  final Future<Object?> restored = res(one.restore());
                  final Future<Object?> refreshed = res(
                    one.getAccessToken(forceRefresh: true),
                  );
                  await _settle();
                  write.release.complete();
                  expect(await signedIn, isNull);
                  expect(await restored, isNull);
                  await refreshed;
                  await _settle();
                  expect(local.user(key), 'b');
                  expect(await restart(local), 'b');
                },
              );

              test(
                'code review: a write that succeeds ends the "write failed" state, also when the session '
                'changed meanwhile: the next read tells the lane what the storage holds, and an update is '
                'not written over the sign-in of another instance',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(local);
                  await one.restore();
                  await signIn(one, 'a');
                  local.failWrites = true;
                  await res(one.getAccessToken(forceRefresh: true));
                  local.failWrites = false;
                  final FirebaseAuth two = make(local);
                  // In the order of the lane: the sign-in of B here (stored), its token refresh (stored; the
                  // session is a newer one by then), two signs C in, the read of a restore here, a reload here.
                  final _Gate first = local.hold('write');
                  final _Gate second = local.hold('write');
                  final Future<Object?> signedIn = res(signIn(one, 'b'));
                  await first.entered.future;
                  final Future<Object?> refreshed = res(
                    one.getAccessToken(forceRefresh: true),
                  );
                  await _settle();
                  first.release.complete();
                  await second.entered.future;
                  final Future<Object?> other = res(signIn(two, 'c'));
                  await _settle();
                  final Future<Object?> restored = res(one.restore());
                  final Future<Object?> reloaded = res(one.reload());
                  await _settle();
                  second.release.complete();
                  expect(await signedIn, isNull);
                  expect(await other, isNull);
                  expect(await restored, isNull);
                  expect(await refreshed, isNull);
                  expect(await reloaded, isNull);
                  await _settle();
                  expect(local.calls, <String>[
                    'read',
                    'write a',
                    'write a',
                    'write b',
                    'write b',
                    'write c',
                    'read',
                  ]);
                  expect(local.user(key), 'c');
                },
              );

              for (final String target in <String>['none', 'session']) {
                for (final int distance in <int>[0, 1]) {
                  test(
                    'code review F4 (fuzz seed 1428): B is stored, the sign-in of C could not be stored '
                    'and neither could B be deleted with it, setPersistence($target), $distance microtasks '
                    'later a restore() whose read is slow: the move deletes B and a new start restores nobody',
                    () async {
                      final _Plain local = _Plain();
                      final _Plain session = _Plain();
                      final FirebaseAuth one = make(local, session: session);
                      await one.restore();
                      await signIn(one, 'b');
                      // The delete of B that follows the refused write is refused too, and owed.
                      local
                        ..failWrites = true
                        ..failDeletes = true;
                      expect(await res(signIn(one, 'c')), _notSaved);
                      local.failDeletes = false;
                      expect(local.user(key), 'b');
                      final _Gate read = local.hold('read');
                      final Future<Object?> moved = res(
                        one.setPersistence(
                          target == 'none'
                              ? AuthPersistence.none
                              : AuthPersistence.session,
                        ),
                      );
                      for (int i = 0; i < distance; i++) {
                        await Future<void>.microtask(() {});
                      }
                      final Future<Object?> restored = res(one.restore());
                      // The read of the old storage is held, when one is made: with the delete of B owed, a
                      // move that started first deletes without reading, and the restore reads the new storage.
                      await _settle();
                      expect(read.entered.isCompleted, distance == 0);
                      read.release.complete();
                      expect(await moved, isNull);
                      expect(await restored, isNull);
                      await _settle();
                      local.failWrites = false;
                      expect(letter(one.uid), 'c');
                      expect(local.user(key), isNull);
                      expect(await res(one.signOut()), isNull);
                      await _settle();
                      expect(local.user(key), isNull);
                      expect(session.user(key), isNull);
                      expect(await restart(local, session), isNull);
                    },
                  );
                }
              }
            });
          }
        },
      );
    });
  }
}
