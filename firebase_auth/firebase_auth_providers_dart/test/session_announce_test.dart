// FirebaseAuth shows only what it has announced: every change of (uid, ID token) is handed to the listeners in the
// step it happens, before the storage is entered and before the call that caused it completes.
//
// * the checker: a storage decorator that compares `uid` with the last announced one at the start and the end of
//   every read, write and delete;
// * the orders of the events and the storage calls, each with a synchronous, a slow and a refusing storage;
// * what a storage failure leaves: the call, the user, the events, the storage;
// * the placeholder of a signed-in session without an ID token;
// * what a listener may do inside an event;
// * the guards on the source.
//
// The storage is the package's `InMemoryAuthStorage` (and `FileAuthStorage` where a next start matters) behind the
// decorator.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart' show AuthTokenChange;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'fakes.dart';
import 'harness.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';

/// How the storage behind the decorator answers.
enum _Mode {
  /// At once: `read` and `write` return no future.
  sync,

  /// After two turns of the event loop, before and after it touches the storage.
  slow,

  /// Writes and deletes throw; reads work.
  refusing,
}

/// Holds the next call of [kind] (`read`, `write` or `delete`) until [release] completes.
class _Gate {
  _Gate(this.kind);

  final String kind;
  bool used = false;
  final Completer<void> entered = Completer<void>();
  final Completer<void> release = Completer<void>();
}

/// The decorator: a storage of the package behind it, a line in [log] for every call, and [check] at the start and
/// the end of every call. It reports changes like a browser storage ([elsewhere]).
// ignore_for_file: only_throw_errors, comment_references
class _Checked implements ObservableAuthStorage {
  _Checked(this.log, {this.mode = _Mode.sync, AuthStorage? inner})
    : inner = inner ?? InMemoryAuthStorage();

  final AuthStorage inner;
  final List<String> log;
  _Mode mode;

  /// Called with the place (`write-start`, `read-end`, ...).
  final List<void Function(String at)> checks = <void Function(String at)>[];

  /// What a refused call throws; an [Error] for some cases.
  Object Function(String call) refusal = (String call) =>
      StateError('the storage refused the $call');
  bool failWrites = false;
  bool failDeletes = false;
  bool failReads = false;

  final List<_Gate> _gates = <_Gate>[];
  final StreamController<void> _changes = StreamController<void>.broadcast(
    sync: true,
  );

  bool get _refusing => mode == _Mode.refusing;

  void releaseAll() {
    for (final _Gate gate in _gates) {
      if (!gate.release.isCompleted) {
        gate.release.complete();
      }
    }
  }

  _Gate hold(String kind) {
    final _Gate gate = _Gate(kind);
    _gates.add(gate);
    return gate;
  }

  /// Another tab stored [value] (null: signed out) and this tab is told.
  Future<void> elsewhere(String? value) async {
    await inner.write(_key, value);
    _changes.add(null);
  }

  /// The uid stored, or null.
  Future<String?> get storedUid async => _uidIn(await inner.read(_key));

  static String? _uidIn(String? value) => value == null
      ? null
      : RegExp('"uid":"([^"]*)"').firstMatch(value)?[1] ?? '?';

  void _check(String at) {
    for (final void Function(String at) check in checks) {
      check(at);
    }
  }

  _Gate? _gateOf(String kind) {
    for (final _Gate gate in _gates) {
      if (!gate.used && gate.kind == kind) {
        gate.used = true;
        return gate;
      }
    }
    return null;
  }

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => writeIfByReadThenWrite(this, key, value, replaces);

  @override
  Stream<void> changes(String key) => _changes.stream;

  @override
  FutureOr<String?> read(String key) {
    log.add('read');
    _check('read-start');
    final _Gate? gate = _gateOf('read');
    if (gate == null && mode == _Mode.sync) {
      if (failReads) {
        throw refusal('read');
      }
      final FutureOr<String?> value = inner.read(key);
      _check('read-end');
      return value;
    }
    return () async {
      if (gate != null) {
        gate.entered.complete();
        await gate.release.future;
      }
      if (mode == _Mode.slow) {
        await pump();
        await pump();
      }
      if (failReads) {
        throw refusal('read');
      }
      final String? value = await inner.read(key);
      if (mode == _Mode.slow) {
        await pump();
        await pump();
      }
      _check('read-end');
      return value;
    }();
  }

  @override
  FutureOr<void> write(String key, String? value) {
    final String kind = value == null ? 'delete' : 'write';
    log.add(value == null ? 'delete' : 'write ${_letter(_uidIn(value))}');
    _check('$kind-start');
    final bool refuse = _refusing || (value == null ? failDeletes : failWrites);
    final _Gate? gate = _gateOf(kind);
    if (gate == null && mode != _Mode.slow) {
      if (refuse) {
        throw refusal(kind);
      }
      final FutureOr<void> done = inner.write(key, value);
      _check('$kind-end');
      return done;
    }
    return () async {
      if (gate != null) {
        gate.entered.complete();
        await gate.release.future;
      }
      if (mode == _Mode.slow) {
        await pump();
        await pump();
      }
      if (_refusing || (value == null ? failDeletes : failWrites)) {
        throw refusal(kind);
      }
      await inner.write(key, value);
      if (mode == _Mode.slow) {
        await pump();
        await pump();
      }
      _check('$kind-end');
    }();
  }
}

/// `uid-of-b@x.com` is `b`.
String? _letter(String? uid) => uid == null
    ? null
    : uid.startsWith('uid-of-')
    ? uid.substring(7, 8)
    : uid;

String _uidOf(String who) => 'uid-of-$who@x.com';

/// The user of an ID token.
String _sub(String token) {
  final String payload = token.split('.')[1];
  final Object? claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(payload))),
  );
  return (claims! as Map<String, Object?>)['sub']! as String;
}

/// The checker of one instance: it records `uid` at each event of `onTokenChanged`, and [check] compares the
/// getters with it.
class _Watch {
  _Watch(this.auth, this.log, {this.name = ''}) {
    _subscription = auth.onTokenChanged.listen(
      _onToken,
      onDone: () => done = true,
    );
  }

  final FirebaseAuth auth;
  final List<String> log;
  final String name;
  late final StreamSubscription<AuthTokenChange> _subscription;

  /// `uid` as it was at the last event; an instance starts with nobody.
  String? announced;

  /// Whether the last event carried an ID token (not the placeholder, not the empty token).
  bool hasToken = false;
  bool done = false;

  /// The events: the letter of the user of the token, `placeholder(b)` with the user read from `uid`, or `''`.
  final List<String> events = <String>[];
  final List<String> violations = <String>[];

  void _onToken(AuthTokenChange change) {
    final String? uid = auth.uid;
    announced = uid;
    final String token = change.token;
    final String event;
    if (token.isEmpty) {
      event = "''";
      if (uid != null) {
        violations.add('D4: an empty token while uid is $uid');
      }
    } else if (token == FirebaseAuth.tokenChangedPlaceholder) {
      event = 'placeholder(${_letter(uid)})';
    } else {
      event = _letter(_sub(token))!;
    }
    hasToken =
        token.isNotEmpty && token != FirebaseAuth.tokenChangedPlaceholder;
    events.add(event);
    log.add('$name$event');
  }

  /// The getters answer for what was last announced.
  void check(String at) {
    final String? uid = auth.uid;
    final String? user = auth.currentUser?.uid;
    if (uid != announced || user != announced) {
      violations.add(
        '$name$at: uid=${_letter(uid)} currentUser=${_letter(user)} announced=${_letter(announced)}',
      );
    }
  }

  /// With a fresh token: `getAccessToken` gives the token of the announced user.
  Future<void> checkToken() async {
    check('token');
    if (!hasToken || auth.uid == null) {
      return;
    }
    final String? before = announced;
    final String token = (await auth.getAccessToken(forceRefresh: false)).token;
    if (before == announced && _sub(token) != announced) {
      violations.add(
        '${name}getAccessToken: ${_letter(_sub(token))}, announced ${_letter(announced)}',
      );
    }
  }

  Future<void> cancel() => _subscription.cancel();
}

/// The error of [call], or null.
Future<Object?> _res(Future<Object?> call) =>
    call.then<Object?>((_) => null, onError: (Object e) => e);

Future<void> _settle() async {
  for (int i = 0; i < 20; i++) {
    await pump();
  }
}

/// One test: a backend, the decorated storage, and the instances with their checkers.
class _Rig {
  _Rig({_Mode mode = _Mode.sync, AuthStorage? inner}) {
    _current = this;
    storage = _Checked(log, mode: _Mode.sync, inner: inner);
    _mode = mode;
  }

  final FakeBackend backend = FakeBackend();
  final List<String> log = <String>[];
  late final _Checked storage;
  late final _Mode _mode;
  final List<_Watch> watches = <_Watch>[];
  final List<FirebaseAuth> instances = <FirebaseAuth>[];

  /// The seeding is done with a storage that works; [start] switches to the mode of the test and clears the log.
  void start() {
    storage.mode = _mode;
    log.clear();
    for (final _Watch watch in watches) {
      watch.events.clear();
    }
  }

  /// A new instance on the storage, with its checker.
  FirebaseAuth create({String name = '', AuthStorage? storage}) {
    final FirebaseAuth auth = backend.create(storage: storage ?? this.storage);
    instances.add(auth);
    if (storage == null) {
      final _Watch watch = _Watch(auth, log, name: name);
      watches.add(watch);
      this.storage.checks.add(watch.check);
    }
    return auth;
  }

  _Watch watchOf(FirebaseAuth auth) =>
      watches.firstWhere((_Watch w) => identical(w.auth, auth));

  Future<UserCredential> signIn(FirebaseAuth auth, String who) =>
      auth.signInWithEmailAndPassword(email: '$who@x.com', password: 'pw');

  /// The stored value of a session of [who], made by an instance of its own (another tab, an earlier run).
  /// [rotated]: with a refresh token that was rotated once.
  Future<String> sessionOf(String who, {bool rotated = false}) async {
    final InMemoryAuthStorage own = InMemoryAuthStorage();
    final FirebaseAuth other = backend.create(storage: own);
    await signIn(other, who);
    if (rotated) {
      final Map<String, FutureOr<http.Response> Function(Map<String, Object?>)>
      saved =
          Map<
            String,
            FutureOr<http.Response> Function(Map<String, Object?>)
          >.of(backend.overrides);
      rotateRefreshTokens();
      await other.getAccessToken(forceRefresh: true);
      await _settle();
      backend.overrides
        ..clear()
        ..addAll(saved);
    }
    final String value = own.read(_key)!;
    await other.dispose();
    return value;
  }

  /// From now on a token refresh answers with a new refresh token, so the session is written again.
  void rotateRefreshTokens() {
    int serial = 0;
    backend.on('token', (Map<String, Object?> body) {
      final String uid = (body['refresh_token']! as String).split(':')[1];
      return jsonResponse(<String, Object?>{
        'id_token': idToken(
          uid,
          expires: backend.clock.now.add(const Duration(hours: 1)),
          tag: 'rotated${serial++}',
        ),
        'refresh_token': 'refresh:$uid:${serial + 100}',
        'expires_in': '3600',
        'user_id': uid,
      });
    });
  }

  /// The user a new instance restores from the storage (the next start).
  Future<String?> nextStart() async {
    final _Mode mode = storage.mode;
    storage.mode = _Mode.sync;
    final List<String> saved = List<String>.of(log);
    final List<void Function(String)> checks = List<void Function(String)>.of(
      storage.checks,
    );
    storage.checks.clear();
    final FirebaseAuth next = backend.create(storage: storage);
    try {
      await next.restore();
      return _letter(next.uid);
    } finally {
      await next.dispose();
      storage
        ..mode = mode
        ..checks.addAll(checks);
      log
        ..clear()
        ..addAll(saved);
    }
  }

  List<String> get violations => <String>[
    for (final _Watch watch in watches) ...watch.violations,
  ];

  /// The end of every test: the getters still answer for what was announced, also the token.
  Future<void> verify() async {
    await _settle();
    for (final _Watch watch in watches) {
      if (!watch.done) {
        await watch.checkToken();
      }
    }
    expect(violations, isEmpty);
  }

  Future<void> dispose() async {
    // A call left held would hold the lane of the key, which the tests share.
    storage.releaseAll();
    for (final FirebaseAuth auth in instances) {
      await auth.dispose();
    }
  }
}

/// The rig of the running test.
_Rig? _current;

/// A test with the checker after every step, not only at the storage calls: whenever a piece of code of the test's
/// zone has run to its end (the test body between two awaits, a continuation of the client, a timer), the getters
/// of every instance answer for what was last announced. An event that comes one microtask after the change of
/// the session fails here, whether or not a storage call lies between the two.
void _stepTest(String name, Future<void> Function() body) {
  test(name, () {
    int depth = 0;
    R step<R>(R Function() run) {
      depth++;
      try {
        return run();
      } finally {
        if (--depth == 0) {
          for (final _Watch watch in _current?.watches ?? const <_Watch>[]) {
            if (!watch.done) {
              watch.check('step');
            }
          }
        }
      }
    }

    return runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        run: <R>(Zone self, ZoneDelegate parent, Zone zone, R Function() f) =>
            step(() => parent.run(zone, f)),
        runUnary:
            <R, T>(
              Zone self,
              ZoneDelegate parent,
              Zone zone,
              R Function(T) f,
              T arg,
            ) => step(() => parent.runUnary(zone, f, arg)),
        runBinary:
            <R, T1, T2>(
              Zone self,
              ZoneDelegate parent,
              Zone zone,
              R Function(T1, T2) f,
              T1 a,
              T2 b,
            ) => step(() => parent.runBinary(zone, f, a, b)),
      ),
    );
  });
}

void main() {
  late _Rig rig;

  tearDown(() async {
    final List<String> violations = rig.violations;
    await rig.dispose();
    expect(
      violations,
      isEmpty,
      reason: 'the getters answered for a state that was not announced',
    );
  });

  // What each ordering leaves in the log: the events of `onTokenChanged` (the letter of the user, `placeholder(b)`,
  // `''`) and the storage calls, in the order they happened. An event stands before the storage call of its step
  // in every line.
  group('orderings: the event comes before the storage call of its step', () {
    /// [expected]: the log, per mode when the modes differ.
    void ordering(
      String name,
      Future<void> Function(_Rig rig) body,
      Object expected,
    ) {
      for (final _Mode mode in _Mode.values) {
        _stepTest('$name (${mode.name} storage)', () async {
          rig = _Rig(mode: mode);
          await body(rig);
          await rig.verify();
          final String want = expected is String
              ? expected
              : (expected as Map<_Mode, String>)[mode]!;
          expect(rig.log.join(', '), want);
        });
      }
    }

    /// An instance with [who] signed in and stored; the log starts after it.
    Future<FirebaseAuth> signedIn(_Rig rig, String who) async {
      final FirebaseAuth auth = rig.create();
      await rig.signIn(auth, who);
      rig.start();
      return auth;
    }

    ordering(
      'a sign-in over nobody',
      (_Rig rig) async {
        final FirebaseAuth auth = rig.create();
        rig.start();
        await _res(rig.signIn(auth, 'b'));
        expect(auth.uid, _uidOf('b'));
      },
      <_Mode, String>{
        _Mode.sync: 'b, write b',
        _Mode.slow: 'b, write b',
        // The delete that follows a refused write of a sign-in.
        _Mode.refusing: 'b, write b, delete',
      },
    );

    ordering(
      'a sign-in over A',
      (_Rig rig) async {
        final FirebaseAuth auth = await signedIn(rig, 'a');
        await _res(rig.signIn(auth, 'b'));
        expect(auth.uid, _uidOf('b'));
      },
      <_Mode, String>{
        _Mode.sync: 'b, write b',
        _Mode.slow: 'b, write b',
        _Mode.refusing: 'b, write b, delete',
      },
    );

    ordering(
      'updateCurrentUser with the user of another instance',
      (_Rig rig) async {
        final FirebaseAuth auth = await signedIn(rig, 'a');
        final FirebaseAuth other = rig.create(storage: InMemoryAuthStorage());
        await rig.signIn(other, 'c');
        await _res(auth.updateCurrentUser(other.currentUser));
        expect(auth.uid, _uidOf('c'));
      },
      <_Mode, String>{
        _Mode.sync: 'c, write c',
        _Mode.slow: 'c, write c',
        _Mode.refusing: 'c, write c, delete',
      },
    );

    ordering(
      'updateCurrentUser with a restored user: the placeholder',
      (_Rig rig) async {
        final FirebaseAuth auth = await signedIn(rig, 'a');
        final InMemoryAuthStorage own = InMemoryAuthStorage()
          ..write(_key, await rig.sessionOf('c'));
        final FirebaseAuth other = rig.create(storage: own);
        await other.restore();
        await _res(auth.updateCurrentUser(other.currentUser));
        expect(auth.uid, _uidOf('c'));
      },
      <_Mode, String>{
        _Mode.sync: 'placeholder(c), write c',
        _Mode.slow: 'placeholder(c), write c',
        _Mode.refusing: 'placeholder(c), write c, delete',
      },
    );

    ordering('a sign-out', (_Rig rig) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      await _res(auth.signOut());
      expect(auth.uid, isNull);
    }, "'', delete");

    ordering('a sign-out the backend forces (the account is disabled)', (
      _Rig rig,
    ) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      rig.backend.on(
        'token',
        (Map<String, Object?> body) => errorResponse('USER_DISABLED'),
      );
      await expectLater(
        auth.getAccessToken(forceRefresh: true),
        throwsAuth('user-disabled'),
      );
      expect(auth.uid, isNull);
    }, "'', delete");

    ordering('a token refresh that keeps the refresh token', (_Rig rig) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      await auth.getAccessToken(forceRefresh: true);
    }, 'a');

    ordering('a token refresh that rotates the refresh token', (
      _Rig rig,
    ) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      rig.rotateRefreshTokens();
      await _res(auth.getAccessToken(forceRefresh: true));
      // The read is the look for a session another tab stored meanwhile: it comes after the event too.
    }, 'a, read, write a');

    ordering('a reload that changes the data of the user', (_Rig rig) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      rig.backend.accounts[_uidOf('a')]!['displayName'] = 'A';
      await _res(auth.reload());
      expect(auth.currentUser!.displayName, 'A');
      // Neither the uid nor the ID token changes: no token event.
    }, 'read, write a');

    ordering('a restore', (_Rig rig) async {
      rig.storage.inner.write(_key, await rig.sessionOf('a'));
      final FirebaseAuth auth = rig.create();
      rig.start();
      await auth.restore();
      expect(auth.uid, _uidOf('a'));
    }, 'read, placeholder(a)');

    ordering(
      'a restore that a sign-in overtakes',
      (_Rig rig) async {
        rig.storage.inner.write(_key, await rig.sessionOf('a'));
        final FirebaseAuth auth = rig.create();
        rig.start();
        final _Gate read = rig.storage.hold('read');
        final Future<void> restored = auth.restore();
        await read.entered.future;
        final Future<Object?> signedInB = _res(rig.signIn(auth, 'b'));
        await _settle();
        read.release.complete();
        await restored;
        await signedInB;
        expect(auth.uid, _uidOf('b'));
      },
      <_Mode, String>{
        _Mode.sync: 'read, b, write b',
        _Mode.slow: 'read, b, write b',
        _Mode.refusing: 'read, b, write b, delete',
      },
    );

    ordering('a switch to the emulator during a restore', (_Rig rig) async {
      rig.storage.inner.write(_key, await rig.sessionOf('a'));
      final FirebaseAuth auth = rig.create();
      rig.start();
      final _Gate read = rig.storage.hold('read');
      final Future<Object?> restored = _res(auth.restore());
      await read.entered.future;
      auth.useAuthEmulator('localhost:9099');
      read.release.complete();
      await restored;
      await _settle();
      expect(auth.uid, isNull, reason: 'the session is of the real service');
      // Nobody was shown yet, so the switch has no event; then the read of the restore it owes.
    }, 'read, read');

    ordering('another tab signs out', (_Rig rig) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      await rig.storage.elsewhere(null);
      await _settle();
      expect(auth.uid, isNull);
    }, "read, ''");

    ordering('another tab signs in another user', (_Rig rig) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      await rig.storage.elsewhere(await rig.sessionOf('c'));
      await _settle();
      expect(auth.uid, _uidOf('c'));
    }, 'read, placeholder(c)');

    ordering('another tab stores new tokens of the same user', (
      _Rig rig,
    ) async {
      final FirebaseAuth auth = await signedIn(rig, 'a');
      final String rotated = await rig.sessionOf('a', rotated: true);
      await rig.storage.elsewhere(rotated);
      await _settle();
      expect(auth.uid, _uidOf('a'));
      expect(auth.refreshToken, contains(':10'));
      // Neither the uid nor the ID token changes: no token event.
    }, 'read');

    ordering(
      'another tab signs in another user during a write of this tab',
      (_Rig rig) async {
        final FirebaseAuth auth = await signedIn(rig, 'a');
        final String other = await rig.sessionOf('c');
        rig.rotateRefreshTokens();
        final _Gate write = rig.storage.hold('write');
        final Future<Object?> refreshed = _res(
          auth.getAccessToken(forceRefresh: true),
        );
        await write.entered.future;
        await rig.storage.elsewhere(other);
        await _settle();
        write.release.complete();
        await refreshed;
        await _settle();
      },
      <_Mode, String>{
        // The write of this tab lands over the session of the other tab: the read of the change waits for it and
        // finds this tab's own session.
        _Mode.sync: 'a, read, write a, read',
        _Mode.slow: 'a, read, write a, read',
        // The write is refused, so the storage holds the session of the other tab, and this tab follows it.
        _Mode.refusing: 'a, read, write a, read, placeholder(c)',
      },
    );

    ordering(
      'a sign-in that a sign-out overtakes during its write',
      (_Rig rig) async {
        final FirebaseAuth auth = await signedIn(rig, 'a');
        final _Gate write = rig.storage.hold('write');
        final Future<Object?> signedInB = _res(rig.signIn(auth, 'b'));
        await write.entered.future;
        expect(auth.uid, _uidOf('b'));
        expect(rig.watchOf(auth).events, <String>['b']);
        final Future<Object?> signedOut = _res(auth.signOut());
        await _settle();
        write.release.complete();
        expect(
          await signedInB,
          isA<FirebaseAuthException>().having(
            (FirebaseAuthException e) => e.code,
            'code',
            'cancelled',
          ),
        );
        await signedOut;
        expect(auth.uid, isNull);
      },
      <_Mode, String>{
        _Mode.sync: "b, write b, '', delete",
        _Mode.slow: "b, write b, '', delete",
        // The delete after the refused write, then that of the sign-out.
        _Mode.refusing: "b, write b, '', delete, delete",
      },
    );

    ordering(
      'a sign-in that a second sign-in overtakes during its write',
      (_Rig rig) async {
        final FirebaseAuth auth = await signedIn(rig, 'a');
        final _Gate write = rig.storage.hold('write');
        final Future<Object?> signedInB = _res(rig.signIn(auth, 'b'));
        await write.entered.future;
        final Future<Object?> signedInC = _res(rig.signIn(auth, 'c'));
        await _settle();
        expect(auth.uid, _uidOf('c'));
        write.release.complete();
        expect(
          await signedInB,
          isA<FirebaseAuthException>().having(
            (FirebaseAuthException e) => e.code,
            'code',
            'cancelled',
          ),
        );
        await signedInC;
        expect(auth.uid, _uidOf('c'));
      },
      <_Mode, String>{
        _Mode.sync: 'b, write b, c, write c',
        _Mode.slow: 'b, write b, c, write c',
        _Mode.refusing: 'b, write b, c, delete, write c, delete',
      },
    );

    ordering(
      'a dispose during the write of a sign-in',
      (_Rig rig) async {
        final FirebaseAuth auth = await signedIn(rig, 'a');
        final _Gate write = rig.storage.hold('write');
        final Future<Object?> signedInB = _res(rig.signIn(auth, 'b'));
        await write.entered.future;
        final Future<void> disposed = auth.dispose();
        expect(auth.uid, isNull);
        expect(rig.watchOf(auth).events, <String>['b', "''"]);
        write.release.complete();
        expect(await signedInB, isA<FirebaseAuthDisposedError>());
        await disposed;
        expect(rig.watchOf(auth).done, isTrue);
      },
      <_Mode, String>{
        _Mode.sync: "b, write b, ''",
        _Mode.slow: "b, write b, ''",
        _Mode.refusing: "b, write b, '', delete",
      },
    );
  });

  group('the checker: at every storage call uid is the announced one', () {
    for (final _Mode mode in <_Mode>[_Mode.sync, _Mode.slow, _Mode.refusing]) {
      _stepTest('overlapping calls of two tabs, across a dispose '
          '(${mode.name} storage)', () async {
        rig = _Rig(mode: mode);
        int checksRun = 0;
        rig.storage.checks.add((String at) => checksRun++);
        final FirebaseAuth one = rig.create(name: '1:');
        final FirebaseAuth two = rig.create(name: '2:');
        final FirebaseAuth other = rig.create(storage: InMemoryAuthStorage());
        await rig.signIn(other, 'e');
        final String ofC = await rig.sessionOf('c');
        rig.start();

        final List<Future<Object?>> calls = <Future<Object?>>[
          _res(rig.signIn(one, 'a')),
          _res(rig.signIn(two, 'b')),
        ];
        await _settle();
        calls
          ..add(_res(rig.signIn(one, 'c')))
          ..add(_res(one.signOut()))
          ..add(_res(two.getAccessToken(forceRefresh: true)));
        await _settle();
        rig.rotateRefreshTokens();
        calls
          ..add(_res(two.getAccessToken(forceRefresh: true)))
          ..add(_res(rig.signIn(one, 'd')))
          ..add(_res(one.updateCurrentUser(other.currentUser)));
        await pump();
        calls.add(_res(two.signOut()));
        await _settle();
        await rig.storage.elsewhere(ofC);
        calls.add(_res(one.getAccessToken(forceRefresh: true)));
        await _settle();
        await rig.storage.elsewhere(null);
        await _settle();
        calls.add(_res(rig.signIn(two, 'a')));
        final _Gate write = rig.storage.hold('write');
        calls.add(_res(rig.signIn(one, 'b')));
        await write.entered.future;
        final Future<void> disposed = one.dispose();
        write.release.complete();
        await disposed;
        await Future.wait(calls);
        await rig.verify();
        expect(rig.watchOf(one).done, isTrue);
        expect(one.uid, isNull);
        expect(checksRun, greaterThan(10));
      });
    }

    test('the checker notices a state that was not announced', () async {
      // The control of the checker: an instance whose events it does not hear.
      rig = _Rig();
      final FirebaseAuth auth = rig.create();
      final _Watch watch = rig.watchOf(auth);
      await watch.cancel();
      await rig.signIn(auth, 'a');
      expect(watch.violations, isNotEmpty);
      watch.violations.clear();
      watch.done = true;
    });
  });

  group('a session that a later one overtakes during its write is announced '
      'all the same (the orderings of the Data Connect review)', () {
    _stepTest('a sign-in of B in its write, then an anonymous sign-in: '
        '[B, anon]', () async {
      rig = _Rig();
      final FirebaseAuth auth = rig.create();
      final _Watch watch = rig.watchOf(auth);
      rig.start();
      final _Gate write = rig.storage.hold('write');
      final Future<Object?> signedInB = _res(rig.signIn(auth, 'b'));
      await write.entered.future;
      expect(watch.events, <String>['b']);
      expect(auth.uid, _uidOf('b'));
      final Future<Object?> anonymous = _res(auth.signInAnonymously());
      await _settle();
      expect(watch.events, <String>['b', 'anon-user']);
      expect(auth.uid, 'anon-user');
      expect(await rig.storage.storedUid, isNull, reason: 'the write is held');
      write.release.complete();
      expect(await signedInB, isNotNull);
      expect(await anonymous, isNull);
      await rig.verify();
      expect(watch.events, <String>['b', 'anon-user']);
      expect(await rig.storage.storedUid, 'anon-user');
      expect(await rig.nextStart(), 'anon-user');
    });

    _stepTest(
      "a sign-in of B in its write, then a sign-out: [B, '']",
      () async {
        rig = _Rig();
        final FirebaseAuth auth = rig.create();
        final _Watch watch = rig.watchOf(auth);
        rig.start();
        final _Gate write = rig.storage.hold('write');
        final Future<Object?> signedInB = _res(rig.signIn(auth, 'b'));
        await write.entered.future;
        expect(watch.events, <String>['b']);
        final Future<Object?> signedOut = _res(auth.signOut());
        await _settle();
        expect(watch.events, <String>['b', "''"]);
        expect(auth.uid, isNull);
        write.release.complete();
        expect(await signedInB, isNotNull);
        expect(await signedOut, isNull);
        await rig.verify();
        expect(watch.events, <String>['b', "''"]);
        expect(await rig.storage.storedUid, isNull);
        expect(await rig.nextStart(), isNull);
      },
    );
  });

  group('a storage failure never hides a state', () {
    for (final _Mode mode in <_Mode>[_Mode.sync, _Mode.slow]) {
      _stepTest(
        'a sign-in whose write fails, A stored, the delete works: signed '
        'in, announced, the storage empty (${mode.name} storage)',
        () async {
          rig = _Rig(mode: mode);
          final FirebaseAuth auth = await _signedIn(rig, 'a');
          rig.storage.failWrites = true;
          Object? error;
          StackTrace? trace;
          try {
            await rig.signIn(auth, 'b');
          } on Object catch (e, s) {
            error = e;
            trace = s;
          }
          expect(
            error,
            isA<FirebaseAuthSessionNotSavedException>()
                .having(
                  (FirebaseAuthException e) => e.code,
                  'code',
                  'session-not-saved',
                )
                .having(
                  (FirebaseAuthSessionNotSavedException e) => e.user.uid,
                  'user.uid',
                  _uidOf('b'),
                )
                .having(
                  (FirebaseAuthSessionNotSavedException e) => e.storageError,
                  'storageError',
                  isStateError,
                )
                .having(
                  (FirebaseAuthException e) => e.message,
                  'message',
                  allOf(
                    FirebaseAuthSessionNotSavedException.defaultMessage,
                    isNot(contains('the storage refused the write')),
                  ),
                ),
          );
          expect(
            '$trace',
            contains('_Checked.write'),
            reason: 'the stack trace of the storage error',
          );
          expect(auth.uid, _uidOf('b'));
          expect(
            identical(
              auth.currentUser,
              (error! as FirebaseAuthSessionNotSavedException).user,
            ),
            isTrue,
          );
          expect(rig.log.join(', '), 'b, write b, delete');
          expect(await rig.storage.storedUid, isNull);
          expect(await rig.nextStart(), isNull);
          expect(
            (await auth.getAccessToken(forceRefresh: false)).token,
            isNotEmpty,
          );

          // Unsaved, and written at the next change of the session.
          rig.storage.failWrites = false;
          rig.rotateRefreshTokens();
          await auth.getAccessToken(forceRefresh: true);
          await rig.verify();
          expect(await rig.storage.storedUid, _uidOf('b'));
          expect(await rig.nextStart(), 'b');
        },
      );
    }

    _stepTest('updateCurrentUser whose write fails: the same', () async {
      rig = _Rig();
      final FirebaseAuth auth = await _signedIn(rig, 'a');
      final FirebaseAuth other = rig.create(storage: InMemoryAuthStorage());
      await rig.signIn(other, 'c');
      rig.storage.failWrites = true;
      await expectLater(
        auth.updateCurrentUser(other.currentUser),
        throwsNotSaved(isStateError),
      );
      expect(auth.uid, _uidOf('c'));
      expect(rig.log.join(', '), 'c, write c, delete');
      expect(await rig.storage.storedUid, isNull);
      await rig.verify();
    });

    _stepTest('a sign-in whose write fails over the stored session of the same '
        'user: that session is left', () async {
      rig = _Rig();
      final FirebaseAuth auth = await _signedIn(rig, 'a');
      rig.storage.failWrites = true;
      await expectLater(rig.signIn(auth, 'a'), throwsNotSaved(isStateError));
      expect(auth.uid, _uidOf('a'));
      expect(rig.log.join(', '), 'a, write a');
      expect(await rig.storage.storedUid, _uidOf('a'));
      await rig.verify();
    });

    _stepTest(
      'a sign-in whose write and delete fail: signed in, announced, the '
      'session of A stays stored and comes back at the next start',
      () async {
        rig = _Rig(mode: _Mode.refusing);
        final FirebaseAuth auth = await _signedIn(rig, 'a');
        await expectLater(rig.signIn(auth, 'b'), throwsNotSaved(isStateError));
        expect(auth.uid, _uidOf('b'));
        expect(rig.log.join(', '), 'b, write b, delete');
        expect(await rig.storage.storedUid, _uidOf('a'));
        expect(await rig.nextStart(), 'a');
        await rig.verify();
      },
    );

    _stepTest('a storage that throws an Error: the same exception', () async {
      rig = _Rig();
      final FirebaseAuth auth = await _signedIn(rig, 'a');
      rig.storage
        ..failWrites = true
        ..refusal = (String call) => _Broken();
      await expectLater(rig.signIn(auth, 'b'), throwsNotSaved(isA<_Broken>()));
      expect(auth.uid, _uidOf('b'));
      expect(rig.watchOf(auth).events, <String>['b']);
      expect(await rig.storage.storedUid, isNull);
      await rig.verify();
    });

    for (final _Mode mode in <_Mode>[_Mode.sync, _Mode.slow]) {
      _stepTest('the listeners get a turn before the sign-in throws: a write '
          'issued in the catch is behind the switch of the user '
          '(${mode.name} storage)', () async {
        rig = _Rig(mode: mode);
        final FirebaseAuth auth = await _signedIn(rig, 'a');
        // Like Firestore: the switch of the user is queued when the token event comes, and runs in a later turn.
        final List<String> queue = <String>[];
        final StreamSubscription<AuthTokenChange> subscription = auth
            .onTokenChanged
            .listen((AuthTokenChange change) {
              final String? uid = auth.uid;
              Timer.run(() => queue.add('switch to ${_letter(uid)}'));
            });
        rig.storage.failWrites = true;
        try {
          await rig.signIn(auth, 'b');
          fail('the write was refused');
        } on FirebaseAuthSessionNotSavedException catch (e) {
          queue.add('write as ${_letter(e.user.uid)}');
        }
        expect(queue, <String>['switch to b', 'write as b']);
        await subscription.cancel();
        await rig.verify();
      });
    }

    _stepTest('a sign-out whose delete fails: signed out, announced before the '
        'delete, the storage error thrown, the delete owed', () async {
      rig = _Rig();
      final FirebaseAuth auth = await _signedIn(rig, 'a');
      rig.storage.failDeletes = true;
      await expectLater(auth.signOut(), throwsStateError);
      expect(auth.uid, isNull);
      expect(rig.log.join(', '), "'', delete");
      expect(await rig.storage.storedUid, _uidOf('a'));
      rig.storage.failDeletes = false;
      await auth.signOut();
      expect(rig.log.join(', '), "'', delete, delete");
      expect(await rig.storage.storedUid, isNull);
      await rig.verify();
    });

    _stepTest(
      'a refresh with a rotated token whose write fails: the new token in '
      'use and announced, written at the next refresh',
      () async {
        rig = _Rig();
        final FirebaseAuth auth = await _signedIn(rig, 'a');
        final String before = (await rig.storage.inner.read(_key))!;
        rig.rotateRefreshTokens();
        rig.storage.failWrites = true;
        await expectLater(
          auth.getAccessToken(forceRefresh: true),
          throwsStateError,
        );
        expect(rig.log.join(', '), 'a, read, write a');
        expect(auth.uid, _uidOf('a'));
        expect(
          (await auth.getAccessToken(forceRefresh: false)).token,
          contains('.'),
        );
        expect(auth.refreshToken, isNot('refresh:${_uidOf('a')}'));
        expect(await rig.storage.inner.read(_key), before);
        rig.storage.failWrites = false;
        await auth.getAccessToken(forceRefresh: true);
        expect(
          await rig.storage.inner.read(_key),
          contains(auth.refreshToken!),
        );
        await rig.verify();
      },
    );

    _stepTest(
      'a reload whose write fails: the new data in use, the storage error '
      'thrown',
      () async {
        rig = _Rig();
        final FirebaseAuth auth = await _signedIn(rig, 'a');
        final String before = (await rig.storage.inner.read(_key))!;
        rig.backend.accounts[_uidOf('a')]!['displayName'] = 'A';
        rig.storage.failWrites = true;
        await expectLater(auth.reload(), throwsStateError);
        expect(auth.currentUser!.displayName, 'A');
        expect(rig.log.join(', '), 'read, write a');
        expect(await rig.storage.inner.read(_key), before);
        await rig.verify();
      },
    );

    _stepTest(
      'a restore whose read fails: nobody, nothing announced, the error '
      'at authStateReady',
      () async {
        rig = _Rig();
        rig.storage.inner.write(_key, await rig.sessionOf('a'));
        final FirebaseAuth auth = rig.create();
        rig.start();
        rig.storage.failReads = true;
        final Future<Object?> restored = _res(auth.restore());
        await expectLater(auth.authStateReady(), throwsStateError);
        expect(await restored, isStateError);
        expect(auth.uid, isNull);
        expect(rig.log.join(', '), 'read');
        expect(await rig.storage.storedUid, _uidOf('a'));
        rig.storage.failReads = false;
        await rig.verify();
      },
    );
  });

  group('an owed delete of the older session and the writes after it', () {
    /// B signed in over the stored A; the write of B and the delete of A were refused; the storage works again.
    Future<FirebaseAuth> unsavedOverA(_Rig rig) async {
      final FirebaseAuth auth = await _signedIn(rig, 'a');
      rig.storage.mode = _Mode.refusing;
      await expectLater(rig.signIn(auth, 'b'), throwsNotSaved(isStateError));
      rig.storage.mode = _Mode.sync;
      expect(await rig.storage.storedUid, _uidOf('a'));
      rig.log.clear();
      return auth;
    }

    _stepTest('a later write of the session that succeeds cancels it: nothing '
        'deletes the session of B afterwards', () async {
      rig = _Rig();
      final FirebaseAuth auth = await unsavedOverA(rig);
      rig.rotateRefreshTokens();
      await auth.getAccessToken(forceRefresh: true);
      // No look for a session another tab stored: nothing of this session is in the storage.
      expect(rig.log.join(', '), 'b, write b');
      expect(await rig.storage.storedUid, _uidOf('b'));

      // Whatever retries the owed deletes finds none: more writes, a restore, a sign-out of a second instance.
      rig.backend.accounts[_uidOf('b')]!['displayName'] = 'B';
      await auth.reload();
      await auth.getAccessToken(forceRefresh: true);
      await auth.restore();
      await _settle();
      expect(rig.log.where((String l) => l == 'delete'), isEmpty);
      expect(await rig.storage.storedUid, _uidOf('b'));
      expect(await rig.nextStart(), 'b');

      // The sign-out deletes once: its own delete.
      rig.log.clear();
      await auth.signOut();
      expect(rig.log.join(', '), "'', delete");
      expect(await rig.storage.storedUid, isNull);
      // And nothing is owed after it: a sign-in of another instance stays.
      final FirebaseAuth two = rig.create(name: '2:');
      await rig.signIn(two, 'c');
      rig.log.clear();
      await auth.signOut();
      expect(rig.log, isEmpty);
      expect(await rig.storage.storedUid, _uidOf('c'));
      await rig.verify();
    });

    _stepTest(
      'without a write, the sign-out pays it: the session of A goes',
      () async {
        rig = _Rig();
        final FirebaseAuth auth = await unsavedOverA(rig);
        await auth.signOut();
        expect(rig.log.join(', '), "'', delete");
        expect(await rig.storage.storedUid, isNull);
        expect(await rig.nextStart(), isNull);
        rig.log.clear();
        await auth.signOut();
        expect(rig.log, isEmpty, reason: 'nothing is owed any more');
        await rig.verify();
      },
    );

    _stepTest(
      'the write that cancels it comes with the next new token, also one '
      'that keeps the refresh token; until then the session of A stays',
      () async {
        rig = _Rig();
        final FirebaseAuth auth = await unsavedOverA(rig);
        await auth.getAccessToken(forceRefresh: false);
        await auth.restore();
        await _settle();
        expect(rig.log, <String>[
          'read',
        ], reason: 'while B is signed in it is not retried');
        expect(await rig.storage.storedUid, _uidOf('a'));
        await auth.getAccessToken(forceRefresh: true);
        await _settle();
        expect(rig.log.join(', '), 'read, b, write b');
        expect(await rig.storage.storedUid, _uidOf('b'));
        await auth.signOut();
        expect(rig.log.join(', '), "read, b, write b, '', delete");
        await rig.verify();
      },
    );

    _stepTest(
      'the storage refuses again at the sign-out: the delete stays owed '
      'and is paid by the next sign-out',
      () async {
        rig = _Rig();
        final FirebaseAuth auth = await unsavedOverA(rig);
        rig.storage.failDeletes = true;
        await expectLater(auth.signOut(), throwsStateError);
        expect(auth.uid, isNull);
        expect(await rig.storage.storedUid, _uidOf('a'));
        rig.storage.failDeletes = false;
        await auth.signOut();
        expect(await rig.storage.storedUid, isNull);
        expect(await rig.nextStart(), isNull);
        await rig.verify();
      },
    );

    _stepTest(
      'a next start on a file: the user of the write that cancelled the '
      'owed delete',
      () async {
        final Directory directory = Directory.systemTemp.createTempSync(
          'session_announce',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final File file = File('${directory.path}/auth.json');
        rig = _Rig(inner: FileAuthStorage(file.path));
        final FirebaseAuth auth = await unsavedOverA(rig);
        rig.rotateRefreshTokens();
        await auth.getAccessToken(forceRefresh: true);
        await rig.verify();
        await auth.dispose();
        final FirebaseAuth next = rig.backend.create(
          storage: FileAuthStorage(file.path),
        );
        await next.restore();
        expect(next.uid, _uidOf('b'));
        await next.dispose();
      },
    );
  });

  group('a signed-in session without an ID token is announced with the '
      'placeholder, never with the empty token', () {
    test('the placeholder is a constant that is no token', () {
      rig = _Rig();
      expect(
        FirebaseAuth.tokenChangedPlaceholder,
        'firebase-auth:token-changed',
      );
      expect(FirebaseAuth.tokenChangedPlaceholder.split('.'), hasLength(1));
    });

    _stepTest(
      'on every path: the empty token only with nobody signed in',
      () async {
        rig = _Rig();
        rig.storage.inner.write(_key, await rig.sessionOf('a'));
        final String ofC = await rig.sessionOf('c');
        final InMemoryAuthStorage own = InMemoryAuthStorage()
          ..write(_key, await rig.sessionOf('d'));
        final FirebaseAuth other = rig.create(storage: own);
        await other.restore();
        final FirebaseAuth auth = rig.create();
        // The raw events, with uid at the event.
        final List<(String, String?)> raw = <(String, String?)>[];
        final StreamSubscription<AuthTokenChange> subscription = auth
            .onTokenChanged
            .listen((AuthTokenChange change) {
              raw.add((
                change.token == FirebaseAuth.tokenChangedPlaceholder
                    ? 'placeholder'
                    : change.token.isEmpty
                    ? ''
                    : 'token',
                _letter(auth.uid),
              ));
            });
        rig.start();
        await auth.restore();
        await auth.getAccessToken(forceRefresh: false);
        await rig.storage.elsewhere(ofC);
        await _settle();
        await auth.updateCurrentUser(other.currentUser);
        await rig.storage.elsewhere(null);
        await _settle();
        await rig.signIn(auth, 'b');
        await auth.signOut();
        await auth.updateCurrentUser(other.currentUser);
        await rig.verify();
        await auth.dispose();
        expect(raw, <(String, String?)>[
          ('placeholder', 'a'),
          ('token', 'a'),
          ('placeholder', 'c'),
          ('placeholder', 'd'),
          ('', null),
          ('token', 'b'),
          ('', null),
          ('placeholder', 'd'),
          ('', null),
        ]);
        await subscription.cancel();
      },
    );
  });

  group('a listener may call back into the instance from inside an event', () {
    /// Three listeners of `onTokenChanged`, in this order: `0:`, one that runs [inside] at the first event that
    /// [at] accepts, `1:`.
    FirebaseAuth listening(
      _Rig rig,
      void Function(FirebaseAuth auth) inside, {
      required bool Function(AuthTokenChange change) at,
    }) {
      final FirebaseAuth auth = rig.create(name: '0:');
      bool ran = false;
      auth.onTokenChanged.listen((AuthTokenChange change) {
        if (!ran && at(change)) {
          ran = true;
          rig.log.add('inside');
          inside(auth);
        }
      });
      final _Watch second = _Watch(auth, rig.log, name: '1:');
      rig.watches.add(second);
      return auth;
    }

    bool any(AuthTokenChange change) => true;
    bool signedOut(AuthTokenChange change) => change.token.isEmpty;

    _stepTest('dispose() inside the event of a sign-in', () async {
      rig = _Rig();
      final FirebaseAuth auth = listening(
        rig,
        (FirebaseAuth auth) => unawaited(auth.dispose()),
        at: any,
      );
      rig.start();
      expect(
        await _res(rig.signIn(auth, 'b')),
        isA<FirebaseAuthDisposedError>(),
      );
      await _settle();
      // Each event reaches every listener before the next event: the queue, not a nested delivery.
      expect(rig.log.join(', '), "0:b, inside, 1:b, 0:'', 1:''");
      expect(rig.watches.map((_Watch w) => w.done), everyElement(isTrue));
      expect(auth.uid, isNull);
      expect(await rig.storage.storedUid, isNull);
    });

    _stepTest('dispose() inside the event of a restore', () async {
      rig = _Rig();
      rig.storage.inner.write(_key, await rig.sessionOf('a'));
      final FirebaseAuth auth = listening(
        rig,
        (FirebaseAuth auth) => unawaited(auth.dispose()),
        at: any,
      );
      rig.start();
      await _res(auth.restore());
      await _settle();
      expect(
        rig.log.join(', '),
        "read, 0:placeholder(a), inside, 1:placeholder(null), 0:'', 1:''",
      );
      expect(rig.watches.map((_Watch w) => w.done), everyElement(isTrue));
      expect(await rig.storage.storedUid, _uidOf('a'));
    });

    _stepTest('useAuthEmulator() inside the event of a restore: the restore it '
        'owes runs, after the events', () async {
      rig = _Rig();
      rig.storage.inner.write(_key, await rig.sessionOf('a'));
      final FirebaseAuth auth = listening(
        rig,
        (FirebaseAuth auth) => auth.useAuthEmulator('localhost:9099'),
        at: any,
      );
      rig.start();
      await auth.restore();
      await auth.authStateReady();
      await _settle();
      expect(
        rig.log.join(', '),
        "read, 0:placeholder(a), inside, 1:placeholder(null), 0:'', 1:'', read",
      );
      expect(auth.uid, isNull);
      expect(await rig.storage.storedUid, _uidOf('a'));
      // The instance works on: a sign-in at the emulator.
      await rig.signIn(auth, 'b');
      expect(auth.uid, _uidOf('b'));
      await rig.verify();
    });

    for (final bool restore in <bool>[false, true]) {
      final String event = restore ? 'a restore' : 'a sign-in';

      /// Starts the session whose event the listener acts in.
      Future<void> begin(_Rig rig, FirebaseAuth auth) async {
        if (restore) {
          await auth.restore();
        } else {
          await _res(rig.signIn(auth, 'a'));
        }
        await _settle();
      }

      Future<void> seed(_Rig rig) async {
        if (restore) {
          rig.storage.inner.write(_key, await rig.sessionOf('a'));
        }
      }

      final String first = restore ? 'placeholder(a)' : 'a';
      final String start = restore ? 'read, ' : '';
      final String written = restore ? '' : ', write a';

      _stepTest('signOut() inside the event of $event', () async {
        rig = _Rig();
        await seed(rig);
        final FirebaseAuth auth = listening(
          rig,
          (FirebaseAuth auth) => unawaited(_res(auth.signOut())),
          at: any,
        );
        rig.start();
        await begin(rig, auth);
        expect(
          rig.log.join(', '),
          "${start}0:$first, inside, 1:$first$written, 0:'', 1:'', delete",
        );
        expect(auth.uid, isNull);
        expect(await rig.storage.storedUid, isNull);
        await rig.verify();
      });

      _stepTest('updateCurrentUser() inside the event of $event', () async {
        rig = _Rig();
        await seed(rig);
        final FirebaseAuth other = rig.create(storage: InMemoryAuthStorage());
        await rig.signIn(other, 'c');
        final FirebaseAuth auth = listening(
          rig,
          (FirebaseAuth auth) =>
              unawaited(_res(auth.updateCurrentUser(other.currentUser))),
          at: any,
        );
        rig.start();
        await begin(rig, auth);
        expect(
          rig.log.join(', '),
          '${start}0:$first, inside, 1:$first$written, 0:c, 1:c, write c',
        );
        expect(auth.uid, _uidOf('c'));
        expect(await rig.storage.storedUid, _uidOf('c'));
        await rig.verify();
      });

      _stepTest('getAccessToken() inside the event of $event', () async {
        rig = _Rig();
        await seed(rig);
        String? got;
        final FirebaseAuth auth = listening(
          rig,
          (FirebaseAuth auth) => unawaited(
            auth
                .getAccessToken(forceRefresh: true)
                .then((result) => got = _sub(result.token)),
          ),
          at: any,
        );
        rig.start();
        await begin(rig, auth);
        expect(
          rig.log.join(', '),
          '${start}0:$first, inside, 1:$first$written, 0:a, 1:a',
        );
        expect(got, _uidOf('a'));
        expect(await rig.storage.storedUid, _uidOf('a'));
        await rig.verify();
      });
    }

    // The storage calls come in the order of the sessions, and a step whose session is no longer shown neither
    // writes nor deletes what a later step wrote.
    for (final bool gated in <bool>[false, true]) {
      final String storage = gated ? 'a held storage call' : 'sync storage';

      _stepTest('signOut() inside the sign-in event of B: the storage is empty '
          '($storage)', () async {
        rig = _Rig();
        final FirebaseAuth auth = listening(
          rig,
          (FirebaseAuth auth) => unawaited(_res(auth.signOut())),
          at: any,
        );
        rig.start();
        final _Gate? write = gated ? rig.storage.hold('write') : null;
        final Future<Object?> signedIn = _res(rig.signIn(auth, 'b'));
        if (write != null) {
          await write.entered.future;
          await _settle();
          expect(auth.uid, isNull, reason: 'the sign-out does not wait');
          write.release.complete();
        }
        await signedIn;
        await _settle();
        expect(
          rig.log.join(', '),
          "0:b, inside, 1:b, write b, 0:'', 1:'', delete",
        );
        expect(auth.uid, isNull);
        expect(await rig.storage.storedUid, isNull);
        expect(await rig.nextStart(), isNull);
        await rig.verify();
      });

      _stepTest('updateCurrentUser(C) inside the sign-out event: the storage '
          'holds C ($storage)', () async {
        rig = _Rig();
        final FirebaseAuth other = rig.create(storage: InMemoryAuthStorage());
        await rig.signIn(other, 'c');
        final FirebaseAuth auth = listening(
          rig,
          (FirebaseAuth auth) =>
              unawaited(_res(auth.updateCurrentUser(other.currentUser))),
          at: signedOut,
        );
        await rig.signIn(auth, 'a');
        rig.start();
        final _Gate? delete = gated ? rig.storage.hold('delete') : null;
        final Future<Object?> out = _res(auth.signOut());
        if (delete != null) {
          await delete.entered.future;
          await _settle();
          expect(auth.uid, _uidOf('c'), reason: 'C does not wait');
          delete.release.complete();
        }
        await out;
        await _settle();
        expect(
          rig.log.join(', '),
          "0:'', inside, 1:'', delete, 0:c, 1:c, write c",
        );
        expect(auth.uid, _uidOf('c'));
        expect(await rig.storage.storedUid, _uidOf('c'));
        expect(await rig.nextStart(), 'c');
        await rig.verify();
      });

      // The nearest the public calls come to "a sign-out that waits while a later step installs and writes D":
      // signOut() is asynchronous, so its change of the session is a step of its own.
      _stepTest(
        'signOut() inside the sign-in event of B and a sign-in of D inside '
        'the event of that sign-out: the storage holds D, and so does the '
        'memory ($storage)',
        () async {
          rig = _Rig();
          Future<Object?>? signedInD;
          final FirebaseAuth auth = listening(
            rig,
            (FirebaseAuth auth) => unawaited(_res(auth.signOut())),
            at: any,
          );
          auth.onTokenChanged.listen((AuthTokenChange change) {
            if (change.token.isEmpty) {
              signedInD ??= _res(rig.signIn(auth, 'd'));
            }
          });
          rig.start();
          final _Gate? write = gated ? rig.storage.hold('write') : null;
          final Future<Object?> signedInB = _res(rig.signIn(auth, 'b'));
          if (write != null) {
            await write.entered.future;
            await _settle();
            expect(auth.uid, _uidOf('d'), reason: 'D does not wait');
            expect(
              rig.log.join(', '),
              "0:b, inside, 1:b, write b, 0:'', 1:'', 0:d, 1:d",
            );
            write.release.complete();
          }
          await signedInB;
          await _settle();
          expect(await signedInD, isNull);
          expect(
            rig.log.where((String line) => !line.contains(':')).join(', '),
            'inside, write b, delete, write d',
          );
          expect(auth.uid, _uidOf('d'));
          expect(await rig.storage.storedUid, _uidOf('d'));
          expect(await rig.nextStart(), 'd');
          await rig.verify();
        },
      );
    }

    _stepTest(
      'dispose() in one listener and signOut() in the next listener of the '
      "same event: no error, '' once, the streams closed",
      () async {
        rig = _Rig();
        final FirebaseAuth auth = rig.create(name: '0:');
        Object? ofSignOut;
        bool ran = false;
        auth.onTokenChanged.listen((AuthTokenChange change) {
          if (!ran) {
            ran = true;
            unawaited(auth.dispose());
          }
        });
        bool ranSecond = false;
        auth.onTokenChanged.listen((AuthTokenChange change) {
          if (!ranSecond) {
            ranSecond = true;
            unawaited(
              auth.signOut().then<void>(
                (_) {},
                onError: (Object e) {
                  ofSignOut = e;
                },
              ),
            );
          }
        });
        final _Watch second = _Watch(auth, rig.log, name: '1:');
        rig.watches.add(second);
        final List<User?> users = <User?>[];
        bool usersDone = false;
        auth.authStateChanges().listen(
          users.add,
          onDone: () => usersDone = true,
        );
        await _settle();
        rig.start();
        expect(
          await _res(rig.signIn(auth, 'b')),
          isA<FirebaseAuthDisposedError>(),
        );
        await _settle();
        expect(rig.log.join(', '), "0:b, 1:b, 0:'', 1:''");
        expect(ofSignOut, isA<FirebaseAuthDisposedError>());
        expect(rig.watches.map((_Watch w) => w.done), everyElement(isTrue));
        expect(usersDone, isTrue);
        final int events = rig.log.length;
        await _res(auth.signOut());
        await _res(rig.signIn(auth, 'c'));
        await _settle();
        expect(rig.log, hasLength(events), reason: 'nothing after the close');
        expect(auth.uid, isNull);
      },
    );

    _stepTest(
      'a sign-in that returns from the network after dispose(): nothing '
      'shown, nothing announced, nothing stored',
      () async {
        rig = _Rig();
        final FirebaseAuth auth = rig.create();
        final Completer<void> network = Completer<void>();
        final Completer<void> asked = Completer<void>();
        rig.backend.on('accounts:signInWithPassword', (
          Map<String, Object?> body,
        ) async {
          asked.complete();
          await network.future;
          return jsonResponse(<String, Object?>{
            'email': 'b@x.com',
            'registered': true,
            ...rig.backend.tokensFor(_uidOf('b'), email: 'b@x.com'),
          });
        });
        rig.start();
        final Future<Object?> signedIn = _res(rig.signIn(auth, 'b'));
        await asked.future;
        await auth.dispose();
        network.complete();
        expect(await signedIn, isA<FirebaseAuthDisposedError>());
        await _settle();
        expect(rig.log, isEmpty);
        expect(auth.uid, isNull);
        expect(auth.currentUser, isNull);
        expect(await rig.storage.storedUid, isNull);
        expect(rig.watchOf(auth).done, isTrue);
      },
    );
  });

  // The accepted residual of the one queue, pinned so that a change of the order is noticed: a listener of
  // authStateChanges or idTokenChanges that runs after another listener changed the session in the same event.
  group('the order a second listener of a user event sees', () {
    for (final String stream in <String>[
      'authStateChanges',
      'idTokenChanges',
    ]) {
      for (final String action in <String>['signOut', 'dispose']) {
        _stepTest(
          '$action() from the first of two listeners of $stream',
          () async {
            rig = _Rig();
            final FirebaseAuth auth = rig.create();
            Stream<User?> events() => stream == 'authStateChanges'
                ? auth.authStateChanges()
                : auth.idTokenChanges();
            final List<String> seen = <String>[];
            auth.onTokenChanged.listen(
              (AuthTokenChange change) =>
                  seen.add(change.token.isEmpty ? "token ''" : 'token'),
            );
            events().listen((User? user) {
              if (user != null) {
                seen.add('first: ${_letter(user.uid)}');
                unawaited(
                  _res(action == 'signOut' ? auth.signOut() : auth.dispose()),
                );
              }
            });
            events().listen((User? user) {
              seen.add(
                'second: ${_letter(user?.uid)}, uid ${_letter(auth.uid)}',
              );
            });
            await _settle();
            seen.clear();
            await _res(rig.signIn(auth, 'b'));
            await _settle();
            expect(seen, _pinned['$action $stream']);
          },
        );
      }
    }
  });

  group('the guards', () {
    final String source = File('lib/src/firebase_auth.dart').readAsStringSync();

    /// The text of the method that starts with [signature], to its closing brace.
    String bodyOf(String signature) {
      final int start = source.indexOf(signature);
      expect(start, isNonNegative, reason: signature);
      expect(source.indexOf(signature, start + 1), -1, reason: signature);
      return source.substring(start, source.indexOf('\n  }\n', start));
    }

    test('the session and the disposal are assigned in one place each, in a '
        'step without an await', () {
      rig = _Rig();
      final String show = bodyOf('\n  bool _show(');
      final String close = bodyOf('\n  void _close(');
      expect(
        RegExp(r'(?<![\w.])_session\s*(\?\?)?=(?!=)').allMatches(source),
        hasLength(1),
      );
      expect(show, contains('_session = next;'));
      expect(
        RegExp(r'(?<![\w.])_disposed\s*(\?\?)?=(?!=)')
            .allMatches(source)
            .map((RegExpMatch m) => source.substring(m.start - 5, m.end + 6)),
        <String>['\n    _disposed = true;', 'bool _disposed = false'],
      );
      expect(close, contains('_disposed = true;'));
      for (final String body in <String>[show, close]) {
        expect(body, isNot(contains('await')));
        expect(body, isNot(contains('async')));
      }
      // The events are handed over there and nowhere else.
      expect(
        RegExp(r'_announce\(').allMatches(source),
        hasLength(RegExp(r'_announce\(').allMatches(show + close).length + 1),
      );
      expect(RegExp(r'_announce\(').allMatches(show + close), hasLength(2));
    });

    test('the storage is entered through the two calls that check', () {
      rig = _Rig();
      expect(
        RegExp(r'\.(read|write)\(\s*_storageKey').allMatches(source),
        hasLength(2),
      );
      expect(
        bodyOf('\n  FutureOr<String?> _readFrom('),
        allOf(contains("_storageEntry('read')"), contains('storage.read(')),
      );
      expect(
        bodyOf('\n  FutureOr<void> _writeTo('),
        allOf(contains('_storageEntry('), contains('storage.write(')),
      );
      // No other way to the storage of a session: every read and write of an AuthStorage in the file.
      expect(
        RegExp(r'[sS]torage\??\.(read|write)\(').allMatches(source),
        hasLength(2),
      );
    });

    test('the check at the storage entry runs in these tests', () {
      rig = _Rig();
      bool asserts = false;
      assert(() {
        asserts = true;
        return true;
      }(), 'never');
      expect(asserts, isTrue, reason: 'the tests run with asserts');
      expect(bodyOf('\n  bool _storageEntry('), contains('assert('));
    });
  });
}

/// What the listeners of the test of the pinned order see, by `action stream`.
const Map<String, List<String>> _pinned = <String, List<String>>{
  // signOut() changes nothing in the step of the call: the second listener sees B, then the token event of the
  // sign-out, then its own event.
  'signOut authStateChanges': <String>[
    'token',
    'first: b',
    'second: b, uid b',
    "token ''",
    'second: null, uid null',
  ],
  'signOut idTokenChanges': <String>[
    'token',
    'first: b',
    'second: b, uid b',
    "token ''",
    'second: null, uid null',
  ],
  // dispose() does: the second listener reads nobody, and the token event of that came before it.
  'dispose authStateChanges': <String>[
    'token',
    'first: b',
    "token ''",
    'second: b, uid null',
  ],
  'dispose idTokenChanges': <String>[
    'token',
    'first: b',
    "token ''",
    'second: b, uid null',
  ],
};

class _Broken extends Error {}

/// An instance with [who] signed in and stored; the log starts after it.
Future<FirebaseAuth> _signedIn(_Rig rig, String who) async {
  final FirebaseAuth auth = rig.create();
  await rig.signIn(auth, who);
  rig.start();
  return auth;
}
