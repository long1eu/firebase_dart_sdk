// Owner P. A credential of another user goes at the change event (design note "FirebaseAuth
// shows only what it has announced", decision D9, with its review's points R3 and R6): the real
// ProviderTokenSource over a fake AuthTokenProvider with a uid, against FakeRtdbServer. What is
// asserted is the order on the wire: after an event for another user no `put` and no `listen`
// leaves under the earlier user's credential, with the token service answering, hanging and
// failing.
import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/src/core/repo_info.dart';
import 'package:firebase_database_dart/src/realtime/auth_session.dart';
import 'package:firebase_database_dart/src/realtime/connection_timings.dart';
import 'package:test/test.dart';

import '../util/persistent_connection_harness.dart';
import 'persistent_connection_custom_rig.dart';
import 'wire_of.dart';

/// What `FlutterFireAuthTokenProvider` emits for a sign-in, a user switch or a refresh.
const String _marker = 'flutterfire-bridge:token-changed';

const RepoInfo _secure = RepoInfo(
  host: 'test-ns.firebaseio.com',
  namespace: 'test-ns',
  secure: true,
);

/// A user-shaped JWT of [user] (claims `sub` and `iat`), sent as `auth`; [serial] tells a
/// refreshed token from the one before.
String _tokenOf(String user, [int serial = 1]) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'none'})}.'
      '${part(<String, Object?>{'sub': user, 'iat': serial})}.sig';
}

/// An auth provider with a user: [uid] and the token are those of the moment, the change events
/// are synchronous, and a fetch can be held or made to fail.
final class _UserAuth extends AuthTokenProvider {
  /// Signed in as [tokenUser] (null: nobody), showing it as [uid] unless [namesNoUser].
  _UserAuth(this.tokenUser, {this.namesNoUser = false});

  /// The user whose token is handed out; null when nobody is signed in.
  String? tokenUser;

  /// A provider with tokens and no uid (a service account, a mock user token).
  bool namesNoUser;

  /// Tells a refreshed token from the one before.
  int serial = 1;

  /// While set and not completed, a fetch that starts now waits for it.
  Completer<void>? gate;

  /// When set, a fetch fails with it (read when the fetch is let through).
  Object? error;

  /// Called in every fetch, after [gate] and before the fetch returns.
  void Function()? duringFetch;

  /// The user of every fetch, read when the fetch started.
  final List<String?> calls = <String?>[];

  final StreamController<AuthTokenChange> _changes =
      StreamController<AuthTokenChange>.broadcast(sync: true);

  /// Another user (or nobody) with its event: [event], or an empty token for a sign-out.
  void switchTo(String? user, {String event = _marker}) {
    tokenUser = user;
    serial = 1;
    _changes.add(AuthTokenChange(user == null ? '' : event));
  }

  /// A new token for the same user, with its event.
  void refresh() {
    serial++;
    _changes.add(const AuthTokenChange(_marker));
  }

  /// Another user without an event: what a provider shows between a change of its session and
  /// the announcement of it.
  void becomeSilently(String? user) {
    tokenUser = user;
    serial = 1;
  }

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    // The user of the moment the fetch starts, as a request in flight: a change after this point
    // does not change what the fetch returns.
    final String? user = tokenUser;
    final int at = serial;
    calls.add(user);
    await gate?.future;
    duringFetch?.call();
    final Object? failure = error;
    if (failure != null) {
      return Future<Never>.error(failure);
    }
    if (user == null) {
      throw const FirebaseNoSignedInUserException('No user.');
    }
    return IdTokenResult(_tokenOf(user, at));
  }

  @override
  String? get uid => namesNoUser ? null : tokenUser;

  @override
  Stream<AuthTokenChange> get onTokenChanged => _changes.stream;
}

CustomRig _rig(
  _UserAuth auth, {
  ConnectionTimings? timings,
  Duration helloDelay = Duration.zero,
}) => CustomRig(
  repoInfo: _secure,
  timings: timings,
  helloDelay: helloDelay,
  tokens: ProviderTokenSource(
    auth: auth,
    forcedRefreshMinInterval: const Duration(seconds: 60),
    now: DateTime.now,
  ),
);

/// A rig connected as A, with its `auth` on the wire.
Future<(_UserAuth, CustomRig)> _connectedAsA({
  ConnectionTimings? timings,
}) async {
  final _UserAuth auth = _UserAuth('A');
  final CustomRig rig = _rig(auth, timings: timings);
  await rig.start();
  await until(() => rig.sentAuthCredentials.length == 1);
  return (auth, rig);
}

void _put(CustomRig rig, String path) =>
    rig.connection.put(path, <String, Object?>{'v': 1});

void _listen(CustomRig rig, String path) => rig.connection.listen(
  defaultListen(path),
  hashProvider: CountingHash(''),
  onComplete: (String status, Object? data) {},
);

List<String> _changedTokenFailures(CustomRig rig) => <String>[
  for (final String line in rig.logs)
    if (line.contains('Failed to get the changed auth token')) line,
];

void main() {
  group('an event for another user, on a live connection', () {
    for (final (String name, String Function() event)
        in <(String, String Function())>[
          ('a marker', () => _marker),
          ('the token of the new user', () => _tokenOf('B')),
        ]) {
      test('sends unauth inside the event, then the fetched token '
          '(the event holds $name)', () async {
        final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

        auth.switchTo('B', event: event());
        // The same synchronous run as the event.
        _put(rig, '/private/of-b');
        _listen(rig, '/private/listened-by-b');
        await until(() => rig.sentAuthCredentials.length == 2);
        await rig.settle();

        // Breaks if _onAuthTokenChanged fetches without dropping the credential of the other
        // user first: the put and the listen then follow `auth A` directly.
        expect(wireOf(rig.server), <String>[
          'c1: auth A',
          'c1: unauth',
          'c1: put /private/of-b',
          'c1: listen /private/listened-by-b',
          'c1: auth B',
        ]);
        expect(rig.delegate.callsOf('disconnect'), isEmpty);
        await rig.connection.shutdown();
      });
    }

    test('a write already sent as the earlier user stays in front of the '
        'unauth', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      _put(rig, '/private/of-a');
      auth.switchTo('B');
      _put(rig, '/private/of-b');
      await until(() => rig.sentAuthCredentials.length == 2);
      await rig.settle();

      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c1: put /private/of-a',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: auth B',
      ]);
      await rig.connection.shutdown();
    });

    test('with the token service hanging the connection is nobody\'s until '
        'the token comes', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.gate = Completer<void>();
      auth.switchTo('B');
      _put(rig, '/private/of-b');
      _listen(rig, '/private/listened-by-b');
      await rig.settle();
      await rig.settle();
      _put(rig, '/private/of-b-2');
      await rig.settle();

      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: listen /private/listened-by-b',
        'c1: put /private/of-b-2',
      ]);

      auth.gate!.complete();
      await until(() => rig.sentAuthCredentials.length == 2);
      expect(wireOf(rig.server).last, 'c1: auth B');
      await rig.connection.shutdown();
    });

    test('with the token service failing the connection stays nobody\'s, one '
        'warning is logged by type only, and the fetch is tried again until '
        'it succeeds', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();
      final String secret = _tokenOf('B');

      auth.error = StateError('the provider says $secret');
      auth.switchTo('B');
      _put(rig, '/private/of-b');
      _listen(rig, '/private/listened-by-b');
      // Breaks if a failed fetch after a change event is not tried again.
      await until(() => auth.calls.length >= 5);

      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: listen /private/listened-by-b',
      ]);
      // Breaks if every failure of the run is logged at warning.
      expect(
        _changedTokenFailures(
          rig,
        ).where((String line) => line.startsWith('warning: ')),
        hasLength(1),
      );
      expect(_changedTokenFailures(rig).length, greaterThan(1));
      expect(rig.logs.join('\n'), isNot(contains(secret)));
      expect(rig.logs.join('\n'), isNot(contains('the provider says')));

      // No new event: the token arrives by the retry alone.
      auth.error = null;
      await until(() => rig.sentAuthCredentials.length == 2);
      await rig.settle();
      expect(wireOf(rig.server).last, 'c1: auth B');
      expect(rig.sentAuthCredentials.last, secret);

      // The retry ends with the success.
      final int fetches = auth.calls.length;
      await rig.settle();
      await rig.settle();
      expect(auth.calls, hasLength(fetches));
      expect(rig.delegate.callsOf('disconnect'), isEmpty);
      await rig.connection.shutdown();
    });

    test('a sign-out ends the retries of a failing fetch', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.error = StateError('down');
      auth.switchTo('B');
      await until(() => auth.calls.length >= 3);
      auth.switchTo(null);
      // Counted at the sign-out: a retry that still runs once after it is one fetch too many.
      final int fetches = auth.calls.length;
      auth.error = null;
      await rig.settle();
      await rig.settle();
      await rig.settle();

      // Breaks if the event leaves the retry timer running and the retry does not compare its
      // version with the latest event.
      expect(auth.calls, hasLength(fetches));
      expect(rig.sentAuthCredentials, <Object?>[_tokenOf('A')]);
      await rig.connection.shutdown();
    });

    test('a shutdown ends the retries of a failing fetch', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.error = StateError('down');
      auth.switchTo('B');
      await until(() => auth.calls.length >= 3);
      final Future<void> closed = rig.connection.shutdown();
      // Counted at the shutdown: a retry that still runs once after it is one fetch too many.
      final int fetches = auth.calls.length;
      await closed;
      await rig.settle();
      await rig.settle();
      await rig.settle();

      // Breaks if the shutdown leaves the retry timer running and the retry does not look at it.
      expect(auth.calls, hasLength(fetches));
    });

    test('without a connection the failing fetch is not tried again: the next '
        'attempt fetches the token itself', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.error = StateError('down');
      auth.switchTo('B');
      await until(() => auth.calls.length >= 3);
      rig.connection.interrupt('test');
      await rig.settle();
      final int fetches = auth.calls.length;
      await rig.settle();
      await rig.settle();
      // Breaks if the retry runs while nothing is connected or connecting.
      expect(auth.calls, hasLength(fetches));

      auth.error = null;
      rig.connection.resume('test');
      await until(() => rig.connects == 2);
      await rig.settle();
      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c1: unauth',
        'c2: auth B',
      ]);
      await rig.connection.shutdown();
    });

    test(
      'A to B to A with both fetches held: B\'s token is never sent',
      () async {
        final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

        final Completer<void> first = Completer<void>();
        auth.gate = first;
        auth.switchTo('B');
        final Completer<void> second = Completer<void>();
        auth.gate = second;
        auth.switchTo('A');
        _put(rig, '/private/of-a');
        await until(() => auth.calls.length == 3);
        first.complete();
        await rig.settle();
        second.complete();
        await until(() => rig.sentAuthCredentials.length == 2);
        await rig.settle();

        expect(auth.calls, <String?>['A', 'B', 'A']);
        // One unauth: at the second event no credential is held.
        expect(wireOf(rig.server), <String>[
          'c1: auth A',
          'c1: unauth',
          'c1: put /private/of-a',
          'c1: auth A',
        ]);
        await rig.connection.shutdown();
      },
    );

    test(
      'a refresh of the same user keeps the credential during the fetch',
      () async {
        final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

        auth.gate = Completer<void>();
        auth.refresh();
        _put(rig, '/private/of-a');
        await rig.settle();
        expect(wireOf(rig.server), <String>[
          'c1: auth A',
          'c1: put /private/of-a',
        ]);

        auth.gate!.complete();
        await until(() => rig.sentAuthCredentials.length == 2);
        await rig.settle();
        // Breaks if every non-empty event drops the credential.
        expect(rig.server.seen(RealtimeProtocol.unauth), isEmpty);
        expect(rig.sentAuthCredentials, <Object?>[
          _tokenOf('A'),
          _tokenOf('A', 2),
        ]);
        await rig.connection.shutdown();
      },
    );

    test('a refresh of the same user that fails keeps the credential and is '
        'tried again', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.error = StateError('down');
      auth.refresh();
      await until(() => auth.calls.length >= 3);
      expect(wireOf(rig.server), <String>['c1: auth A']);

      auth.error = null;
      await until(() => rig.sentAuthCredentials.length == 2);
      expect(rig.server.seen(RealtimeProtocol.unauth), isEmpty);
      expect(rig.sentAuthCredentials.last, _tokenOf('A', 2));
      await rig.connection.shutdown();
    });
  });

  group('a provider that names no user (a null uid)', () {
    test('never differs from itself: a change event only fetches', () async {
      final _UserAuth auth = _UserAuth('service', namesNoUser: true);
      final CustomRig rig = _rig(auth);
      await rig.start();
      await until(() => rig.sentAuthCredentials.length == 1);

      auth.refresh();
      await until(() => rig.sentAuthCredentials.length == 2);
      auth.switchTo('other-service');
      await until(() => rig.sentAuthCredentials.length == 3);
      await rig.settle();

      // Breaks if a credential without a uid is treated as another user's.
      expect(wireOf(rig.server), <String>[
        'c1: auth service',
        'c1: auth service',
        'c1: auth other-service',
      ]);
      await rig.connection.shutdown();
    });

    test(
      'a credential without a uid goes when the provider shows a user',
      () async {
        final _UserAuth auth = _UserAuth('service', namesNoUser: true);
        final CustomRig rig = _rig(auth);
        await rig.start();
        await until(() => rig.sentAuthCredentials.length == 1);

        auth
          ..namesNoUser = false
          ..gate = Completer<void>()
          ..switchTo('B');
        _put(rig, '/private/of-b');
        await rig.settle();

        // Breaks if null against a uid does not count as another user.
        expect(wireOf(rig.server), <String>[
          'c1: auth service',
          'c1: unauth',
          'c1: put /private/of-b',
        ]);
        auth.gate!.complete();
        await until(() => rig.sentAuthCredentials.length == 2);
        await rig.connection.shutdown();
      },
    );

    test(
      'a credential of a user goes when the provider shows no uid',
      () async {
        final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

        auth
          ..namesNoUser = true
          ..gate = Completer<void>()
          ..switchTo('service');
        _put(rig, '/x');
        await rig.settle();

        expect(wireOf(rig.server), <String>[
          'c1: auth A',
          'c1: unauth',
          'c1: put /x',
        ]);
        auth.gate!.complete();
        await until(() => rig.sentAuthCredentials.length == 2);
        await rig.connection.shutdown();
      },
    );
  });

  group('an event for another user while a reconnect is in flight', () {
    test('the token stored from the earlier connection is not sent on the new '
        'one, with the fetch for the event hanging', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      // The fetch of the next attempt is held: it started as A.
      final Completer<void> ofAttempt = Completer<void>();
      auth.gate = ofAttempt;
      rig.server.connector.last.serverClose(1006);
      await until(() => auth.calls.length == 2);
      // The event, and its own fetch, held longer.
      final Completer<void> ofEvent = Completer<void>();
      auth.gate = ofEvent;
      auth.switchTo('B');
      _put(rig, '/private/of-b');
      ofAttempt.complete();
      await until(() => rig.connects == 2);
      await rig.settle();

      // Breaks if the event leaves A's token stored: onConnected sends it on c2, and B's put
      // follows it.
      expect(auth.calls, <String?>['A', 'A', 'B']);
      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c2: put /private/of-b',
      ]);

      ofEvent.complete();
      await until(() => rig.sentAuthCredentials.length == 2);
      expect(wireOf(rig.server).last, 'c2: auth B');
      await rig.connection.shutdown();
    });

    test('the same with the fetch for the event failing: nobody, then the '
        'retried token', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      final Completer<void> ofAttempt = Completer<void>();
      auth.gate = ofAttempt;
      rig.server.connector.last.serverClose(1006);
      await until(() => auth.calls.length == 2);
      final Completer<void> ofEvent = Completer<void>();
      auth.gate = ofEvent;
      auth.switchTo('B');
      _put(rig, '/private/of-b');
      // The attempt's fetch answers with A's token; the event's fetch fails.
      ofAttempt.complete();
      await until(() => rig.connects == 2);
      auth
        ..gate = null
        ..error = StateError('down');
      ofEvent.complete();
      await until(() => _changedTokenFailures(rig).length >= 2);

      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c2: put /private/of-b',
      ]);

      auth.error = null;
      await until(() => rig.sentAuthCredentials.length == 2);
      expect(wireOf(rig.server).last, 'c2: auth B');
      await rig.connection.shutdown();
    });

    test('the token fetched before the event is dropped when the event comes '
        'first and the new token second', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.gate = Completer<void>();
      rig.server.connector.last.serverClose(1006);
      await until(() => auth.calls.length == 2);
      auth.switchTo('B');
      auth.gate!.complete();
      await until(() => rig.connects == 2);
      await rig.settle();

      expect(wireOf(rig.server), <String>['c1: auth A', 'c2: auth B']);
      await rig.connection.shutdown();
    });
  });

  group('the uid changes during a fetch and no event says so', () {
    test('before the first connection: the fetched token is not used and the '
        'attempt starts over', () async {
      final _UserAuth auth = _UserAuth('A')..gate = Completer<void>();
      final CustomRig rig = _rig(auth);
      rig.connection.initialize();
      await until(() => auth.calls.length == 1);

      auth.becomeSilently('B');
      auth.gate!.complete();
      await until(() => rig.connects == 1);
      await rig.settle();

      // Breaks if _establish applies a token whose fetch started under another uid.
      expect(auth.calls, <String?>['A', 'B']);
      expect(wireOf(rig.server), <String>['c1: auth B']);
      await rig.connection.shutdown();
    });

    test('during a reconnect: neither the fetched token nor the stored one is '
        'sent on the new connection', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.gate = Completer<void>();
      rig.server.connector.last.serverClose(1006);
      await until(() => auth.calls.length == 2);
      auth.becomeSilently('B');
      auth.gate!.complete();
      await until(() => rig.connects == 2);
      await rig.settle();

      expect(auth.calls, <String?>['A', 'A', 'B']);
      expect(wireOf(rig.server), <String>['c1: auth A', 'c2: auth B']);
      await rig.connection.shutdown();
    });

    test('during the fetch after a refresh event: the token is not used, the '
        'credential of the earlier user goes, and the token is fetched '
        'again', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

      auth.gate = Completer<void>();
      auth.refresh();
      await until(() => auth.calls.length == 2);
      auth.becomeSilently('B');
      auth.gate!.complete();
      await until(() => rig.sentAuthCredentials.length == 2);
      await rig.settle();

      // Breaks if _fetchChangedAuthToken applies a token whose fetch started under another uid
      // (a second `auth A`), or keeps A's credential while it fetches again (no unauth).
      expect(auth.calls, <String?>['A', 'A', 'B']);
      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c1: unauth',
        'c1: auth B',
      ]);
      await rig.connection.shutdown();
    });
  });

  test('after a revoke and its reconnect the new credential has its uid: an '
      'event for another user drops it', () async {
    final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

    rig.server.pushAuthRevoked('expired_token', 'Auth token is expired.');
    await until(() => rig.connects == 2);
    await until(() => rig.sentAuthCredentials.length == 2);
    auth
      ..gate = Completer<void>()
      ..switchTo('B');
    _put(rig, '/private/of-b');
    await rig.settle();

    expect(wireOf(rig.server), <String>[
      'c1: auth A',
      'c2: auth A',
      'c2: unauth',
      'c2: put /private/of-b',
    ]);
    auth.gate!.complete();
    await until(() => rig.sentAuthCredentials.length == 3);
    await rig.connection.shutdown();
  });

  group('the provider shows another user when a request is sent, and no event '
      'has reached the connection', () {
    test('a token listener registered before the connection\'s writes inside '
        'the event: the unauth goes first', () async {
      final _UserAuth auth = _UserAuth('A');
      late CustomRig rig;
      // The application listens before its first database operation, so the provider calls it
      // before the connection.
      final StreamSubscription<AuthTokenChange> first = auth.onTokenChanged
          .listen((AuthTokenChange change) {
            if (auth.uid == 'B') {
              _put(rig, '/private/of-b');
            }
          });
      addTearDown(first.cancel);
      rig = _rig(auth);
      await rig.start();
      await until(() => rig.sentAuthCredentials.length == 1);

      auth.switchTo('B');
      await until(() => rig.sentAuthCredentials.length == 2);
      await rig.settle();

      // Breaks if the uid is compared in the connection's listener only: the put then leaves
      // under A's credential, in front of the unauth.
      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: auth B',
      ]);
      // One fetch for B: the event that follows the write starts a second one, and the first
      // result is dropped by its version.
      expect(auth.calls.sublist(1), everyElement('B'));
      await rig.connection.shutdown();
    });

    for (final (String name, void Function(CustomRig rig) request, String line)
        in <(String, void Function(CustomRig), String)>[
          (
            'a write',
            (CustomRig rig) => _put(rig, '/private/of-b'),
            'c1: put /private/of-b',
          ),
          (
            'a listen',
            (CustomRig rig) => _listen(rig, '/private/of-b'),
            'c1: listen /private/of-b',
          ),
        ]) {
      test('the user changed without an event: $name leaves after an unauth, '
          'and the token of the new user follows', () async {
        final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

        auth.becomeSilently('B');
        request(rig);
        await until(() => rig.sentAuthCredentials.length == 2);
        await rig.settle();

        // Breaks if nothing compares the uid when a request leaves.
        expect(wireOf(rig.server), <String>[
          'c1: auth A',
          'c1: unauth',
          line,
          'c1: auth B',
        ]);
        expect(auth.calls, <String?>['A', 'B']);
        await rig.connection.shutdown();
      });
    }

    test(
      'the same user: a request sends no unauth and fetches nothing',
      () async {
        final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

        _put(rig, '/private/of-a');
        _listen(rig, '/private/of-a');
        await rig.settle();

        expect(wireOf(rig.server), <String>[
          'c1: auth A',
          'c1: put /private/of-a',
          'c1: listen /private/of-a',
        ]);
        expect(auth.calls, <String?>['A']);
        await rig.connection.shutdown();
      },
    );

    test('a provider that names no user: a request never drops the '
        'credential', () async {
      final _UserAuth auth = _UserAuth('A', namesNoUser: true);
      final CustomRig rig = _rig(auth);
      await rig.start();
      await until(() => rig.sentAuthCredentials.length == 1);

      auth.becomeSilently('B');
      _put(rig, '/x');
      await rig.settle();

      expect(wireOf(rig.server), <String>['c1: auth A', 'c1: put /x']);
      expect(auth.calls, <String?>['A']);
      await rig.connection.shutdown();
    });

    test('the user changed between the fetch of a connection attempt and the '
        'hello: the fetched token is not sent on the new connection', () async {
      final _UserAuth auth = _UserAuth('A');
      final CustomRig rig = _rig(
        auth,
        helloDelay: const Duration(milliseconds: 40),
      );
      _listen(rig, '/private/of-b');
      rig.connection.initialize();
      // The socket is open, the token of A is fetched, the hello has not come.
      await until(() => rig.server.connections == 1);
      expect(auth.calls, <String?>['A']);

      auth.becomeSilently('B');
      await until(() => rig.sentAuthCredentials.isNotEmpty);
      await rig.settle();

      // Breaks if the state is replayed without a look at the uid: `auth A`, then the listen.
      final List<String> wire = wireOf(rig.server);
      expect(wire, isNot(contains('c1: auth A')));
      expect(wire.last, 'c1: auth B');
      expect(wire, contains('c1: listen /private/of-b'));
      await rig.connection.shutdown();
    });
  });

  group('a provider whose uid changes in every fetch, answering from memory', () {
    // The delay between two tries, long against the time a fetch takes.
    const Duration backoff = Duration(milliseconds: 40);
    ConnectionTimings slow() =>
        shrunkTimings(reconnectMin: backoff, reconnectMax: backoff);

    // More fetches than the backoff allows in the time these tests take, by far.
    const int tooMany = 50;

    /// Changes the uid in every fetch of [auth]. Past [tooMany] fetches a fetch fails instead, so
    /// a client that repeats without a delay ends on its failure path and the test fails on the
    /// count, where it would otherwise spin until the suite times out.
    void flap(_UserAuth auth) {
      int n = 0;
      auth.duringFetch = () {
        if (auth.calls.length > tooMany) {
          throw StateError('too many fetches');
        }
        auth.becomeSilently('U${n++}');
      };
    }

    List<String> warnings(CustomRig rig) => <String>[
      for (final String line in rig.logs)
        if (line.startsWith('warning:') && line.contains('fetches in a row'))
          line,
    ];

    test('after an event: one fetch is repeated at once, the next ones wait; '
        'the token comes when the uid holds still', () async {
      final (_UserAuth auth, CustomRig rig) = await _connectedAsA(
        timings: slow(),
      );
      flap(auth);
      final Stopwatch watch = Stopwatch()..start();

      auth.refresh();
      // The fetch of the event, its repeat at once, and two more that each waited.
      await until(
        () => auth.calls.length >= 5,
        timeout: const Duration(seconds: 20),
      );
      final int fetches = auth.calls.length;
      final Duration elapsed = watch.elapsed;
      auth.duringFetch = null;

      // Breaks if every mismatch fetches again at once: the count then passes the bound before
      // the first timer runs.
      expect(fetches, lessThan(tooMany));
      expect(elapsed, greaterThanOrEqualTo(backoff));
      expect(warnings(rig), hasLength(1));
      expect(wireOf(rig.server).take(2), <String>['c1: auth A', 'c1: unauth']);

      await until(
        () => rig.sentAuthCredentials.length == 2,
        timeout: const Duration(seconds: 20),
      );
      expect(wireOf(rig.server), <String>[
        'c1: auth A',
        'c1: unauth',
        'c1: auth ${auth.tokenUser}',
      ]);
      await rig.connection.shutdown();
    });

    test(
      'before the first connection: one attempt is repeated at once, the '
      'next ones wait; the client connects when the uid holds still',
      () async {
        final _UserAuth auth = _UserAuth('A');
        flap(auth);
        final CustomRig rig = _rig(auth, timings: slow());
        final Stopwatch watch = Stopwatch()..start();

        rig.connection.initialize();
        await until(
          () => auth.calls.length >= 4,
          timeout: const Duration(seconds: 20),
        );
        final int fetches = auth.calls.length;
        final Duration elapsed = watch.elapsed;
        final int connections = rig.server.connections;
        auth.duringFetch = null;

        expect(fetches, lessThan(tooMany));
        expect(elapsed, greaterThanOrEqualTo(backoff));
        expect(connections, 0);
        expect(warnings(rig), hasLength(1));

        await until(
          () => rig.sentAuthCredentials.length == 1,
          timeout: const Duration(seconds: 20),
        );
        expect(wireOf(rig.server), <String>['c1: auth ${auth.tokenUser}']);
        await rig.connection.shutdown();
      },
    );
  });

  test('one change of the uid during a fetch is answered at once, every time: '
      'a fetch that ends well ends the run', () async {
    // A delay no wait of this test outlasts: a mismatch that waits for the backoff fails it.
    final ConnectionTimings timings = shrunkTimings(
      reconnectMin: const Duration(seconds: 5),
      reconnectMax: const Duration(seconds: 5),
    );
    final _UserAuth auth = _UserAuth('A')..gate = Completer<void>();
    final CustomRig rig = _rig(auth, timings: timings);

    // During the fetch of the first connection attempt.
    rig.connection.initialize();
    await until(() => auth.calls.length == 1);
    auth.becomeSilently('B');
    auth.gate!.complete();
    await until(() => rig.sentAuthCredentials.length == 1);

    // Twice during the fetch after a refresh event.
    for (final (int sent, String next) in <(int, String)>[(2, 'C'), (3, 'D')]) {
      final int fetches = auth.calls.length;
      auth.gate = Completer<void>();
      auth.refresh();
      await until(() => auth.calls.length == fetches + 1);
      auth.becomeSilently(next);
      auth.gate!.complete();
      await until(() => rig.sentAuthCredentials.length == sent);
    }

    // Breaks if the first mismatch of a run waits for the backoff, or if a fetch that ends well
    // does not end the run (on either path): a wait above then runs out, and the log says so.
    expect(
      rig.logs,
      everyElement(
        isNot(
          anyOf(
            contains('fetches in a row'),
            contains('trying again after a delay'),
          ),
        ),
      ),
    );
    expect(wireOf(rig.server), <String>[
      'c1: auth B',
      'c1: unauth',
      'c1: auth C',
      'c1: unauth',
      'c1: auth D',
    ]);
    await rig.connection.shutdown();
  });

  test('a fetch after an event that never returns is given up after the '
      'connect timeout and tried again; its late answer is not used', () async {
    // Long enough that a stall does not time out the hello of the first connection, which the
    // same timing bounds.
    final (_UserAuth auth, CustomRig rig) = await _connectedAsA(
      timings: shrunkTimings(connectTimeout: const Duration(milliseconds: 250)),
    );
    final Completer<void> never = Completer<void>();
    auth.gate = never;

    auth.switchTo('B');
    // The fetch of the event and at least one more, each given up after the timeout.
    await until(
      () => auth.calls.length >= 3,
      timeout: const Duration(seconds: 20),
    );
    expect(
      rig.logs,
      contains(
        'warning: Failed to get the changed auth token: TimeoutException; '
        'trying again',
      ),
    );
    expect(wireOf(rig.server), <String>['c1: auth A', 'c1: unauth']);

    // The provider answers again: the next try brings the token.
    auth.gate = null;
    await until(
      () => rig.sentAuthCredentials.length == 2,
      timeout: const Duration(seconds: 20),
    );
    expect(wireOf(rig.server).last, 'c1: auth B');

    // The fetches given up answer now: nothing more is sent.
    auth.serial = 7;
    never.complete();
    await rig.settle();
    await rig.settle();
    expect(rig.sentAuthCredentials, <Object?>[_tokenOf('A'), _tokenOf('B')]);
    await rig.connection.shutdown();
  });

  test('a request for another user while a fetch for an event is in flight: '
      'the earlier fetch is dropped, and the token is sent once', () async {
    final (_UserAuth auth, CustomRig rig) = await _connectedAsA();

    auth.gate = Completer<void>();
    auth.refresh();
    await until(() => auth.calls.length == 2);
    auth.becomeSilently('B');
    _put(rig, '/private/of-b');
    await until(() => auth.calls.length == 3);
    auth.gate!.complete();
    await until(() => rig.sentAuthCredentials.length == 2);
    await rig.settle();
    await rig.settle();

    // Breaks if the check at a send starts its fetch without a new version: the fetch of the
    // event then ends under another uid, fetches again, and the token of B is sent twice.
    expect(auth.calls, <String?>['A', 'A', 'B']);
    expect(wireOf(rig.server), <String>[
      'c1: auth A',
      'c1: unauth',
      'c1: put /private/of-b',
      'c1: auth B',
    ]);
    await rig.connection.shutdown();
  });

  test('the credential fetched for an event has its uid: a refresh after a '
      'switch of users keeps it during the fetch', () async {
    final (_UserAuth auth, CustomRig rig) = await _connectedAsA();
    auth.switchTo('B');
    await until(() => rig.sentAuthCredentials.length == 2);

    auth.gate = Completer<void>();
    auth.refresh();
    _put(rig, '/private/of-b');
    await rig.settle();

    // Breaks if the token of an event is stored without its uid: every later event then counts
    // as one for another user and sends an unauth.
    expect(wireOf(rig.server), <String>[
      'c1: auth A',
      'c1: unauth',
      'c1: auth B',
      'c1: put /private/of-b',
    ]);

    auth.gate!.complete();
    await until(() => rig.sentAuthCredentials.length == 3);
    expect(rig.sentAuthCredentials.last, _tokenOf('B', 2));
    await rig.connection.shutdown();
  });

  test('the retry of a failed fetch waits for the backoff', () async {
    final (_UserAuth auth, CustomRig rig) = await _connectedAsA(
      timings: shrunkTimings(
        reconnectMin: const Duration(milliseconds: 150),
        reconnectMax: const Duration(milliseconds: 150),
      ),
    );
    auth.error = StateError('down');
    final Stopwatch watch = Stopwatch()..start();

    auth.switchTo('B');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // Breaks if the retry is scheduled without a delay.
    expect(auth.calls, <String?>['A', 'B']);

    await until(() => auth.calls.length == 3);
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(140));
    await rig.connection.shutdown();
  });
}
