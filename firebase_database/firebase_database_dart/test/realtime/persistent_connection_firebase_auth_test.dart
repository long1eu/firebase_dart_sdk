// Owner P. The real FirebaseAuth of firebase_auth_providers_dart behind the real
// ProviderTokenSource and PersistentConnection, against FakeRtdbServer: what the connection sends
// when the provider's user changes (design note "FirebaseAuth shows only what it has announced",
// decision D9). From the note's probe and its review's D4 probe.
//
// What these tests cover is the connection's side: from the event of a change of user on, and
// from the moment the provider shows another uid than the one of the credential held, nothing
// leaves under the earlier user's credential. A user that the provider shows and that it should
// not show (a sign-in during its storage write, a sign-in whose write failed, a sign-out during
// its delete: R2, R3 and the first half of R1 of the probe) is the provider's defect; the
// connection cannot tell, and those assertions come with the change of FirebaseAuth.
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

/// A value no provider sends as a token: not empty and not shaped like a JWT.
const String _placeholder = 'firebase-auth:token-changed';

/// [auth] as it will announce a signed-in session that has no ID token yet: with a placeholder,
/// where it emits an empty token today (decision D4 of the note). Everything else is [auth]'s.
final class _PlaceholderEvents extends AuthTokenProvider {
  _PlaceholderEvents(this.auth);

  final FirebaseAuth auth;

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) =>
      auth.getAccessToken(forceRefresh: forceRefresh);

  @override
  String? get uid => auth.uid;

  @override
  Stream<AuthTokenChange> get onTokenChanged => auth.onTokenChanged.map(
    (AuthTokenChange change) => change.token.isEmpty && auth.uid != null
        ? const AuthTokenChange(_placeholder)
        : change,
  );
}

/// The token write of [GatedStorage] waits for [gate] while it is set.
class GatedStorage extends AuthStorage {
  final Map<String, String> values = <String, String>{};
  Completer<void>? gate;

  @override
  FutureOr<String?> read(String key) => values[key];

  @override
  Future<void> write(String key, String? value) async {
    await gate?.future;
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

    test('announced with an empty token, as today: unauth, and B writes as '
        'nobody', () async {
      final CustomRig rig = await connected(auth);

      await auth.updateCurrentUser(userB);
      await pump();
      rig.connection.put('/private/of-b-2', <String, Object?>{'v': 1});
      await rig.settle();

      expect(auth.uid, userB.uid);
      expect(wireOf(rig.server), <String>[
        'c1: auth $uidA',
        'c1: unauth',
        'c1: put /private/of-b',
        'c1: put /private/of-b-2',
      ]);
    });

    test('announced with a placeholder, the token service answering: unauth, '
        'then B\'s token', () async {
      final CustomRig rig = await connected(_PlaceholderEvents(auth));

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

    test('announced with a placeholder, the token service hanging and then '
        'failing: nobody until a fetch succeeds, never A', () async {
      final CustomRig rig = await connected(_PlaceholderEvents(auth));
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
      'dropped meanwhile: once the provider shows A again nothing leaves '
      'under B\'s credential, before the event and in it', () async {
    final FakeBackend backend = FakeBackend();
    final GatedStorage storage = GatedStorage();
    final FirebaseAuth auth = backend.create(storage: storage);
    addTearDown(auth.dispose);
    await auth.signInAnonymously();
    final User userA = auth.currentUser!;
    final CustomRig rig = _rig(auth);
    addTearDown(rig.connection.shutdown);
    await rig.start();
    await until(() => rig.sentAuthCredentials.length == 1);
    // After the connection's listener: a write in the event that announces A again.
    final List<String?> announced = <String?>[];
    final StreamSubscription<AuthTokenChange> subscription = auth.onTokenChanged
        .listen((AuthTokenChange change) {
          announced.add(auth.uid);
          rig.connection.put('/private/of-a-3', <String, Object?>{'v': 1});
        });
    addTearDown(subscription.cancel);

    // B is installed and not announced: its write is held.
    storage.gate = Completer<void>();
    final Future<Object?> signInB = auth
        .signInWithEmailAndPassword(email: 'b@example.com', password: 'x')
        .then<Object?>((UserCredential c) => 'ok', onError: (Object e) => e);
    await pump();
    await pump();
    final String uidB = auth.uid!;
    expect(uidB, isNot(userA.uid));
    rig.server.connector.last.serverClose(1006);
    await until(() => rig.sentAuthCredentials.length == 2);
    // A is put back, not announced either.
    final Future<void> back = auth.updateCurrentUser(userA);
    await pump();
    await pump();
    rig.connection.put('/private/of-a-2', <String, Object?>{'v': 1});
    await rig.settle();
    expect(announced, isEmpty);
    expect(auth.uid, userA.uid);
    // The reconnect went out with B, the user the provider showed then without an event: that is
    // the provider's defect, closed by the change of FirebaseAuth. From the moment it shows A the
    // credential of B goes before the next request, without an event.
    // Breaks if the uid is compared at the event only: the put then follows `auth B`.
    expect(wireOf(rig.server).take(4), <String>[
      'c1: auth ${userA.uid}',
      'c2: auth $uidB',
      'c2: unauth',
      'c2: put /private/of-a-2',
    ]);

    storage.gate!.complete();
    storage.gate = null;
    await back;
    await signInB;
    await until(() => wireOf(rig.server).contains('c2: put /private/of-a-3'));
    await rig.settle();

    expect(announced, <String?>[userA.uid]);
    final List<String> after = wireOf(rig.server).sublist(3);
    expect(after, contains('c2: auth ${userA.uid}'));
    expect(after, isNot(contains('c2: auth $uidB')));
  });
}
