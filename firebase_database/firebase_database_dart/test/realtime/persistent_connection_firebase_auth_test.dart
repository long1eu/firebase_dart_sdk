// Owner P. The real FirebaseAuth of firebase_auth_providers_dart behind the real
// ProviderTokenSource and PersistentConnection, against FakeRtdbServer: what the connection sends
// when the provider's user changes (design note "FirebaseAuth shows only what it has announced",
// decision D9). From the note's probe and its review's D4 probe.
//
// What these tests cover is the two sides together: FirebaseAuth announces a user in the step
// that shows it, before its storage is entered (a session without an ID token with
// `FirebaseAuth.tokenChangedPlaceholder`), and from that event on nothing leaves under the earlier
// user's credential. A sign-in whose storage write fails is announced before its error (the probe's R2): the
// connection authenticates as the user the app was told about, never as one it was not.
import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_database_dart/src/core/repo_info.dart';
import 'package:firebase_database_dart/src/realtime/auth_session.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../../../../firebase_auth/firebase_auth_providers_dart/test/fakes.dart'
    show pump;
import '../../../../firebase_auth/firebase_auth_providers_dart/test/harness.dart';
import '../util/persistent_connection_harness.dart';
import 'persistent_connection_custom_rig.dart';
import 'wire_of.dart';

const RepoInfo _secure = RepoInfo(
  host: 'test-ns.firebaseio.com',
  namespace: 'test-ns',
  secure: true,
);

/// What FirebaseAuth announces a signed-in session with that has no ID token yet.
const String _placeholder = FirebaseAuth.tokenChangedPlaceholder;

/// The token write of [GatedStorage] waits for [gate] while it is set, and throws while [failWrites] is set.
class GatedStorage extends AuthStorage {
  final Map<String, String> values = <String, String>{};
  Completer<void>? gate;
  bool failWrites = false;

  @override
  FutureOr<String?> read(String key) => values[key];

  @override
  Future<void> write(String key, String? value) async {
    await gate?.future;
    if (failWrites) {
      throw StateError('keyring locked');
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

CustomRig _rig(AuthTokenProvider provider) => CustomRig(
  repoInfo: _secure,
  tokens: ProviderTokenSource(
    auth: provider,
    forcedRefreshMinInterval: const Duration(seconds: 60),
    now: DateTime.now,
  ),
);

/// B, restored on a second instance of [backend], so that its session has
/// no ID token.
Future<User> _restoredB(FakeBackend backend) async {
  final InMemoryAuthStorage other = InMemoryAuthStorage();
  final FirebaseAuth first = backend.create(storage: other);
  await first.signInWithEmailAndPassword(email: 'b@example.com', password: 'x');
  await first.dispose();
  final FirebaseAuth second = backend.create(storage: other);
  addTearDown(second.dispose);
  await second.restore();
  return second.currentUser!;
}

void main() {
  group('updateCurrentUser with a restored user (a session without an ID '
      'token) while A is connected', () {
    late FakeBackend backend;
    late FirebaseAuth auth;
    late User userB;
    late String uidA;

    setUp(() async {
      backend = FakeBackend();
      auth = backend.create();
      addTearDown(auth.dispose);
      await auth.signInAnonymously();
      uidA = auth.uid!;
      userB = await _restoredB(backend);
      expect(userB.uid, isNot(uidA));
    });

    /// Connects [provider] as A, and makes B's first write in the event that announces B, after
    /// the connection's own listener.
    Future<CustomRig> connected(AuthTokenProvider provider) async {
      final CustomRig rig = _rig(provider);
      addTearDown(rig.connection.shutdown);
      await rig.start();
      await until(() => rig.sentAuthCredentials.length == 1);
      bool written = false;
      final StreamSubscription<AuthTokenChange> subscription = provider
          .onTokenChanged
          .listen((AuthTokenChange change) {
            if (!written && auth.uid == userB.uid) {
              written = true;
              rig.connection.put('/private/of-b', <String, Object?>{'v': 1});
            }
          });
      addTearDown(subscription.cancel);
      return rig;
    }

    test(
      'announced with the placeholder, never with an empty token: unauth, '
      'B\'s write in the event as nobody, a later write under B\'s token',
      () async {
        final CustomRig rig = await connected(auth);
        final List<String> tokens = <String>[];
        final StreamSubscription<AuthTokenChange> subscription = auth
            .onTokenChanged
            .listen((AuthTokenChange change) => tokens.add(change.token));
        addTearDown(subscription.cancel);

        await auth.updateCurrentUser(userB);
        await until(() => rig.sentAuthCredentials.length == 2);
        rig.connection.put('/private/of-b-2', <String, Object?>{'v': 1});
        await rig.settle();

        expect(auth.uid, userB.uid);
        expect(tokens.first, _placeholder);
        expect(tokens, isNot(contains('')));
        // Breaks if a write of B leaves while A's credential is still the one of the connection.
        expect(wireOf(rig.server), <String>[
          'c1: auth $uidA',
          'c1: unauth',
          'c1: put /private/of-b',
          'c1: auth ${userB.uid}',
          'c1: put /private/of-b-2',
        ]);
        expect(rig.logs.join('\n'), isNot(contains(_placeholder)));
      },
    );

    test('the token service answering: unauth, then B\'s token', () async {
      final CustomRig rig = await connected(auth);

      await auth.updateCurrentUser(userB);
      await until(() => rig.sentAuthCredentials.length == 2);
      await rig.settle();

      // Breaks if the connection keeps A's credential while it fetches B's token.
      expect(wireOf(rig.server), <String>[
        'c1: auth $uidA',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: auth ${userB.uid}',
      ]);
      expect(rig.logs.join('\n'), isNot(contains(_placeholder)));
    });

    test('the token service hanging and then failing: nobody until a fetch '
        'succeeds, never A', () async {
      final CustomRig rig = await connected(auth);
      final Completer<http.Response> hung = Completer<http.Response>();
      backend.on('token', (_) => hung.future);

      await auth.updateCurrentUser(userB);
      await pump();
      rig.connection.put('/private/of-b-2', <String, Object?>{'v': 1});
      await rig.settle();
      await rig.settle();

      const List<String> asNobody = <String>[
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: put /private/of-b-2',
      ];
      expect(auth.uid, userB.uid);
      expect(wireOf(rig.server), <String>['c1: auth $uidA', ...asNobody]);

      hung.completeError(http.ClientException('offline'));
      await until(
        () => rig.logs.any(
          (String line) =>
              line.contains('Failed to get the changed auth token'),
        ),
      );
      rig.connection.put('/private/of-b-3', <String, Object?>{'v': 1});
      await rig.settle();
      expect(wireOf(rig.server), <String>[
        'c1: auth $uidA',
        ...asNobody,
        'c1: put /private/of-b-3',
      ]);

      // The token service is back: the retry brings B's token without another event.
      backend.overrides.remove('token');
      await until(() => rig.sentAuthCredentials.length == 2);
      expect(wireOf(rig.server).last, 'c1: auth ${userB.uid}');
      expect(rig.delegate.callsOf('disconnect'), isEmpty);
    });
  });

  test('a sign-in of B overtaken during its storage write, the connection '
      'dropped meanwhile: B is announced when it is shown and A when it is '
      'shown again; from that event on nothing leaves under B\'s credential, '
      'and B never wrote under A\'s', () async {
    final FakeBackend backend = FakeBackend();
    final GatedStorage storage = GatedStorage();
    final FirebaseAuth auth = backend.create(storage: storage);
    addTearDown(auth.dispose);
    // Before the dispose: the lane of the storage key is shared by the process, and a write held there
    // would hold the tests that follow.
    addTearDown(() => storage.gate?.complete());
    await auth.signInAnonymously();
    final User userA = auth.currentUser!;
    final CustomRig rig = _rig(auth);
    addTearDown(rig.connection.shutdown);
    await rig.start();
    await until(() => rig.sentAuthCredentials.length == 1);
    // After the connection's listener: a write of the user each event announces, in that event.
    final List<String?> announced = <String?>[];
    final StreamSubscription<AuthTokenChange> subscription = auth.onTokenChanged
        .listen((AuthTokenChange change) {
          announced.add(auth.uid);
          rig.connection.put(
            auth.uid == userA.uid ? '/private/of-a-3' : '/private/of-b',
            <String, Object?>{'v': 1},
          );
        });
    addTearDown(subscription.cancel);

    // B is shown and announced before its write, which is held.
    storage.gate = Completer<void>();
    final Future<Object?> signInB = auth
        .signInWithEmailAndPassword(email: 'b@example.com', password: 'x')
        .then<Object?>((UserCredential c) => 'ok', onError: (Object e) => e);
    await pump();
    await pump();
    final String uidB = auth.uid!;
    expect(uidB, isNot(userA.uid));
    expect(announced, <String?>[uidB]);
    await rig.settle();
    rig.server.connector.last.serverClose(1006);
    await until(() => wireOf(rig.server).contains('c2: auth $uidB'));
    // A is put back, and announced in the same step.
    final Future<void> back = auth.updateCurrentUser(userA);
    await pump();
    await pump();
    expect(announced, <String?>[uidB, userA.uid]);
    expect(auth.uid, userA.uid);
    rig.connection.put('/private/of-a-2', <String, Object?>{'v': 1});
    await rig.settle();
    // Breaks if B's write leaves under A's credential, or a write of A under B's: each change
    // of user sends `unauth` first, and the write made in its event goes out as nobody.
    final List<String> wire = <String>[
      'c1: auth ${userA.uid}',
      'c1: unauth',
      'c1: put /private/of-b',
      'c1: auth $uidB',
      'c2: auth $uidB',
      'c2: unauth',
      'c2: put /private/of-a-3',
      'c2: auth ${userA.uid}',
      'c2: put /private/of-a-2',
    ];
    expect(wireOf(rig.server), wire);

    // The storage lets the writes through: nothing more is announced or sent.
    storage.gate!.complete();
    storage.gate = null;
    await back;
    await signInB;
    await rig.settle();
    expect(auth.uid, userA.uid);
    expect(announced, <String?>[uidB, userA.uid]);
    expect(wireOf(rig.server), wire);
  });

  group('a sign-in of B whose storage write fails (nobody signed in before)', () {
    late FakeBackend backend;
    late GatedStorage storage;
    late FirebaseAuth auth;
    late List<String?> announced;

    setUp(() {
      backend = FakeBackend();
      storage = GatedStorage();
      auth = backend.create(storage: storage);
      addTearDown(auth.dispose);
      announced = <String?>[];
      final StreamSubscription<AuthTokenChange> subscription = auth
          .onTokenChanged
          .listen((AuthTokenChange change) => announced.add(auth.uid));
      addTearDown(subscription.cancel);
    });

    Future<String> failedSignIn() async {
      storage.failWrites = true;
      await expectLater(
        auth.signInWithEmailAndPassword(email: 'b@example.com', password: 'x'),
        throwsNotSaved(isA<StateError>()),
      );
      storage.failWrites = false;
      return auth.uid!;
    }

    test('R2: the database connects after it: B was announced before the '
        'error, and the connection authenticates as B', () async {
      final String uidB = await failedSignIn();
      // Breaks if the event of B comes after the write: it would never come, and the connection would
      // authenticate as a user the app was not told about.
      expect(announced, <String?>[uidB]);

      final CustomRig rig = _rig(auth);
      addTearDown(rig.connection.shutdown);
      await rig.start();
      await until(() => rig.sentAuthCredentials.length == 1);
      rig.connection.put('/public/x', 1);
      await rig.settle();
      expect(wireOf(rig.server), <String>[
        'c1: auth $uidB',
        'c1: put /public/x',
      ]);
      expect(announced, <String?>[uidB]);
    });

    test('connected as nobody: the event of B, before the error, sends B\'s '
        'credential; a write after the error goes out as B', () async {
      final CustomRig rig = _rig(auth);
      addTearDown(rig.connection.shutdown);
      await rig.start();
      rig.connection.put('/public/x', 1);
      await until(() => wireOf(rig.server).contains('c1: put /public/x'));

      final String uidB = await failedSignIn();
      expect(announced, <String?>[uidB]);
      // Breaks if the event of B comes after the write: the connection would stay unauthenticated while the
      // provider shows B.
      await until(() => rig.sentAuthCredentials.length == 1);
      rig.connection.put('/private/of-b', 1);
      await rig.settle();
      expect(wireOf(rig.server), <String>[
        'c1: put /public/x',
        'c1: auth $uidB',
        'c1: put /private/of-b',
      ]);
    });
  });
}
