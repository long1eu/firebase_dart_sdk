// The residuals of the storage ordering of FirebaseAuth: what is left on a storage after a write of a move
// failed (G), what the lane knows of each storage and which users this instance may have left there (L), and a
// deleteCurrentUser() in flight at dispose() (K). Every case of the design, of its two reviews and of their
// probes, with the storage FirebaseAuth.forApp builds (a FallbackStorage per client, "shim"), with one
// FallbackStorage shared by the clients ("shim-shared"), and with the bare store ("plain"). The bare store runs
// twice: with the delete that follows a refused write of a sign-in refused too, and with that delete working.
//
// A test named ACCEPTED pins a known residual: it shows what happens today, not what should.
//
// In the shim modes several cases end differently from "plain" (a title says "plain:" where it names an outcome),
// and are pinned as they are: the wrapper handles a refused write itself (it keeps the session in memory and
// deletes the key), so the client sees no failure; and with one wrapper per client the client sees two storages
// over one store, and cannot know that a session written through the other wrapper is not its own.
//
// The client is the real one and so is FallbackStorage; the stores and the backend are the only fakes. The same
// cases run against the client alone in firebase_auth_providers_dart/test/auth_residuals_test.dart: keep the two
// files in step.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show
        AuthPersistence,
        AuthStorage,
        FileAuthStorage,
        FirebaseAuthException,
        FirebaseAuth,
        FirebaseAuthSessionNotSavedException,
        ObservableAuthStorage;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'fake_backend.dart';

import 'fakes.dart';

const String apiKeyOfTests = 'AIzaApiKeyKeptOutOfTheLogs';

class _Refused implements Exception {
  const _Refused(this.operation);

  final String operation;

  @override
  String toString() => 'refused $operation';
}

/// Holds the next call of [kind] (`read`, `write` or `delete`) of a [_Plain] until [release] completes.
class _Gate {
  _Gate(this.kind);

  final String kind;
  bool used = false;
  final Completer<void> entered = Completer<void>();
  final Completer<void> release = Completer<void>();
}

/// A store that records its calls, by the letter of the user (`write b`, `read`, `delete`), and can refuse them.
class _Plain implements AuthStorage {
  final Map<String, String> values = <String, String>{};
  final List<String> calls = <String>[];

  /// Session writes are refused; nothing is stored.
  bool failWrites = false;

  /// Session writes are stored, and then throw.
  bool landThenFail = false;
  bool failDeletes = false;
  bool failReads = false;

  /// What [failDeleteAfterRefusedWrite] starts as: on for the bare store, off behind `FallbackStorage` (which
  /// deletes the key itself after a refused write).
  static bool olderSessionStays = false;

  /// A store that refuses a session write refuses the delete that comes right after it too (the delete a client
  /// issues when the write of a sign-in failed), so the older session stays, as these cases need it. Off: that
  /// delete works.
  bool failDeleteAfterRefusedWrite = olderSessionStays;
  bool _refusedWrite = false;

  /// Throws an [Error] in the place of an [Exception]: `FallbackStorage` lets it through.
  bool asError = false;
  final List<_Gate> _gates = <_Gate>[];

  _Gate hold(String kind) {
    final _Gate gate = _Gate(kind);
    _gates.add(gate);
    return gate;
  }

  static String _letter(String value) =>
      RegExp('"uid":"uid-of-(.)@').firstMatch(value)?[1] ?? '?';

  /// The letter of the user whose session is stored, or null.
  String? user(String key) =>
      values[key] == null ? null : _letter(values[key]!);

  Never _refuse(String operation) => asError
      ? throw StateError('refused $operation')
      : throw _Refused(operation);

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
    _refusedWrite = false;
    await _wait('read');
    if (failReads) {
      _refuse('read');
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    calls.add(value == null ? 'delete' : 'write ${_letter(value)}');
    final bool afterRefusedWrite = _refusedWrite;
    _refusedWrite = false;
    await _wait(value == null ? 'delete' : 'write');
    if (value == null) {
      if (failDeletes || (afterRefusedWrite && failDeleteAfterRefusedWrite)) {
        _refuse('delete');
      }
      values.remove(key);
      return;
    }
    if (failWrites) {
      _refusedWrite = true;
      _refuse('write');
    }
    values[key] = value;
    if (landThenFail) {
      _refusedWrite = true;
      _refuse('write (after it landed)');
    }
  }
}

/// A store that reports changes, as a browser's does for the writes of other tabs.
class _Store extends _Plain implements ObservableAuthStorage {
  final StreamController<String> _changes = StreamController<String>.broadcast(
    sync: true,
  );

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => writeIfByReadThenWrite(this, key, value, replaces);

  @override
  Stream<void> changes(String key) =>
      _changes.stream.where((String changed) => changed == key);

  void notify(String key) => _changes.add(key);

  /// A write of another tab, or of another process.
  void elsewhere(String key, String? value, {bool notify = true}) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    if (notify) {
      this.notify(key);
    }
  }
}

/// A storage object with value equality: equal to the others over the same store, or, with [equalToAll], to every
/// other one.
class _Eq implements AuthStorage {
  _Eq(this.inner, {this.equalToAll = false});

  final _Plain inner;
  final bool equalToAll;

  @override
  Future<String?> read(String key) => inner.read(key);

  @override
  Future<void> write(String key, String? value) => inner.write(key, value);

  @override
  bool operator ==(Object other) =>
      other is _Eq &&
      (equalToAll && other.equalToAll || identical(other.inner, inner));

  @override
  int get hashCode => equalToAll ? 0 : identityHashCode(inner);
}

/// The file storage, with reads that can fail.
class _File extends FileAuthStorage {
  _File(super.path);

  bool failReads = false;

  @override
  Future<String?> read(String key) => failReads
      ? Future<String?>.error(FileSystemException('cannot read', path))
      : super.read(key);
}

/// Holds the answer of `accounts:delete` until [answer] completes: the backend has deleted the account by then.
class _SlowDelete extends http.BaseClient {
  _SlowDelete(this.inner);

  final http.Client inner;
  Completer<void>? answer;
  final Completer<void> asked = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final http.StreamedResponse response = await inner.send(request);
    final Completer<void>? wait = answer;
    if (wait != null && request.url.path.endsWith('accounts:delete')) {
      asked.complete();
      await wait.future;
    }
    return response;
  }
}

/// The stored session of the user [who] (a letter), as another tab or process writes it.
String _sessionOf(String who) =>
    '{"version":2,"uid":"uid-of-$who@example.com",'
    '"refreshToken":"refresh:uid-of-$who@example.com:ext"}';

Future<void> _settle() async {
  for (int i = 0; i < 15; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

int _serialOfKey = 0;

Future<Object?> res(Future<Object?> call) =>
    call.then<Object?>((_) => null, onError: (Object e) => e);

/// A short name of what a call threw: `ok`, the code of a [FirebaseAuthException], or the text of the error.
String err(Object? error) => switch (error) {
  null => 'ok',
  FirebaseAuthSessionNotSavedException(:final Object storageError) =>
    'not saved (${err(storageError)})',
  FirebaseAuthException(:final String code) => 'auth/$code',
  StateError(:final String message) => 'StateError($message)',
  _ => '$error',
};

/// The letter of the user with [uid].
String? letter(String? uid) => uid?.substring(7, 8);

final FakeBackend _backend = FakeBackend();

void main() {
  final List<FirebaseAuth> clients = <FirebaseAuth>[];
  late String key;
  late _SlowDelete slow;
  // The backend ends every session: a token refresh answers TOKEN_EXPIRED.
  bool revoked = false;
  final http.Client backendClient = _backend.client;

  setUp(() {
    key = 'residuals:${_serialOfKey++}';
    revoked = false;
    slow = _SlowDelete(_backend.client);
    int serial = 5000;
    _backend.override = (http.Request request) {
      if (request.url.path.endsWith('accounts:delete')) {
        return jsonResponse(<String, Object?>{});
      }
      if (!request.url.path.endsWith('/token')) {
        return null;
      }
      if (revoked) {
        return errorResponse('TOKEN_EXPIRED');
      }
      // A new refresh token with every refresh, so that a refresh writes the session.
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
      apiKey: apiKeyOfTests,
      storage: storage,
      sessionStorage: session,
      persistence: persistence,
      storageKey: key,
      httpClient: slow,
    );
    clients.add(client);
    return client;
  }

  Future<void> signIn(FirebaseAuth client, String who) => client
      .signInWithEmailAndPassword(email: '$who@example.com', password: 'pw');

  // The bare store runs twice: with the delete that follows a refused write refused too (the older session stays,
  // the rarer branch most cases here need), and with that delete working (the common branch).
  for (final (String mode, bool olderStays) in <(String, bool)>[
    ('plain', true),
    ('plain', false),
    ('shim', false),
    ('shim-shared', false),
  ]) {
    final bool shim = mode != 'plain';
    // 'shim': one wrapper per client and storage, as forApp builds them. 'shim-shared': one wrapper per store.
    final Map<_Plain, AuthStorage> shared = <_Plain, AuthStorage>{};
    AuthStorage wrap(_Plain store) => !shim
        ? store
        : mode == 'shim'
        ? FallbackStorage(store)
        : shared.putIfAbsent(store, () => FallbackStorage(store));

    /// Checks a line of what happened against [want]: the line, or the lines by case ([of]) and then by mode.
    void expectLine(String actual, Object want, {String? of}) {
      Object expected = want;
      if (of != null) {
        expected = (expected as Map<String, Object>)[of]!;
      }
      if (expected is Map<String, String>) {
        expected = expected[mode]!;
      }
      expect(actual, expected);
    }

    /// The user a new instance restores from the stores.
    Future<String?> restart(
      _Plain local, [
      _Plain? session,
      AuthPersistence persistence = AuthPersistence.local,
    ]) async {
      final FirebaseAuth next = make(
        shim ? FallbackStorage(local) : local,
        session: session == null
            ? null
            : (shim ? FallbackStorage(session) : session),
        persistence: persistence,
      );
      await next.restore();
      final String? user = letter(next.uid);
      await next.dispose();
      return user;
    }

    group(
      '[$mode]${shim || olderStays ? '' : ' (the delete after a refused write works)'}',
      () {
        setUp(() {
          shared.clear();
          _Plain.olderSessionStays = olderStays;
        });

        /// B on local; a move to the session storage; A signs in during the move; the second pass (the write of
        /// A) is refused, or lands and then fails.
        Future<(FirebaseAuth, Object?)> failedSecondPass(
          _Plain local,
          _Plain session, {
          bool lands = false,
        }) async {
          final FirebaseAuth one = make(wrap(local), session: wrap(session));
          await signIn(one, 'b');
          final _Gate first = session.hold('write');
          final Future<Object?> moved = res(
            one.setPersistence(AuthPersistence.session),
          );
          await first.entered.future;
          final _Gate second = session.hold('write');
          unawaited(res(signIn(one, 'a')));
          await _settle();
          first.release.complete();
          await second.entered.future;
          if (lands) {
            session.landThenFail = true;
          } else {
            session.failWrites = true;
          }
          second.release.complete();
          final Object? error = await moved;
          session
            ..landThenFail = false
            ..failWrites = false;
          await _settle();
          return (one, error);
        }

        group('G, the refused first write of a move (X5g):', () {
          for (final String how in <String>[
            'lands, then throws',
            'refused',
            'lands, then throws; reads fail',
            'refused; reads and deletes fail too',
          ]) {
            test('G1: the write to the target: $how', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              session
                ..landThenFail = how.startsWith('lands')
                ..failWrites = how.startsWith('refused')
                ..failReads = how.contains('reads')
                ..failDeletes = how.contains('deletes');
              final Object? moved = await res(
                one.setPersistence(AuthPersistence.session),
              );
              expectLine(
                'move: ${err(moved)}; user=${letter(one.uid)} local=${local.user(key)} '
                'session=${session.user(key)} sessionCalls=${session.calls}',
                <String, Object>{
                  'lands, then throws': <String, String>{
                    'plain':
                        'move: refused write (after it landed); user=b local=b session=null sessionCalls=[write b, read, delete]',
                    'shim':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                    'shim-shared':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                  },
                  'refused': <String, String>{
                    'plain':
                        'move: refused write; user=b local=b session=null sessionCalls=[write b, read]',
                    'shim':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                    'shim-shared':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                  },
                  'lands, then throws; reads fail': <String, String>{
                    'plain':
                        'move: refused write (after it landed); user=b local=b session=null sessionCalls=[write b, read, delete]',
                    'shim':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                    'shim-shared':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                  },
                  'refused; reads and deletes fail too': <String, String>{
                    'plain':
                        'move: refused write; user=b local=b session=null sessionCalls=[write b, read, delete]',
                    'shim':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                    'shim-shared':
                        'move: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                  },
                },
                of: how,
              );
              final Object? out = await res(one.signOut());
              session
                ..landThenFail = false
                ..failWrites = false
                ..failReads = false
                ..failDeletes = false;
              expectLine(
                'signOut: ${err(out)}; local=${local.user(key)} session=${session.user(key)} '
                'sessionCalls=${session.calls}',
                <String, Object>{
                  'lands, then throws': <String, String>{
                    'plain':
                        'signOut: ok; local=null session=null sessionCalls=[write b, read, delete]',
                    'shim':
                        'signOut: ok; local=null session=null sessionCalls=[write b, delete, delete]',
                    'shim-shared':
                        'signOut: ok; local=null session=null sessionCalls=[write b, delete, delete]',
                  },
                  'refused': <String, String>{
                    'plain':
                        'signOut: ok; local=null session=null sessionCalls=[write b, read]',
                    'shim':
                        'signOut: ok; local=null session=null sessionCalls=[write b, delete, delete]',
                    'shim-shared':
                        'signOut: ok; local=null session=null sessionCalls=[write b, delete, delete]',
                  },
                  'lands, then throws; reads fail': <String, String>{
                    'plain':
                        'signOut: ok; local=null session=null sessionCalls=[write b, read, delete]',
                    'shim':
                        'signOut: ok; local=null session=null sessionCalls=[write b, delete, delete]',
                    'shim-shared':
                        'signOut: ok; local=null session=null sessionCalls=[write b, delete, delete]',
                  },
                  'refused; reads and deletes fail too': <String, String>{
                    'plain':
                        'signOut: refused delete; local=null session=null sessionCalls=[write b, read, delete, delete]',
                    'shim':
                        'signOut: refused delete; local=null session=null sessionCalls=[write b, delete, delete]',
                    'shim-shared':
                        'signOut: refused delete; local=null session=null sessionCalls=[write b, delete, delete]',
                  },
                },
                of: how,
              );
              // The store allows everything again.
              expect(await res(one.signOut()), isNull);
              expect(session.user(key), isNull);
              expect(
                await restart(local, session, AuthPersistence.session),
                isNull,
                reason: 'a start on the session storage restores nobody',
              );
            });
          }

          if (shim) {
            // Behind FallbackStorage a refused write is an Exception the wrapper handles itself (memory mode), so the
            // move does not fail. An Error passes through it: then the client looks, at the store itself.
            for (final String how in <String>[
              'lands, then throws',
              'refused',
            ]) {
              test('G1: the write to the target throws an Error: $how', () async {
                final _Plain local = _Plain();
                final _Plain session = _Plain()..asError = true;
                final FirebaseAuth one = make(
                  wrap(local),
                  session: wrap(session),
                );
                await signIn(one, 'b');
                session
                  ..landThenFail = how.startsWith('lands')
                  ..failWrites = how.startsWith('refused');
                final Object? moved = await res(
                  one.setPersistence(AuthPersistence.session),
                );
                session
                  ..landThenFail = false
                  ..failWrites = false;
                expectLine(
                  'move: ${err(moved)}; user=${letter(one.uid)} local=${local.user(key)} '
                  'session=${session.user(key)} sessionCalls=${session.calls}',
                  <String, Object>{
                    'lands, then throws':
                        'move: StateError(refused write (after it landed)); user=b local=b session=null sessionCalls=[write b, read, delete]',
                    'refused':
                        'move: StateError(refused write); user=b local=b session=null sessionCalls=[write b, read]',
                  },
                  of: how,
                );
                expect(await res(one.signOut()), isNull);
                expect(local.user(key), isNull);
                expect(session.user(key), isNull);
                expect(
                  await restart(local, session, AuthPersistence.session),
                  isNull,
                );
              });
            }
          }

          test('G2: the first pass lands, then fails; another instance signs C in '
              'there; signOut here (plain: C stays)', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            session.landThenFail = true;
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            session.landThenFail = false;
            final FirebaseAuth two = make(wrap(session));
            await signIn(two, 'c');
            final Object? out = await res(one.signOut());
            expectLine(
              'move: ${err(moved)}; signOut: ${err(out)}; local=${local.user(key)} '
              'session=${session.user(key)} two=${letter(two.uid)} sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'move: refused write (after it landed); signOut: ok; local=null session=c two=c sessionCalls=[write b, read, delete, write c]',
                'shim':
                    'move: ok; signOut: ok; local=null session=null two=c sessionCalls=[write b, delete, write c, delete]',
                'shim-shared':
                    'move: ok; signOut: ok; local=null session=null two=c sessionCalls=[write b, delete]',
              },
            );
          });

          test('G3: another instance has C on the target; the first pass is '
              'refused (plain: the look leaves C)', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth two = make(wrap(session));
            await signIn(two, 'c');
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            session.failWrites = true;
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            session.failWrites = false;
            final Object? out = await res(one.signOut());
            expectLine(
              'move: ${err(moved)}; signOut: ${err(out)}; local=${local.user(key)} '
              'session=${session.user(key)} two=${letter(two.uid)} sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'move: refused write; signOut: ok; local=null session=c two=c sessionCalls=[write c, write b, read]',
                'shim':
                    'move: ok; signOut: ok; local=null session=null two=c sessionCalls=[write c, write b, delete, delete]',
                'shim-shared':
                    'move: ok; signOut: ok; local=null session=null two=c sessionCalls=[write c, write b, delete, delete]',
              },
            );
          });

          test('G4: a signOut issued while the failed first pass is looked at', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            session.landThenFail = true;
            final _Gate look = session.hold('read');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            // Behind the wrapper the move does not fail and nothing is read.
            await Future.any(<Future<void>>[look.entered.future, _settle()]);
            final Future<Object?> out = res(one.signOut());
            await _settle();
            session.landThenFail = false;
            look.release.complete();
            expectLine(
              'move: ${err(await moved)}; signOut: ${err(await out)}; local=${local.user(key)} '
              'session=${session.user(key)} sessionCalls=${session.calls} localCalls=${local.calls}',
              <String, String>{
                'plain':
                    'move: refused write (after it landed); signOut: ok; local=null session=null sessionCalls=[write b, read, delete] localCalls=[write b, delete]',
                'shim':
                    'move: ok; signOut: ok; local=null session=null sessionCalls=[write b, delete, delete] localCalls=[write b, delete]',
                'shim-shared':
                    'move: ok; signOut: ok; local=null session=null sessionCalls=[write b, delete, delete] localCalls=[write b, delete]',
              },
            );
          });

          test('G5: the failed first pass, then the move again', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            session.landThenFail = true;
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            session.landThenFail = false;
            final Object? again = await res(
              one.setPersistence(AuthPersistence.session),
            );
            expectLine(
              'move: ${err(moved)}; again: ${err(again)}; user=${letter(one.uid)} '
              'local=${local.user(key)} session=${session.user(key)} sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'move: refused write (after it landed); again: ok; user=b local=null session=b sessionCalls=[write b, read, delete, write b]',
                'shim':
                    'move: ok; again: ok; user=b local=null session=null sessionCalls=[write b, delete]',
                'shim-shared':
                    'move: ok; again: ok; user=b local=null session=null sessionCalls=[write b, delete]',
              },
            );
            expect(await res(one.signOut()), isNull);
            expect(local.user(key), isNull);
            expect(session.user(key), isNull);
          });

          test('X5f: the second pass lands, then fails: cleaned inside the '
              'move', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final (FirebaseAuth one, Object? error) = await failedSecondPass(
              local,
              session,
              lands: true,
            );
            expectLine(
              'move: ${err(error)}; user=${letter(one.uid)} local=${local.user(key)} '
              'session=${session.user(key)} sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'move: refused write (after it landed); user=a local=a session=null sessionCalls=[write b, write a, read, delete]',
                'shim':
                    'move: ok; user=a local=null session=null sessionCalls=[write b, write a, delete]',
                'shim-shared':
                    'move: ok; user=a local=null session=null sessionCalls=[write b, write a, delete]',
              },
            );
            expect(await res(one.signOut()), isNull);
            expect(local.user(key), isNull);
            expect(session.user(key), isNull);
          });

          test('R1: an own older session under a refused sign-in write, an owed '
              'delete, then a refused move back: the retry still deletes', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'a');
            await res(one.setPersistence(AuthPersistence.session));
            session.failWrites = true;
            final Object? inB = await res(signIn(one, 'b'));
            session
              ..failWrites = false
              ..failDeletes = true;
            final Object? toLocal = await res(
              one.setPersistence(AuthPersistence.local),
            );
            session
              ..failDeletes = false
              ..failWrites = true;
            final Object? back = await res(
              one.setPersistence(AuthPersistence.session),
            );
            session.failWrites = false;
            final Object? out = await res(one.signOut());
            expectLine(
              'signIn b: ${err(inB)}; to local: ${err(toLocal)}; back: ${err(back)}; '
              'signOut: ${err(out)}; local=${local.user(key)} session=${session.user(key)} '
              'sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'signIn b: not saved (refused write); to local: refused delete; back: refused write; signOut: ok; local=null session=null sessionCalls=[write a, write b, delete, delete, write b, read, delete]',
                'shim':
                    'signIn b: ok; to local: refused delete; back: ok; signOut: ok; local=null session=null sessionCalls=[write a, write b, delete, delete, delete, delete]',
                'shim-shared':
                    'signIn b: ok; to local: refused delete; back: ok; signOut: ok; local=null session=null sessionCalls=[write a, write b, delete, delete, delete, delete]',
              },
            );
          });

          test('ACCEPTED (A3): the same user stored on the target by another '
              'instance; the first pass is refused (plain: the look deletes it)', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth two = make(wrap(session));
            await signIn(two, 'b');
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            session.failWrites = true;
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            session.failWrites = false;
            expectLine(
              'move: ${err(moved)}; one=${letter(one.uid)} two=${letter(two.uid)} '
              'local=${local.user(key)} session=${session.user(key)} sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'move: refused write; one=b two=b local=b session=null sessionCalls=[write b, write b, read, delete]',
                'shim':
                    'move: ok; one=b two=b local=null session=null sessionCalls=[write b, write b, delete]',
                'shim-shared':
                    'move: ok; one=b two=b local=null session=b sessionCalls=[write b, write b]',
              },
            );
            expectLine(
              'a start on the session store restores ${await restart(session)}',
              <String, String>{
                'plain': 'a start on the session store restores null',
                'shim': 'a start on the session store restores null',
                'shim-shared': 'a start on the session store restores b',
              },
            );
          });

          test('ACCEPTED (A3b): the same on a target that reports changes: the '
              'instance that follows the target is signed out', () async {
            final _Plain local = _Plain();
            final _Store session = _Store();
            final FirebaseAuth two = make(wrap(session));
            await signIn(two, 'b');
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            session.failWrites = true;
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            session.failWrites = false;
            // What a browser reports to the other tabs once the value changed.
            session.notify(key);
            await _settle();
            expectLine(
              'move: ${err(moved)}; one=${letter(one.uid)} two=${letter(two.uid)} '
              'local=${local.user(key)} session=${session.user(key)} sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'move: refused write; one=b two=null local=b session=null sessionCalls=[write b, write b, read, delete, read]',
                'shim':
                    'move: ok; one=b two=null local=null session=null sessionCalls=[write b, write b, delete, read]',
                'shim-shared':
                    'move: ok; one=b two=b local=null session=b sessionCalls=[write b, write b]',
              },
            );
          });

          test(
            'ACCEPTED (A4): another instance has C on the target; the first '
            'pass is refused and the look cannot read (plain: C is deleted)',
            () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth two = make(wrap(session));
              await signIn(two, 'c');
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              session
                ..failWrites = true
                ..failReads = true;
              final Object? moved = await res(
                one.setPersistence(AuthPersistence.session),
              );
              session
                ..failWrites = false
                ..failReads = false;
              expectLine(
                'move: ${err(moved)}; two=${letter(two.uid)} local=${local.user(key)} '
                'session=${session.user(key)} sessionCalls=${session.calls}',
                <String, String>{
                  'plain':
                      'move: refused write; two=c local=b session=null sessionCalls=[write c, write b, read, delete]',
                  'shim':
                      'move: ok; two=c local=null session=null sessionCalls=[write c, write b, delete]',
                  'shim-shared':
                      'move: ok; two=c local=null session=null sessionCalls=[write c, write b, delete]',
                },
              );
            },
          );

          test('B12 (decision 1): the target refuses the write, the read and the '
              'delete for good: the calls that retry owed deletes throw', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            session
              ..failWrites = true
              ..failReads = true
              ..failDeletes = true;
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            final Object? restored = await res(one.restore());
            final Object? token = await res(
              one.getAccessToken(forceRefresh: true),
            );
            final Object? same = await res(
              one.setPersistence(AuthPersistence.local),
            );
            final _Plain third = _Plain();
            final Object? other = await res(one.setStorage(wrap(third)));
            final Object? inC = await res(signIn(one, 'c'));
            final Object? out = await res(one.signOut());
            final Object? out2 = await res(one.signOut());
            final Object? restored2 = await res(one.restore());
            expectLine(
              'move: ${err(moved)}; restore: ${err(restored)}; refresh: ${err(token)}; '
              'setPersistence(local, in use): ${err(same)}; setStorage(third): ${err(other)} '
              '(third=${third.user(key)}); signIn c: ${err(inC)}; signOut: ${err(out)}; '
              'signOut again: ${err(out2)}; restore: ${err(restored2)}; sessionCalls=${session.calls}',
              <String, String>{
                'plain':
                    'move: refused write; restore: refused delete; refresh: ok; setPersistence(local, in use): refused delete; setStorage(third): refused delete (third=null); signIn c: ok; signOut: refused delete; signOut again: refused delete; restore: refused delete; sessionCalls=[write b, read, delete, delete, delete, delete, delete, delete, delete]',
                'shim':
                    'move: ok; restore: ok; refresh: ok; setPersistence(local, in use): refused delete; setStorage(third): refused delete (third=null); signIn c: ok; signOut: refused delete; signOut again: refused delete; restore: refused delete; sessionCalls=[write b, delete, delete, delete, delete, delete, delete, delete]',
                'shim-shared':
                    'move: ok; restore: ok; refresh: ok; setPersistence(local, in use): refused delete; setStorage(third): refused delete (third=null); signIn c: ok; signOut: refused delete; signOut again: refused delete; restore: refused delete; sessionCalls=[write b, delete, delete, delete, delete, delete, delete, delete]',
              },
            );
            // Once the store allows the delete, nothing is owed any more.
            session
              ..failWrites = false
              ..failReads = false
              ..failDeletes = false;
            expect(await res(one.signOut()), isNull);
            expect(await res(one.restore()), isNull);
            expect(session.user(key), isNull);
          });

          test(
            'B14: the look runs after dispose; a new instance signed the same '
            'user in on the target behind it (plain: that session stays)',
            () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              session.landThenFail = true;
              final _Gate look = session.hold('read');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await Future.any(<Future<void>>[look.entered.future, _settle()]);
              session.landThenFail = false;
              await one.dispose();
              final FirebaseAuth two = make(wrap(session));
              final Future<Object?> inB = res(signIn(two, 'b'));
              await _settle();
              look.release.complete();
              expectLine(
                'move: ${err(await moved)}; signIn two: ${err(await inB)}; two=${letter(two.uid)} '
                'session=${session.user(key)} sessionCalls=${session.calls}',
                <String, String>{
                  'plain':
                      'move: refused write (after it landed); signIn two: ok; two=b session=b sessionCalls=[write b, read, delete, write b]',
                  'shim':
                      'move: ok; signIn two: ok; two=b session=b sessionCalls=[write b, delete, write b]',
                  'shim-shared':
                      'move: ok; signIn two: ok; two=b session=null sessionCalls=[write b, delete]',
                },
              );
            },
          );

          if (mode == 'plain') {
            test('G6: look and delete are one turn of the lane: a sign-in of '
                'another instance issued while the look reads is stored after the '
                'delete', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(local, session: session);
              await signIn(one, 'b');
              session.landThenFail = true;
              final _Gate look = session.hold('read');
              final Future<Object?> moved = res(
                one.setPersistence(AuthPersistence.session),
              );
              await look.entered.future;
              session.landThenFail = false;
              final FirebaseAuth two = make(session);
              final Future<Object?> inC = res(signIn(two, 'c'));
              await _settle();
              expect(
                session.calls,
                <String>['write b', 'read'],
                reason: 'the write of C waits for the look and its delete',
              );
              look.release.complete();
              expect(err(await moved), 'refused write (after it landed)');
              expect(await inC, isNull);
              expect(session.calls, <String>[
                'write b',
                'read',
                'delete',
                'write c',
              ]);
              expect(session.user(key), 'c');
              expect(letter(two.uid), 'c');
            });

            test('G7: the delete owed after a refused second pass names the user '
                'that is stored', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              // The clean-up delete is refused too, and stays owed.
              session.failDeletes = true;
              final (FirebaseAuth one, Object? error) = await failedSecondPass(
                local,
                session,
              );
              session.failDeletes = false;
              expect(err(error), 'refused write');
              expect(letter(one.uid), 'a');
              expect(session.user(key), 'b', reason: 'the first pass');
              expect(session.calls, <String>[
                'write b',
                'write a',
                'read',
                'delete',
              ]);
              // The same user B, signed in on the target by another instance: the lane knows "B, written".
              final FirebaseAuth two = make(session);
              await signIn(two, 'b');
              session.calls.clear();
              // The owed delete is of B. Named as that of A, it would be dropped here ("the session of another
              // user") and the session of the first pass would never be deleted.
              expect(await res(one.signOut()), isNull);
              expect(session.calls, <String>['delete']);
              expect(session.user(key), isNull);
            });

            test(
              'N15: disposed during a move whose write then fails: nothing is '
              'read or deleted (the dispose contract)',
              () async {
                final _Plain local = _Plain();
                final _Plain session = _Plain();
                final FirebaseAuth one = make(local, session: session);
                await signIn(one, 'b');
                final _Gate write = session.hold('write');
                final Future<Object?> moved = res(
                  one.setPersistence(AuthPersistence.session),
                );
                await write.entered.future;
                await one.dispose();
                session.landThenFail = true;
                write.release.complete();
                expect(err(await moved), 'refused write (after it landed)');
                await _settle();
                expect(session.calls, <String>['write b']);
                expect(session.user(key), 'b');
                expect(local.user(key), 'b');
              },
            );

            test('N17: what the look of a failed move saw counts: a delete owed '
                'there leaves the session another tab stored since', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(local, session: session);
              await signIn(one, 'b');
              await one.setPersistence(AuthPersistence.session);
              session.failDeletes = true;
              expect(
                err(await res(one.setPersistence(AuthPersistence.local))),
                'refused delete',
              );
              session.failDeletes = false;
              expect(session.user(key), 'b', reason: 'the owed delete');
              // Another tab signs C in on the session storage.
              session.values[key] = _sessionOf('c');
              session
                ..failWrites = true
                ..calls.clear();
              expect(
                err(await res(one.setPersistence(AuthPersistence.session))),
                'refused write',
              );
              session.failWrites = false;
              expect(session.calls, <String>['write b', 'read']);
              expect(await res(one.signOut()), isNull);
              expect(
                session.calls,
                <String>['write b', 'read'],
                reason:
                    'the owed delete is dropped: the look saw the session of C',
              );
              expect(session.user(key), 'c');
              expect(local.user(key), isNull);
            });
          }

          if (mode == 'shim') {
            test('C10 (fuzz seed 329, the alias corner, as before this change): a '
                'move refused with an Error, another client signs in on the local '
                'store, sign-out', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain()..asError = true;
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              session
                ..failWrites = true
                ..failReads = true
                ..failDeletes = true;
              final Object? moved = await res(
                one.setPersistence(AuthPersistence.session),
              );
              final FirebaseAuth two = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(two, 'a');
              final Object? out = await res(one.signOut());
              await _settle();
              expectLine(
                'move: ${err(moved)}; signOut: ${err(out)}; two=${letter(two.uid)} '
                    'local=${local.user(key)} L=${local.calls} S=${session.calls}',
                'move: StateError(refused write); signOut: StateError(refused delete); two=a local=null L=[write b, write a, delete] S=[write b, read, delete, delete]',
              );
            });
          }
        });

        group('L, what the lane knows of each item (X5d, X5i, S1):', () {
          for (final String between in <String>[
            'nothing',
            'a token refresh here',
          ]) {
            test('X5d: a second pass refused and its clean-up delete refused '
                '(owed); another instance signs C in there; $between; '
                'signOut (plain: C stays)', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              session.failDeletes = true;
              final (FirebaseAuth one, Object? error) = await failedSecondPass(
                local,
                session,
              );
              session.failDeletes = false;
              expectLine(
                'move: ${err(error)}; user=${letter(one.uid)} local=${local.user(key)} '
                'session=${session.user(key)} sessionCalls=${session.calls}',
                <String, Object>{
                  'nothing': <String, String>{
                    'plain':
                        'move: refused write; user=a local=a session=b sessionCalls=[write b, write a, read, delete]',
                    'shim':
                        'move: ok; user=a local=null session=b sessionCalls=[write b, write a, delete]',
                    'shim-shared':
                        'move: ok; user=a local=null session=b sessionCalls=[write b, write a, delete]',
                  },
                  'a token refresh here': <String, String>{
                    'plain':
                        'move: refused write; user=a local=a session=b sessionCalls=[write b, write a, read, delete]',
                    'shim':
                        'move: ok; user=a local=null session=b sessionCalls=[write b, write a, delete]',
                    'shim-shared':
                        'move: ok; user=a local=null session=b sessionCalls=[write b, write a, delete]',
                  },
                },
                of: between,
              );
              final FirebaseAuth two = make(wrap(session));
              await signIn(two, 'c');
              if (between != 'nothing') {
                await res(one.getAccessToken(forceRefresh: true));
              }
              final Object? out = await res(one.signOut());
              expectLine(
                'signOut: ${err(out)}; local=${local.user(key)} session=${session.user(key)} '
                'two=${letter(two.uid)} sessionCalls=${session.calls}',
                <String, Object>{
                  'nothing': <String, String>{
                    'plain':
                        'signOut: ok; local=null session=c two=c sessionCalls=[write b, write a, read, delete, write c]',
                    'shim':
                        'signOut: ok; local=null session=null two=c sessionCalls=[write b, write a, delete, write c, delete]',
                    'shim-shared':
                        'signOut: ok; local=null session=null two=c sessionCalls=[write b, write a, delete, delete]',
                  },
                  'a token refresh here': <String, String>{
                    'plain':
                        'signOut: ok; local=null session=c two=c sessionCalls=[write b, write a, read, delete, write c]',
                    'shim':
                        'signOut: ok; local=null session=null two=c sessionCalls=[write b, write a, delete, write c, delete, delete]',
                    'shim-shared':
                        'signOut: ok; local=null session=null two=c sessionCalls=[write b, write a, delete, delete]',
                  },
                },
                of: between,
              );
            });

            test('X5i: the delete of the old storage owed past a move; another '
                'instance signs C in there; $between; signOut (plain: C stays)', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              local.failDeletes = true;
              final Object? moved = await res(
                one.setPersistence(AuthPersistence.session),
              );
              local.failDeletes = false;
              final FirebaseAuth two = make(wrap(local));
              await signIn(two, 'c');
              if (between != 'nothing') {
                await res(one.getAccessToken(forceRefresh: true));
              }
              final Object? out = await res(one.signOut());
              expectLine(
                'move: ${err(moved)}; signOut: ${err(out)}; local=${local.user(key)} '
                'session=${session.user(key)} two=${letter(two.uid)} localCalls=${local.calls}',
                <String, Object>{
                  'nothing': <String, String>{
                    'plain':
                        'move: refused delete; signOut: ok; local=c session=null two=c localCalls=[write b, delete, write c]',
                    'shim':
                        'move: refused delete; signOut: ok; local=null session=null two=c localCalls=[write b, delete, write c, delete]',
                    'shim-shared':
                        'move: refused delete; signOut: ok; local=c session=null two=c localCalls=[write b, delete, write c]',
                  },
                  'a token refresh here': <String, String>{
                    'plain':
                        'move: refused delete; signOut: ok; local=c session=null two=c localCalls=[write b, delete, write c]',
                    'shim':
                        'move: refused delete; signOut: ok; local=null session=null two=c localCalls=[write b, delete, write c, delete]',
                    'shim-shared':
                        'move: refused delete; signOut: ok; local=c session=null two=c localCalls=[write b, delete, write c]',
                  },
                },
                of: between,
              );
            });
          }

          test('X5i control: nobody signs in there: the owed delete is '
              'made', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            local.failDeletes = true;
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            local.failDeletes = false;
            await res(one.getAccessToken(forceRefresh: true));
            final Object? out = await res(one.signOut());
            expectLine(
              'move: ${err(moved)}; signOut: ${err(out)}; local=${local.user(key)} '
                  'session=${session.user(key)} localCalls=${local.calls}',
              'move: refused delete; signOut: ok; local=null session=null localCalls=[write b, delete, delete]',
            );
          });

          test('L2 probe: another instance signs C in on the storage this one '
              'moves away from (plain: the move leaves C there)', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            final FirebaseAuth two = make(wrap(local));
            await signIn(two, 'c');
            final Object? moved = await res(
              one.setPersistence(AuthPersistence.session),
            );
            expectLine(
              'move: ${err(moved)}; one=${letter(one.uid)} two=${letter(two.uid)} '
              'local=${local.user(key)} session=${session.user(key)} localCalls=${local.calls}',
              <String, String>{
                'plain':
                    'move: ok; one=b two=c local=c session=b localCalls=[write b, write c]',
                'shim':
                    'move: ok; one=b two=c local=null session=b localCalls=[write b, write c, delete]',
                'shim-shared':
                    'move: ok; one=b two=c local=c session=b localCalls=[write b, write c]',
              },
            );
          });

          test('ACCEPTED (L3): one reads C while signed in as B; a third instance '
              'signs the same B in; signOut of one (plain: that B is '
              'deleted)', () async {
            final _Plain local = _Plain();
            final FirebaseAuth one = make(wrap(local));
            await signIn(one, 'b');
            final FirebaseAuth two = make(wrap(local));
            await signIn(two, 'c');
            // One reads C, and stays B.
            await one.restore();
            final FirebaseAuth three = make(wrap(local));
            await signIn(three, 'b');
            final Object? out = await res(one.signOut());
            expectLine(
              'signOut of one: ${err(out)}; local=${local.user(key)} one=${letter(one.uid)} '
              'two=${letter(two.uid)} three=${letter(three.uid)} calls=${local.calls}',
              <String, String>{
                'plain':
                    'signOut of one: ok; local=null one=null two=c three=b calls=[write b, write c, read, write b, delete]',
                'shim':
                    'signOut of one: ok; local=b one=null two=c three=b calls=[write b, write c, read, write b]',
                'shim-shared':
                    'signOut of one: ok; local=null one=null two=c three=b calls=[write b, write c, read, write b, delete]',
              },
            );
          });

          // S1: B is stored, the write of the sign-in of C is refused, so the storage still holds this instance's own
          // older B. A read by another instance must not make the sign-out skip its delete.
          for (final String teacher in <String>[
            'no read',
            'a restore() of another signed-in instance',
          ]) {
            for (final String leave in <String>[
              'signOut',
              'setPersistence(session), then signOut',
            ]) {
              test('S1: B stored, the write of C refused; $teacher; '
                  '$leave: B is deleted', () async {
                final _Plain local = _Plain();
                final _Plain session = _Plain();
                final FirebaseAuth two = make(wrap(local));
                await signIn(two, 'a');
                final FirebaseAuth one = make(
                  wrap(local),
                  session: wrap(session),
                );
                await signIn(one, 'b');
                local.failWrites = true;
                final Object? refused = await res(signIn(one, 'c'));
                local.failWrites = false;
                if (teacher != 'no read') {
                  await two.restore();
                }
                Object? moved;
                if (leave != 'signOut') {
                  moved = await res(
                    one.setPersistence(AuthPersistence.session),
                  );
                }
                final Object? out = await res(one.signOut());
                expectLine(
                  'sign-in of c: ${err(refused)}; move: ${err(moved)}; signOut: ${err(out)}; '
                  'local=${local.user(key)} session=${session.user(key)} two=${letter(two.uid)} '
                  'localCalls=${local.calls}',
                  <String, Object>{
                    'no read / signOut': <String, String>{
                      'plain':
                          'sign-in of c: not saved (refused write); move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                      'shim':
                          'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                      'shim-shared':
                          'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                    },
                    'no read / setPersistence(session), then signOut': <String, String>{
                      'plain':
                          'sign-in of c: not saved (refused write); move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                      'shim':
                          'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                      'shim-shared':
                          'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                    },
                    'a restore() of another signed-in instance / signOut': <String, String>{
                      'plain':
                          'sign-in of c: not saved (refused write); move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, read, delete]',
                      'shim':
                          'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, read, delete]',
                      'shim-shared':
                          'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                    },
                    'a restore() of another signed-in instance / setPersistence(session), then signOut':
                        <String, String>{
                          'plain':
                              'sign-in of c: not saved (refused write); move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, read, delete]',
                          'shim':
                              'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, read, delete]',
                          'shim-shared':
                              'sign-in of c: ok; move: ok; signOut: ok; local=null session=null two=a localCalls=[write a, write b, write c, delete, delete]',
                        },
                  },
                  of: '$teacher / $leave',
                );
                await two.dispose();
                expect(
                  await restart(local),
                  isNull,
                  reason: 'a start restores nobody',
                );
              });
            }
          }

          // A1: the rule of S1 must not reach the session of a user this instance never left there.
          for (final String reader in <String>[
            'no read',
            'two.restore()',
            'three.restore()',
          ]) {
            for (final String act in <String>['signOut', 'refresh']) {
              test('A1: own write of C refused, another instance signs D in; '
                  '$reader; $act of one (plain: D stays)', () async {
                final _Plain local = _Plain();
                final FirebaseAuth one = make(wrap(local));
                await signIn(one, 'b');
                local.failWrites = true;
                final Object? inC = await res(signIn(one, 'c'));
                local.failWrites = false;
                final FirebaseAuth two = make(wrap(local));
                await signIn(two, 'd');
                if (reader == 'two.restore()') {
                  await two.restore();
                } else if (reader == 'three.restore()') {
                  final FirebaseAuth three = make(wrap(local));
                  await three.restore();
                }
                final Object? out = act == 'signOut'
                    ? await res(one.signOut())
                    : await res(one.getAccessToken(forceRefresh: true));
                await _settle();
                expectLine(
                  'signIn c: ${err(inC)}; $act: ${err(out)}; one=${letter(one.uid)} '
                  'two=${letter(two.uid)} store=${local.user(key)} calls=${local.calls}',
                  <String, Object>{
                    'no read / signOut': <String, String>{
                      'plain':
                          'signIn c: not saved (refused write); signOut: ok; one=null two=d store=d calls=[write b, write c, delete, write d]',
                      'shim':
                          'signIn c: ok; signOut: ok; one=null two=d store=null calls=[write b, write c, delete, write d, delete]',
                      'shim-shared':
                          'signIn c: ok; signOut: ok; one=null two=d store=null calls=[write b, write c, delete]',
                    },
                    'no read / refresh': <String, String>{
                      'plain':
                          'signIn c: not saved (refused write); refresh: ok; one=c two=d store=d calls=[write b, write c, delete, write d]',
                      'shim':
                          'signIn c: ok; refresh: ok; one=c two=d store=d calls=[write b, write c, delete, write d]',
                      'shim-shared':
                          'signIn c: ok; refresh: ok; one=c two=d store=null calls=[write b, write c, delete]',
                    },
                    'two.restore() / signOut': <String, String>{
                      'plain':
                          'signIn c: not saved (refused write); signOut: ok; one=null two=d store=d calls=[write b, write c, delete, write d, read]',
                      'shim':
                          'signIn c: ok; signOut: ok; one=null two=d store=null calls=[write b, write c, delete, write d, read, delete]',
                      'shim-shared':
                          'signIn c: ok; signOut: ok; one=null two=d store=null calls=[write b, write c, delete]',
                    },
                    'two.restore() / refresh': <String, String>{
                      'plain':
                          'signIn c: not saved (refused write); refresh: ok; one=c two=d store=d calls=[write b, write c, delete, write d, read]',
                      'shim':
                          'signIn c: ok; refresh: ok; one=c two=d store=d calls=[write b, write c, delete, write d, read]',
                      'shim-shared':
                          'signIn c: ok; refresh: ok; one=c two=d store=null calls=[write b, write c, delete]',
                    },
                    'three.restore() / signOut': <String, String>{
                      'plain':
                          'signIn c: not saved (refused write); signOut: ok; one=null two=d store=d calls=[write b, write c, delete, write d, read]',
                      'shim':
                          'signIn c: ok; signOut: ok; one=null two=d store=null calls=[write b, write c, delete, write d, read, delete]',
                      'shim-shared':
                          'signIn c: ok; signOut: ok; one=null two=d store=null calls=[write b, write c, delete]',
                    },
                    'three.restore() / refresh': <String, String>{
                      'plain':
                          'signIn c: not saved (refused write); refresh: ok; one=c two=d store=d calls=[write b, write c, delete, write d, read]',
                      'shim':
                          'signIn c: ok; refresh: ok; one=c two=d store=d calls=[write b, write c, delete, write d, read]',
                      'shim-shared':
                          'signIn c: ok; refresh: ok; one=c two=d store=null calls=[write b, write c, delete]',
                    },
                  },
                  of: '$reader / $act',
                );
              });
            }
          }

          if (mode == 'plain') {
            // C1, C2: the users this instance may have left on an item are those since its last successful delete
            // there, not those of all time.
            for (final bool wasD in <bool>[true, false]) {
              for (final String last in <String>['signOut', 'refresh']) {
                test(
                  'C1: one ${wasD ? 'was D earlier (signed out)' : 'never was D'}, '
                  'B stored, C refused; another process stores D and an instance '
                  'restores it; $last of one: D stays',
                  () async {
                    final _Plain store = _Plain();
                    final FirebaseAuth one = make(store);
                    if (wasD) {
                      await signIn(one, 'd');
                      await one.signOut();
                    }
                    await signIn(one, 'b');
                    store.failWrites = true;
                    expect(
                      err(await res(signIn(one, 'c'))),
                      'not saved (refused write)',
                    );
                    store.failWrites = false;
                    store.values[key] = _sessionOf('d');
                    final FirebaseAuth two = make(store);
                    await two.restore();
                    store.calls.clear();
                    final Object? out = await res(
                      last == 'signOut'
                          ? one.signOut()
                          : one.getAccessToken(forceRefresh: true),
                    );
                    await _settle();
                    expect(out, isNull);
                    expect(letter(one.uid), last == 'signOut' ? null : 'c');
                    expect(letter(two.uid), 'd');
                    expect(
                      store.calls,
                      isEmpty,
                      reason: 'no delete, no write over D',
                    );
                    expect(store.user(key), 'd');
                  },
                );
              }

              test(
                'C2: one ${wasD ? 'was D earlier (signed out)' : 'never was D'}, '
                'B stored, C refused; two signs D in (a write); a read fails, a '
                'read works; signOut of one: D stays',
                () async {
                  final _Plain store = _Plain();
                  final FirebaseAuth one = make(store);
                  if (wasD) {
                    await signIn(one, 'd');
                    await one.signOut();
                  }
                  await signIn(one, 'b');
                  store.failWrites = true;
                  expect(
                    err(await res(signIn(one, 'c'))),
                    'not saved (refused write)',
                  );
                  store.failWrites = false;
                  final FirebaseAuth two = make(store);
                  await signIn(two, 'd');
                  final FirebaseAuth three = make(store);
                  store.failReads = true;
                  expect(err(await res(three.restore())), 'refused read');
                  store.failReads = false;
                  await three.restore();
                  store.calls.clear();
                  expect(await res(one.signOut()), isNull);
                  await _settle();
                  expect(store.calls, isEmpty);
                  expect(store.user(key), 'd');
                  expect(letter(two.uid), 'd');
                },
              );
            }

            test(
              'a successful delete ends what this instance may have left: one '
              'was D and signed out, the write of C is refused; another process '
              'stores D and an instance restores it; signOut of one: D '
              'stays',
              () async {
                final _Plain store = _Plain();
                final FirebaseAuth one = make(store);
                await signIn(one, 'd');
                await one.signOut();
                store.failWrites = true;
                expect(
                  err(await res(signIn(one, 'c'))),
                  'not saved (refused write)',
                );
                store.failWrites = false;
                store.values[key] = _sessionOf('d');
                final FirebaseAuth two = make(store);
                await two.restore();
                store.calls.clear();
                expect(await res(one.signOut()), isNull);
                expect(store.calls, isEmpty);
                expect(store.user(key), 'd');
              },
            );

            test(
              'a session whose write failed after it landed is one this '
              'instance may have left: B stored, the write of C lands and throws, '
              'the write of D is refused; '
              '${olderStays ? 'a read by another instance shows C; signOut: C is deleted' : 'the delete after each refused write removes what landed; a read by another instance shows nothing; signOut deletes all the same'}',
              () async {
                final _Plain store = _Plain();
                final FirebaseAuth one = make(store);
                await signIn(one, 'b');
                store.landThenFail = true;
                expect(
                  err(await res(signIn(one, 'c'))),
                  'not saved (refused write (after it landed))',
                );
                store
                  ..landThenFail = false
                  ..failWrites = true;
                expect(
                  err(await res(signIn(one, 'd'))),
                  'not saved (refused write)',
                );
                store.failWrites = false;
                expect(letter(one.uid), 'd', reason: 'signed in, unsaved');
                expect(store.user(key), olderStays ? 'c' : isNull);
                final FirebaseAuth two = make(store);
                await two.restore();
                expect(letter(two.uid), olderStays ? 'c' : isNull);
                store.calls.clear();
                expect(await res(one.signOut()), isNull);
                expect(store.calls, <String>['delete']);
                expect(store.user(key), isNull);
              },
            );

            // C3: the same user. A written fact counts (B stays) only until the lane forgets it; after that the read
            // cannot tell the B of the other instance from this instance's own older B.
            // Since a refused write of a sign-in deletes the older session in the same turn, there are two cases: the
            // delete works (nothing of this instance is left, so the B another instance writes later is not its
            // own), or it is refused too and owed. An owed delete of B is not given up for a B written since: it
            // cannot tell the two apart (the rule of every owed delete).
            for (final bool deleted in <bool>[true, false]) {
              test(
                'C3: B stored, C refused, ${deleted ? 'B deleted with it' : 'the delete of B refused too'}; two '
                'signs the same B in (a write); signOut of one: '
                '${deleted ? 'B stays' : 'ACCEPTED: the owed delete removes B'}',
                () async {
                  final _Plain store = _Plain()
                    ..failDeleteAfterRefusedWrite = !deleted;
                  final FirebaseAuth one = make(store);
                  await signIn(one, 'b');
                  store.failWrites = true;
                  await res(signIn(one, 'c'));
                  store.failWrites = false;
                  expect(store.user(key), deleted ? null : 'b');
                  final FirebaseAuth two = make(store);
                  await signIn(two, 'b');
                  store.calls.clear();
                  expect(await res(one.signOut()), isNull);
                  expect(store.calls, deleted ? isEmpty : <String>['delete']);
                  expect(store.user(key), deleted ? 'b' : null);
                  expect(letter(two.uid), 'b');
                },
              );
            }

            test(
              '${olderStays ? 'ACCEPTED (C3)' : 'C3'}: the same, and the lane forgot the write (a failed '
              'read) and read B again: signOut of one '
              '${olderStays ? 'deletes B' : 'leaves B (B of this instance was deleted with the refused write)'}',
              () async {
                final _Plain store = _Plain();
                final FirebaseAuth one = make(store);
                await signIn(one, 'b');
                store.failWrites = true;
                await res(signIn(one, 'c'));
                store.failWrites = false;
                final FirebaseAuth two = make(store);
                await signIn(two, 'b');
                final FirebaseAuth three = make(store);
                store.failReads = true;
                await res(three.restore());
                store.failReads = false;
                await three.restore();
                store.calls.clear();
                expect(await res(one.signOut()), isNull);
                expect(store.calls, olderStays ? <String>['delete'] : isEmpty);
                expect(store.user(key), olderStays ? isNull : 'b');
                expect(
                  letter(two.uid),
                  'b',
                  reason: olderStays ? 'in memory only' : null,
                );
              },
            );

            test('N2: a read does not downgrade what a write established: B '
                'stored, C refused; two signs B in (a write); a third instance '
                'reads; signOut of one: B stays', () async {
              // The delete that follows the refused write works: see C3.
              final _Plain store = _Plain()
                ..failDeleteAfterRefusedWrite = false;
              final FirebaseAuth one = make(store);
              await signIn(one, 'b');
              store.failWrites = true;
              await res(signIn(one, 'c'));
              store.failWrites = false;
              final FirebaseAuth two = make(store);
              await signIn(two, 'b');
              final FirebaseAuth three = make(store);
              await three.restore();
              store.calls.clear();
              expect(await res(one.signOut()), isNull);
              expect(store.calls, isEmpty);
              expect(store.user(key), 'b');
            });

            test('N3: a restored session is one this instance may have left: B '
                'restored, C refused; a read by another instance; signOut: B is '
                'deleted', () async {
              final _Plain store = _Plain();
              store.values[key] = _sessionOf('b');
              final FirebaseAuth one = make(store);
              await one.restore();
              expect(letter(one.uid), 'b');
              store.failWrites = true;
              expect(
                err(await res(signIn(one, 'c'))),
                'not saved (refused write)',
              );
              store.failWrites = false;
              final FirebaseAuth two = make(store);
              await two.restore();
              store.calls.clear();
              expect(await res(one.signOut()), isNull);
              expect(store.calls, <String>['delete']);
              expect(store.user(key), isNull);
            });

            test(
              'N4: so is a session taken over from another tab: A signed in, B '
              'stored by another tab and taken over, C refused; a read by another '
              'instance; signOut: B is deleted',
              () async {
                final _Store store = _Store();
                final FirebaseAuth one = make(store);
                await signIn(one, 'a');
                store.elsewhere(key, _sessionOf('b'));
                await _settle();
                expect(letter(one.uid), 'b', reason: 'control: taken over');
                store.failWrites = true;
                expect(
                  err(await res(signIn(one, 'c'))),
                  'not saved (refused write)',
                );
                store.failWrites = false;
                expect(letter(one.uid), 'c');
                final FirebaseAuth two = make(store);
                await two.restore();
                store.calls.clear();
                expect(await res(one.signOut()), isNull);
                expect(store.calls, contains('delete'));
                expect(store.user(key), isNull);
              },
            );

            test(
              'N18: without a failed write a read counts in full: B taken over '
              'from another tab after C; another tab stores C again; a read by '
              'another instance; signOut of one: C stays',
              () async {
                final _Store store = _Store();
                final FirebaseAuth one = make(store);
                await signIn(one, 'c');
                store.elsewhere(key, _sessionOf('b'));
                await _settle();
                expect(letter(one.uid), 'b', reason: 'control: taken over');
                // Not reported yet: this instance still holds B.
                store.elsewhere(key, _sessionOf('c'), notify: false);
                final FirebaseAuth two = make(store);
                await two.restore();
                expect(letter(one.uid), 'b');
                store.calls.clear();
                expect(await res(one.signOut()), isNull);
                expect(store.calls, isNot(contains('delete')));
                expect(store.user(key), 'c');
              },
            );

            test(
              'C14 (L1): what the lane learns about another storage (here the '
              'memory of persistence none) does not make it forget the local one: '
              'the move leaves the B another instance stored',
              () async {
                final _Plain local = _Plain();
                final _Plain session = _Plain();
                final FirebaseAuth one = make(local, session: session);
                final FirebaseAuth two = make(local, session: session);
                await one.restore();
                await signIn(two, 'b');
                expect(
                  await res(one.setPersistence(AuthPersistence.none)),
                  isNull,
                );
                expect(local.calls, <String>['read', 'write b']);
                expect(local.user(key), 'b');
                expect(letter(two.uid), 'b');
              },
            );

            test(
              'L1c: a failed read of a file forgets what the lane knew of that '
              'file: the signOut of the other instance deletes',
              () async {
                final Directory dir = Directory.systemTemp.createTempSync(
                  'auth_residuals',
                );
                addTearDown(() => dir.deleteSync(recursive: true));
                final String path = '${dir.path}/session.json';
                final _File first = _File(path);
                final FirebaseAuth one = make(first);
                await signIn(one, 'b');
                // Another object over the same file: one item.
                final FirebaseAuth two = make(_File(path));
                await signIn(two, 'c');
                first.failReads = true;
                expect(await res(one.restore()), isA<FileSystemException>());
                first.failReads = false;
                expect(letter(one.uid), 'b');
                // Unknown counts as mine.
                expect(await res(one.signOut()), isNull);
                expect(await first.read(key), isNull);
              },
            );

            test(
              'L1c control: without the failed read the file is known to hold '
              'C, and stays',
              () async {
                final Directory dir = Directory.systemTemp.createTempSync(
                  'auth_residuals',
                );
                addTearDown(() => dir.deleteSync(recursive: true));
                final String path = '${dir.path}/session.json';
                final _File first = _File(path);
                final FirebaseAuth one = make(first);
                await signIn(one, 'b');
                final FirebaseAuth two = make(_File(path));
                await signIn(two, 'c');
                expect(await res(one.signOut()), isNull);
                expect(await first.read(key), contains('uid-of-c@'));
              },
            );

            test(
              'ACCEPTED (A9): two storage objects that are == over one store '
              'are two items: the signOut of one deletes the C of the '
              'other',
              () async {
                final _Plain store = _Plain();
                final FirebaseAuth one = make(_Eq(store));
                await signIn(one, 'b');
                final FirebaseAuth two = make(_Eq(store));
                await signIn(two, 'c');
                expect(await res(one.signOut()), isNull);
                expect(store.calls, <String>['write b', 'write c', 'delete']);
                expect(store.user(key), isNull);
                expect(letter(two.uid), 'c', reason: 'in memory only');
              },
            );

            test('N13: an owed delete is of one storage object, not of every '
                'object that is == to it: a write to the session storage does not '
                'settle the delete owed on the local one', () async {
              // Two stores whose objects compare equal (a storage class with value equality, same configuration).
              final _Plain localStore = _Plain();
              final _Plain sessionStore = _Plain();
              final FirebaseAuth one = make(
                _Eq(localStore, equalToAll: true),
                session: _Eq(sessionStore, equalToAll: true),
              );
              await signIn(one, 'b');
              localStore.failDeletes = true;
              expect(
                err(await res(one.setPersistence(AuthPersistence.session))),
                'refused delete',
              );
              localStore.failDeletes = false;
              expect(localStore.user(key), 'b', reason: 'the owed delete');
              // A write to the session storage: it drops what is owed on that item only.
              await one.getAccessToken(forceRefresh: true);
              expect(sessionStore.calls.last, 'write b');
              expect(await res(one.signOut()), isNull);
              expect(sessionStore.user(key), isNull);
              expect(
                localStore.user(key),
                isNull,
                reason: 'the delete owed on the local storage was made',
              );
            });

            test(
              'ACCEPTED (C13, older than this change): a sign-in overtaken by a '
              'sign-out forgets the item, and the sign-out deletes the session '
              'another instance wrote in between',
              () async {
                final _Plain local = _Plain();
                final FirebaseAuth one = make(local);
                final FirebaseAuth two = make(local);
                final _Gate gate = local.hold('write');
                final Future<Object?> inA = res(signIn(two, 'a'));
                await gate.entered.future;
                final Future<Object?> inB = res(signIn(one, 'b'));
                await _settle();
                final Future<Object?> out = res(one.signOut());
                await Future<void>.delayed(Duration.zero);
                gate.release.complete();
                expect(err(await inB), 'auth/cancelled');
                expect(await out, isNull);
                expect(await inA, isNull);
                await _settle();
                expect(local.calls, <String>['write a', 'delete']);
                expect(local.user(key), isNull);
                expect(letter(two.uid), 'a', reason: 'in memory only');
              },
            );
          }

          if (mode == 'shim') {
            test('C9 (fuzz seed 2826, the alias corner, as before this change): '
                'one keeps A in memory (write refused); two signs B in; the backend '
                'ends the session of one: B is deleted', () async {
              final _Plain local = _Plain();
              local.failWrites = true;
              final FirebaseAuth one = make(wrap(local));
              await signIn(one, 'a');
              local.failWrites = false;
              final FirebaseAuth two = make(wrap(local));
              await signIn(two, 'b');
              revoked = true;
              final Object? out = await res(
                one.getAccessToken(forceRefresh: true),
              );
              await _settle();
              expectLine(
                'refresh: ${err(out)}; one=${letter(one.uid)} two=${letter(two.uid)} '
                    'store=${local.user(key)} calls=${local.calls}',
                'refresh: auth/user-token-expired; one=null two=b store=null calls=[write a, delete, write b, delete]',
              );
            });
          }
        });

        group('K, deleteCurrentUser() in flight at dispose() (X6d):', () {
          for (final String then in <String>[
            'nothing',
            'a new instance restores',
            'a new instance signs C in',
          ]) {
            test('X6d: disposed while accounts:delete is in flight; '
                '$then', () async {
              final _Plain local = _Plain();
              final FirebaseAuth one = make(wrap(local));
              await signIn(one, 'b');
              slow.answer = Completer<void>();
              final Future<Object?> deleting = res(one.deleteCurrentUser());
              await slow.asked.future;
              await one.dispose();
              FirebaseAuth? two;
              if (then != 'nothing') {
                two = make(wrap(local));
                await two.restore();
                if (then.endsWith('C in')) {
                  await signIn(two, 'c');
                }
              }
              slow.answer!.complete();
              final Object? error = await deleting;
              await _settle();
              expectLine(
                'deleteCurrentUser: ${err(error)}; local=${local.user(key)} '
                'two=${letter(two?.uid)} calls=${local.calls}',
                <String, Object>{
                  'nothing':
                      'deleteCurrentUser: ok; local=null two=null calls=[write b, read, delete]',
                  'a new instance restores':
                      'deleteCurrentUser: ok; local=null two=b calls=[write b, read, read, delete]',
                  'a new instance signs C in':
                      'deleteCurrentUser: ok; local=c two=c calls=[write b, read, write c, read]',
                },
                of: then,
              );
              expectLine(
                'a start restores ${await restart(local)}',
                <String, Object>{
                  'nothing': 'a start restores null',
                  'a new instance restores': 'a start restores null',
                  'a new instance signs C in': 'a start restores c',
                },
                of: then,
              );
            });
          }

          test('X6d: a move had switched to the session storage before the '
              'dispose: the storage in use is cleaned', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            slow.answer = Completer<void>();
            final Future<Object?> deleting = res(one.deleteCurrentUser());
            await slow.asked.future;
            final _Gate gate = local.hold('delete');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await _settle();
            await one.dispose();
            gate.release.complete();
            slow.answer!.complete();
            final Object? error = await deleting;
            await _settle();
            expectLine(
              'deleteCurrentUser: ${err(error)}; move: ${err(await moved)}; '
                  'local=${local.user(key)} session=${session.user(key)} localCalls=${local.calls} '
                  'sessionCalls=${session.calls}',
              'deleteCurrentUser: ok; move: ok; local=null session=null localCalls=[write b, delete] sessionCalls=[write b, read, delete]',
            );
          });

          test('X6d control: answered before the dispose: the calls of a '
              'sign-out, nothing read', () async {
            final _Plain local = _Plain();
            final FirebaseAuth one = make(wrap(local));
            await signIn(one, 'b');
            final Future<Object?> deleting = res(one.deleteCurrentUser());
            await _settle();
            await one.dispose();
            expect(await deleting, isNull);
            expect(local.calls, <String>['write b', 'delete']);
            expect(local.user(key), isNull);
          });

          test('X6d control: not disposed at all: the calls of a sign-out, '
              'nothing read', () async {
            final _Plain local = _Plain();
            final FirebaseAuth one = make(wrap(local));
            await signIn(one, 'b');
            expect(await res(one.deleteCurrentUser()), isNull);
            expect(local.calls, <String>['write b', 'delete']);
            expect(local.user(key), isNull);
            expect(one.uid, isNull);
          });

          test('K2: the storage refuses the delete: deleteCurrentUser() throws '
              'the storage error', () async {
            final _Plain local = _Plain();
            final FirebaseAuth one = make(wrap(local));
            await signIn(one, 'b');
            slow.answer = Completer<void>();
            final Future<Object?> deleting = res(one.deleteCurrentUser());
            await slow.asked.future;
            await one.dispose();
            local.failDeletes = true;
            slow.answer!.complete();
            final Object? error = await deleting;
            local.failDeletes = false;
            expect(err(error), 'refused delete');
            expect(local.calls, <String>['write b', 'read', 'delete']);
            expect(local.user(key), 'b');
          });

          // A5: K leaves alone what it cannot read. With the same uid signed in again by a new instance (a custom
          // token, an import: a deleted account of another kind gets a new uid) its fresh session is deleted.
          for (final String then in <String>[
            'a new instance signs C in',
            'ACCEPTED (F3): a new instance signs B in again',
          ]) {
            for (final bool failReads in <bool>[false, true]) {
              test(
                'A5: $then; ${failReads ? 'the look cannot read: nothing is '
                          'deleted, the read error is thrown' : 'the look reads'}',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(wrap(local));
                  await signIn(one, 'b');
                  slow.answer = Completer<void>();
                  final Future<Object?> deleting = res(one.deleteCurrentUser());
                  await slow.asked.future;
                  await one.dispose();
                  final FirebaseAuth two = make(wrap(local));
                  await signIn(two, then.contains('C in') ? 'c' : 'b');
                  local.failReads = failReads;
                  slow.answer!.complete();
                  final Object? error = await deleting;
                  await _settle();
                  local.failReads = false;
                  expectLine(
                    'deleteCurrentUser: ${err(error)}; two=${letter(two.uid)} '
                    'store=${local.user(key)} calls=${local.calls}',
                    <String, Object>{
                      'a new instance signs C in / false':
                          'deleteCurrentUser: ok; two=c store=c calls=[write b, write c, read]',
                      'a new instance signs C in / true':
                          'deleteCurrentUser: refused read; two=c store=c calls=[write b, write c, read]',
                      'ACCEPTED (F3): a new instance signs B in again / false':
                          'deleteCurrentUser: ok; two=b store=null calls=[write b, write b, read, delete]',
                      'ACCEPTED (F3): a new instance signs B in again / true':
                          'deleteCurrentUser: refused read; two=b store=b calls=[write b, write b, read]',
                    },
                    of: '$then / $failReads',
                  );
                  expectLine(
                    'a start restores ${await restart(local)}',
                    <String, Object>{
                      'a new instance signs C in / false': 'a start restores c',
                      'a new instance signs C in / true': 'a start restores c',
                      'ACCEPTED (F3): a new instance signs B in again / false':
                          'a start restores null',
                      'ACCEPTED (F3): a new instance signs B in again / true':
                          'a start restores b',
                    },
                    of: '$then / $failReads',
                  );
                },
              );
            }
          }

          test('B13: a move had written the session to its target, dispose '
              'before the switch: both storages are cleaned', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            slow.answer = Completer<void>();
            final Future<Object?> deleting = res(one.deleteCurrentUser());
            await slow.asked.future;
            final _Gate gate = session.hold('write');
            final Future<Object?> moved = res(
              one.setPersistence(AuthPersistence.session),
            );
            await Future.any(<Future<void>>[gate.entered.future, _settle()]);
            await one.dispose();
            gate.release.complete();
            await _settle();
            slow.answer!.complete();
            final Object? error = await deleting;
            await _settle();
            expectLine(
              'deleteCurrentUser: ${err(error)}; move: ${err(await moved)}; '
                  'local=${local.user(key)} session=${session.user(key)} localCalls=${local.calls} '
                  'sessionCalls=${session.calls}',
              'deleteCurrentUser: ok; move: StateError(This FirebaseAuth was disposed.); local=null session=null localCalls=[write b, read, delete] sessionCalls=[write b, read, delete]',
            );
            expect(
              await restart(local, session, AuthPersistence.session),
              isNull,
              reason: 'a start with session persistence restores nobody',
            );
          });

          // C5: disposed during the sign-out part, while its delete is in flight.
          for (final String then in <String>['c', 'b', 'nobody']) {
            for (final bool failReads in <bool>[false, true]) {
              test(
                'C5${then == 'b' ? ', ACCEPTED (F3)' : ''}: disposed while the '
                'delete of the sign-out part is in flight; a new instance signs '
                '$then in; ${failReads ? 'the look cannot read (F5: the error '
                          'comes after the completed sign-out)' : 'the look reads'}',
                () async {
                  final _Plain local = _Plain();
                  final FirebaseAuth one = make(wrap(local));
                  await signIn(one, 'b');
                  final _Gate gate = local.hold('delete');
                  final Future<Object?> deleting = res(one.deleteCurrentUser());
                  await gate.entered.future;
                  await one.dispose();
                  final FirebaseAuth two = make(wrap(local));
                  Future<Object?>? signing;
                  if (then != 'nobody') {
                    signing = res(signIn(two, then));
                  }
                  await _settle();
                  local.failReads = failReads;
                  gate.release.complete();
                  final Object? error = await deleting;
                  await signing;
                  await _settle();
                  local.failReads = false;
                  expectLine(
                    'deleteCurrentUser: ${err(error)}; two=${letter(two.uid)} '
                    'store=${local.user(key)} calls=${local.calls}',
                    <String, Object>{
                      'c / false':
                          'deleteCurrentUser: ok; two=c store=c calls=[write b, delete, write c, read]',
                      'c / true':
                          'deleteCurrentUser: refused read; two=c store=c calls=[write b, delete, write c, read]',
                      'b / false':
                          'deleteCurrentUser: ok; two=b store=null calls=[write b, delete, write b, read, delete]',
                      'b / true':
                          'deleteCurrentUser: refused read; two=b store=b calls=[write b, delete, write b, read]',
                      'nobody / false':
                          'deleteCurrentUser: ok; two=null store=null calls=[write b, delete, read]',
                      'nobody / true':
                          'deleteCurrentUser: refused read; two=null store=null calls=[write b, delete, read]',
                    },
                    of: '$then / $failReads',
                  );
                },
              );
            }
          }

          // C6: nothing retries an owed delete after dispose, so K looks at the storages with an owed delete too.
          for (final String then in <String>[
            'nothing',
            'a new instance on the session storage signs C in',
          ]) {
            test('C6: a delete owed on the session storage; dispose; '
                '$then', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              await one.setPersistence(AuthPersistence.session);
              session.failDeletes = true;
              final Object? moved = await res(
                one.setPersistence(AuthPersistence.local),
              );
              session.failDeletes = false;
              slow.answer = Completer<void>();
              final Future<Object?> deleting = res(one.deleteCurrentUser());
              await slow.asked.future;
              await one.dispose();
              FirebaseAuth? two;
              if (then != 'nothing') {
                two = make(
                  wrap(local),
                  session: wrap(session),
                  persistence: AuthPersistence.session,
                );
                await signIn(two, 'c');
              }
              local.calls.add('|');
              session.calls.add('|');
              slow.answer!.complete();
              final Object? error = await deleting;
              await _settle();
              expectLine(
                'move back: ${err(moved)}; deleteCurrentUser: ${err(error)}; '
                'two=${letter(two?.uid)} local=${local.user(key)} session=${session.user(key)} '
                'L=${local.calls} S=${session.calls}',
                <String, Object>{
                  'nothing':
                      'move back: refused delete; deleteCurrentUser: ok; two=null local=null session=null L=[write b, delete, write b, |, read, delete] S=[write b, delete, |, read, delete]',
                  'a new instance on the session storage signs C in':
                      'move back: refused delete; deleteCurrentUser: ok; two=c local=null session=c L=[write b, delete, write b, |, read, delete] S=[write b, delete, write c, |, read]',
                },
                of: then,
              );
            });
          }

          test(
            'C7: look and delete are one turn of the lane: a sign-in of a new '
            'instance issued while the look reads is stored after the '
            'delete',
            () async {
              final _Plain local = _Plain();
              final FirebaseAuth one = make(wrap(local));
              await signIn(one, 'b');
              slow.answer = Completer<void>();
              final Future<Object?> deleting = res(one.deleteCurrentUser());
              await slow.asked.future;
              await one.dispose();
              final _Gate gate = local.hold('read');
              slow.answer!.complete();
              await gate.entered.future;
              final FirebaseAuth two = make(wrap(local));
              final Future<Object?> signing = res(signIn(two, 'c'));
              await _settle();
              gate.release.complete();
              expect(await deleting, isNull);
              expect(await signing, isNull);
              await _settle();
              expect(local.calls, <String>[
                'write b',
                'read',
                'delete',
                'write c',
              ]);
              expect(local.user(key), 'c');
              expect(letter(two.uid), 'c');
            },
          );

          test('C8: dispose after the first write of a move; a new instance '
              'signs C in on the target: C stays, the old storage is '
              'cleaned', () async {
            final _Plain local = _Plain();
            final _Plain session = _Plain();
            final FirebaseAuth one = make(wrap(local), session: wrap(session));
            await signIn(one, 'b');
            slow.answer = Completer<void>();
            final Future<Object?> deleting = res(one.deleteCurrentUser());
            await slow.asked.future;
            final _Gate gate = session.hold('write');
            final Future<Object?> moving = res(
              one.setPersistence(AuthPersistence.session),
            );
            await gate.entered.future;
            await one.dispose();
            gate.release.complete();
            await _settle();
            final FirebaseAuth two = make(
              wrap(local),
              session: wrap(session),
              persistence: AuthPersistence.session,
            );
            await signIn(two, 'c');
            slow.answer!.complete();
            final Object? error = await deleting;
            await _settle();
            expectLine(
              'move: ${err(await moving)}; deleteCurrentUser: ${err(error)}; '
                  'two=${letter(two.uid)} local=${local.user(key)} session=${session.user(key)} '
                  'L=${local.calls} S=${session.calls}',
              'move: StateError(This FirebaseAuth was disposed.); deleteCurrentUser: ok; two=c local=null session=c L=[write b, read, delete] S=[write b, write c, read]',
            );
          });

          // C11 (F6): the live path retries owed deletes, as signOut does.
          for (final String then in <String>[
            'nothing',
            'dispose() right after',
            'the storage refuses the delete again',
          ]) {
            test('C11: a live instance owes a delete on the session storage; '
                'deleteCurrentUser(); $then', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              await one.setPersistence(AuthPersistence.session);
              session.failDeletes = true;
              final Object? moved = await res(
                one.setPersistence(AuthPersistence.local),
              );
              final bool again = then.startsWith('the storage');
              session.failDeletes = again;
              final Object? error = await res(one.deleteCurrentUser());
              session.failDeletes = false;
              if (then.startsWith('dispose')) {
                await one.dispose();
              }
              await _settle();
              expect(err(moved), 'refused delete');
              expect(err(error), again ? 'refused delete' : 'ok');
              expect(one.uid, isNull);
              expect(local.user(key), isNull);
              expect(session.user(key), again ? 'b' : null);
              if (again) {
                // Still owed: the next sign-out deletes it.
                expect(await res(one.signOut()), isNull);
                expect(session.user(key), isNull);
              }
              expect(
                await restart(local, session, AuthPersistence.session),
                isNull,
                reason: 'a start with session persistence restores nobody',
              );
            });
          }

          if (mode == 'plain') {
            test(
              'N10: the first write of a move, in flight at dispose, lands and '
              'then fails: the target is still looked at and cleaned',
              () async {
                final _Plain local = _Plain();
                final _Plain session = _Plain();
                final FirebaseAuth one = make(local, session: session);
                await signIn(one, 'b');
                slow.answer = Completer<void>();
                final Future<Object?> deleting = res(one.deleteCurrentUser());
                await slow.asked.future;
                final _Gate gate = session.hold('write');
                final Future<Object?> moved = res(
                  one.setPersistence(AuthPersistence.session),
                );
                await gate.entered.future;
                await one.dispose();
                session.landThenFail = true;
                gate.release.complete();
                expect(err(await moved), 'refused write (after it landed)');
                session.landThenFail = false;
                expect(session.calls, <String>['write b']);
                expect(session.user(key), 'b', reason: 'control: it landed');
                slow.answer!.complete();
                expect(await deleting, isNull);
                expect(session.calls, <String>['write b', 'read', 'delete']);
                expect(local.calls, <String>['write b', 'read', 'delete']);
                expect(session.user(key), isNull);
                expect(local.user(key), isNull);
              },
            );

            test(
              'N12: every storage is looked at, also after one has failed: the '
              'storage in use cannot be read, the target of the move is still '
              'cleaned',
              () async {
                final _Plain local = _Plain();
                final _Plain session = _Plain();
                final FirebaseAuth one = make(local, session: session);
                await signIn(one, 'b');
                slow.answer = Completer<void>();
                final Future<Object?> deleting = res(one.deleteCurrentUser());
                await slow.asked.future;
                final _Gate gate = session.hold('write');
                final Future<Object?> moved = res(
                  one.setPersistence(AuthPersistence.session),
                );
                await gate.entered.future;
                await one.dispose();
                gate.release.complete();
                expect(
                  err(await moved),
                  'StateError(This FirebaseAuth was disposed.)',
                );
                local.failReads = true;
                slow.answer!.complete();
                expect(err(await deleting), 'refused read');
                local.failReads = false;
                expect(local.calls, <String>['write b', 'read']);
                expect(local.user(key), 'b', reason: 'not read, so left alone');
                expect(session.calls, <String>['write b', 'read', 'delete']);
                expect(session.user(key), isNull);
              },
            );

            test('ACCEPTED (B2): with the HTTP client the instance created, '
                'dispose ends accounts:delete in flight: the call throws and the '
                'session stays stored', () async {
              final Completer<void> asked = Completer<void>();
              final Completer<void> answer = Completer<void>();
              final HttpServer server = await HttpServer.bind(
                InternetAddress.loopbackIPv4,
                0,
              );
              addTearDown(() => server.close(force: true));
              // The fake backend behind a real socket, in the place of the emulator.
              server.listen((HttpRequest request) async {
                final String body = await utf8.decoder.bind(request).join();
                final List<String> segments = request.uri.pathSegments;
                final Uri target = Uri.https(
                  segments.first,
                  segments.skip(1).join('/'),
                  request.uri.queryParameters,
                );
                final http.Request inner = http.Request(request.method, target)
                  ..headers['content-type'] =
                      request.headers.contentType?.toString() ??
                      'application/json'
                  ..body = body;
                final http.Response response = await http.Response.fromStream(
                  await backendClient.send(inner),
                );
                if (target.path.endsWith('accounts:delete')) {
                  // The backend has deleted the account; its answer is under way.
                  asked.complete();
                  await answer.future;
                }
                try {
                  request.response.statusCode = response.statusCode;
                  request.response.headers.contentType = ContentType.json;
                  request.response.write(response.body);
                  await request.response.close();
                } on Object {
                  // The client went away.
                }
              });
              final _Plain local = _Plain();
              final FirebaseAuth one = FirebaseAuth(
                apiKey: apiKeyOfTests,
                storage: local,
                storageKey: key,
                emulatorHost: '127.0.0.1:${server.port}',
              );
              addTearDown(one.dispose);
              await signIn(one, 'b');
              final Future<Object?> deleting = res(one.deleteCurrentUser());
              await asked.future;
              await one.dispose();
              await _settle();
              answer.complete();
              final Object? error = await deleting.timeout(
                const Duration(seconds: 10),
                onTimeout: () => 'TIMEOUT',
              );
              await _settle();
              expect(err(error), 'auth/network-request-failed');
              expect(
                local.calls,
                everyElement('write b'),
                reason: 'nothing is read or deleted',
              );
              expect(local.user(key), 'b');
            });
          }

          if (mode == 'shim') {
            // F1 of the second review: a FallbackStorage in memory mode answers the look from its memory, and its
            // delete always goes to the store. One wrapper per client, as forApp builds them.
            for (final String then in <String>[
              'nothing',
              'a new instance signs C in',
              'another tab stores C',
            ]) {
              test('${then == 'nothing' ? '' : 'ACCEPTED '}(C4, C12): the wrapper '
                  'of the disposed instance is in memory mode; $then', () async {
                final _Plain local = _Plain();
                local.failWrites = true;
                final FirebaseAuth one = make(wrap(local));
                await signIn(one, 'b');
                local.failWrites = false;
                slow.answer = Completer<void>();
                final Future<Object?> deleting = res(one.deleteCurrentUser());
                await slow.asked.future;
                await one.dispose();
                FirebaseAuth? two;
                if (then.startsWith('a new instance')) {
                  two = make(wrap(local));
                  await signIn(two, 'c');
                } else if (then.startsWith('another tab')) {
                  local.values[key] = _sessionOf('c');
                }
                local.calls.add('|');
                slow.answer!.complete();
                final Object? error = await deleting;
                await _settle();
                expectLine(
                  'deleteCurrentUser: ${err(error)}; two=${letter(two?.uid)} '
                  'store=${local.user(key)} calls=${local.calls}',
                  <String, Object>{
                    'nothing':
                        'deleteCurrentUser: ok; two=null store=null calls=[write b, delete, |, delete]',
                    'a new instance signs C in':
                        'deleteCurrentUser: ok; two=c store=null calls=[write b, delete, write c, |, delete]',
                    'another tab stores C':
                        'deleteCurrentUser: ok; two=null store=null calls=[write b, delete, |, delete]',
                  },
                  of: then,
                );
              });
            }
          }
        });

        group('after the code review (B1, F1, F2):', () {
          // F1: a delete owed without a user is not given up for what a read showed.
          for (final String between in <String>[
            'a move back to local whose write is refused',
            'nothing',
          ]) {
            test('P6 (F1): the local storage holds C from an earlier run; '
                'setPersistence(none) whose delete of it is refused (owed, no '
                'user); $between; signOut (plain: C is deleted)', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              local.values[key] = _sessionOf('c');
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
                persistence: AuthPersistence.session,
              );
              await one.restore();
              await signIn(one, 'a');
              local.failDeletes = true;
              final String none = err(
                await res(one.setPersistence(AuthPersistence.none)),
              );
              local.failDeletes = false;
              String move = '-';
              if (between != 'nothing') {
                local.failWrites = true;
                move = err(
                  await res(one.setPersistence(AuthPersistence.local)),
                );
                local.failWrites = false;
              }
              final String out = err(await res(one.signOut()));
              await _settle();
              expectLine(
                'none: $none; move: $move; signOut: $out; local=${local.user(key)} '
                'localCalls=${local.calls} restart=${await restart(local)}',
                <String, Object>{
                  'a move back to local whose write is refused': <String, String>{
                    'plain':
                        'none: refused delete; move: refused write; signOut: ok; local=null localCalls=[delete, delete, write a, read, delete, read] restart=null',
                    'shim':
                        'none: refused delete; move: ok; signOut: ok; local=null localCalls=[delete, delete, write a, delete, delete, read] restart=null',
                    'shim-shared':
                        'none: refused delete; move: ok; signOut: ok; local=null localCalls=[delete, delete, write a, delete, delete, read] restart=null',
                  },
                  'nothing':
                      'none: refused delete; move: -; signOut: ok; local=null localCalls=[delete, delete, delete, read] restart=null',
                },
                of: between,
              );
            });
          }

          // F2: the late clean-up of K runs also when the sign-out part throws.
          for (final String how in <String>['refused', 'made']) {
            test('F2: a delete owed on the session storage; deleteCurrentUser(), '
                'disposed during the delete of its sign-out part, which is $how: '
                'the session storage is looked at and cleaned', () async {
              final _Plain local = _Plain();
              final _Plain session = _Plain();
              final FirebaseAuth one = make(
                wrap(local),
                session: wrap(session),
              );
              await signIn(one, 'b');
              await one.setPersistence(AuthPersistence.session);
              session.failDeletes = true;
              final Object? moved = await res(
                one.setPersistence(AuthPersistence.local),
              );
              session.failDeletes = false;
              final _Gate gate = local.hold('delete');
              final Future<Object?> deleting = res(one.deleteCurrentUser());
              await gate.entered.future;
              await one.dispose();
              local.failDeletes = how == 'refused';
              session.calls.clear();
              gate.release.complete();
              final Object? error = await deleting;
              local.failDeletes = false;
              await _settle();
              expectLine(
                'move: ${err(moved)}; delete: ${err(error)}; local=${local.user(key)} '
                'session=${session.user(key)} sessionCalls=${session.calls} '
                'restart(session)=${await restart(local, session, AuthPersistence.session)}',
                <String, Object>{
                  'refused':
                      'move: refused delete; delete: refused delete; local=b session=null sessionCalls=[read, delete, read] restart(session)=null',
                  'made':
                      'move: refused delete; delete: ok; local=null session=null sessionCalls=[read, delete, read] restart(session)=null',
                },
                of: how,
              );
            });
          }

          if (mode == 'plain') {
            // B1: a user is one "this instance may have left" on a storage only until the instance learns that the
            // storage holds a session it did not leave there.
            for (final bool wasD in <bool>[true, false]) {
              final String dropped = wasD
                  ? 'one was D, and its signOut was dropped because two had stored E'
                  : 'control: one never was D';
              for (final String last in <String>[
                'signOut',
                'a token refresh',
              ]) {
                test('P1: $dropped; C refused; another process stores D and an '
                    'instance restores it; $last of one: D stays', () async {
                  final _Plain store = _Plain();
                  final FirebaseAuth one = make(store);
                  final FirebaseAuth two = make(store);
                  if (wasD) {
                    await signIn(one, 'd');
                    await signIn(two, 'e');
                    await one.signOut();
                    expect(store.user(key), 'e', reason: 'control: dropped');
                    await two.signOut();
                  }
                  store.failWrites = true;
                  expect(
                    err(await res(signIn(one, 'c'))),
                    'not saved (refused write)',
                  );
                  store.failWrites = false;
                  store.values[key] = _sessionOf('d');
                  final FirebaseAuth three = make(store);
                  await three.restore();
                  store.calls.clear();
                  await res(
                    last == 'signOut'
                        ? one.signOut()
                        : one.getAccessToken(forceRefresh: true),
                  );
                  await _settle();
                  expect(store.calls, isEmpty);
                  expect(store.user(key), 'd');
                  expect(letter(three.uid), 'd');
                });
              }

              test('P1c: $dropped; C refused; two signs D in (a write); a read '
                  'fails, a read works; signOut of one: D stays', () async {
                final _Plain store = _Plain();
                final FirebaseAuth one = make(store);
                final FirebaseAuth two = make(store);
                if (wasD) {
                  await signIn(one, 'd');
                  await signIn(two, 'e');
                  await one.signOut();
                  await two.signOut();
                }
                store.failWrites = true;
                expect(
                  err(await res(signIn(one, 'c'))),
                  'not saved (refused write)',
                );
                store.failWrites = false;
                await signIn(two, 'd');
                final FirebaseAuth three = make(store);
                store.failReads = true;
                await res(three.restore());
                store.failReads = false;
                await three.restore();
                store.calls.clear();
                expect(await res(one.signOut()), isNull);
                await _settle();
                expect(store.calls, isEmpty);
                expect(store.user(key), 'd');
                expect(letter(two.uid), 'd');
              });

              final String refreshed = wasD
                  ? 'one was D, and its token refresh was dropped because two had '
                        'stored E'
                  : 'control: one never was D';
              test(
                'P1d: $refreshed; C refused; another process stores D and an '
                'instance restores it; signOut of one: D stays',
                () async {
                  final _Plain store = _Plain();
                  final FirebaseAuth one = make(store);
                  final FirebaseAuth two = make(store);
                  if (wasD) {
                    await signIn(one, 'd');
                    await signIn(two, 'e');
                    await res(one.getAccessToken(forceRefresh: true));
                    expect(store.user(key), 'e', reason: 'control: dropped');
                    await two.signOut();
                  }
                  store.failWrites = true;
                  expect(
                    err(await res(signIn(one, 'c'))),
                    'not saved (refused write)',
                  );
                  store.failWrites = false;
                  store.values[key] = _sessionOf('d');
                  final FirebaseAuth three = make(store);
                  await three.restore();
                  store.calls.clear();
                  expect(await res(one.signOut()), isNull);
                  await _settle();
                  expect(store.calls, isEmpty);
                  expect(store.user(key), 'd');
                  expect(letter(three.uid), 'd');
                },
              );

              final String took = wasD
                  ? 'one was D and took over E from another tab'
                  : 'control: one never was D, and took over E from another tab';
              test(
                'P2: $took; C refused; another tab stores D (not reported yet) '
                'and an instance restores it; signOut of one: D stays',
                () async {
                  final _Store store = _Store();
                  final FirebaseAuth one = make(store);
                  if (wasD) {
                    await signIn(one, 'd');
                  }
                  store.elsewhere(key, _sessionOf('e'));
                  await _settle();
                  expect(letter(one.uid), 'e', reason: 'control: taken over');
                  store.failWrites = true;
                  expect(
                    err(await res(signIn(one, 'c'))),
                    'not saved (refused write)',
                  );
                  store.failWrites = false;
                  store.elsewhere(key, _sessionOf('d'), notify: false);
                  final FirebaseAuth three = make(store);
                  await three.restore();
                  store.calls.clear();
                  expect(await res(one.signOut()), isNull);
                  await _settle();
                  expect(
                    store.calls.where((String call) => call != 'read'),
                    isEmpty,
                  );
                  expect(store.user(key), 'd');
                  expect(letter(three.uid), 'd');
                },
              );
            }
          }
        });
      },
    );
  }
}
