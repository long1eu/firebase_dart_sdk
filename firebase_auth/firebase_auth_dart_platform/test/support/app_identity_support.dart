// Shared by the tests of #346 (an auth instance serves only the app it was
// made for) on the VM and in Chrome: the adapter over the fake backend, the
// kinds of firebase_core the cases run on, the windows of a delete, and how
// the answers of a FirebaseAuth and of a raw client are read.
//
// Names: n#1, n#2, n#3 are the apps made one after another under one name;
// u1, u2, u3 the users signed in to them.

import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show
        AuthStorage,
        FirebaseAuthDisposedError,
        InMemoryAuthStorage,
        OAuthLoopbackProvider;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth
    show FirebaseAuth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'identity_toolkit.dart';

const FirebaseOptions k1 = FirebaseOptions(
  apiKey: 'k1',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-k1',
);

const FirebaseOptions k2 = FirebaseOptions(
  apiKey: 'k2',
  appId: '1:2:web:2',
  messagingSenderId: '2',
  projectId: 'demo-k2',
);

final FakeIdentityToolkit backend = FakeIdentityToolkit();

/// The storage of the apps of a name, for the tests that need one; the other
/// apps get a new memory storage per instance, so that a user that shows up
/// in a later app came through an instance, not through the storage.
final Map<String, AuthStorage Function(FirebaseApp app)> storageOf =
    <String, AuthStorage Function(FirebaseApp app)>{};

/// `<name>:<apiKey>` of each app `storageFor` was called with.
final List<String> storageForCalls = <String>[];

/// `<name>:<apiKey>` of each app `oauthProvidersFor` was called with.
final List<String> oauthProvidersForCalls = <String>[];

/// Makes this package the Auth implementation, once per test file, without
/// its own firebase_core: a test installs the core of its kind ([useCore]).
void useAdapter() {
  FirebaseAuthDart.use(
    httpClient: backend.client,
    useDartCore: false,
    storageFor: (FirebaseApp app) {
      storageForCalls.add('${app.name}:${app.options.apiKey}');
      return storageOf[app.name]?.call(app) ?? InMemoryAuthStorage();
    },
    oauthProvidersFor: (FirebaseApp app) {
      oauthProvidersForCalls.add('${app.name}:${app.options.apiKey}');
      return const <OAuthLoopbackProvider>[];
    },
  );
}

/// Installs [core] as firebase_core. `Firebase` keeps the core it used first,
/// so both are set.
void useCore(FirebasePlatform core) {
  FirebasePlatform.instance = core;
  Firebase.delegatePackingProperty = core;
}

/// Ends a window of a delete and waits for the delete.
typedef EndWindow = Future<void> Function();

/// A kind of firebase_core the cases run on.
class Kind {
  const Kind(this.label, this.install, {this.platformWindow});

  final String label;

  /// Installs the core; called at the start of each test.
  final FutureOr<void> Function() install;

  /// Starts the delete of an app held in its platform phase (the core no
  /// longer has the app, `FirebaseApp.delete` has not forgotten the services
  /// of the name yet) and returns in that window. Null where the core cannot
  /// hold it.
  final Future<EndWindow> Function(FirebaseApp app)? platformWindow;
}

int _names = 0;

/// A name no other test uses.
String fresh(String tag) => 'a1-$tag-${++_names}';

/// Lets the events, the requests of the fake backend and the deletes run.
Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 30));

/// Makes the app of [name]; the app of that name is deleted after the test.
Future<FirebaseApp> make(String name, [FirebaseOptions options = k1]) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: options,
  );
  addTearDown(() async {
    try {
      await Firebase.app(name).delete();
    } on Object {
      // Deleted by the test.
    }
  });
  return app;
}

FirebaseAuth fa(FirebaseApp app) => FirebaseAuth.instanceFor(app: app);

String uidFor(String who) => uidOf('$who@e.com');

/// Signs [who] up on [auth], with no persistence.
Future<void> signIn(FirebaseAuth auth, String who) async {
  await auth.setPersistence(Persistence.NONE);
  await auth.createUserWithEmailAndPassword(
    email: '$who@e.com',
    password: 'password',
  );
  await pump();
}

/// Signs [who] up on the raw [client].
Future<void> signInRaw(dart_auth.FirebaseAuth client, String who) async {
  await client.createUserWithEmailAndPassword(
    email: '$who@e.com',
    password: 'password',
  );
  await pump();
}

/// The `sub` of the ID token of the current user of [auth].
Future<String> tokenSubOf(FirebaseAuth auth) async =>
    subOf((await auth.currentUser!.getIdToken())!);

final Matcher isNoApp = isA<FirebaseException>().having(
  (FirebaseException e) => e.code,
  'code',
  'no-app',
);

final Matcher throwsNoApp = throwsA(isNoApp);

/// The refusal of a core that gives no identity of its apps.
final Matcher isUnsupportedCore = isA<FirebaseException>().having(
  (FirebaseException e) => e.code,
  'code',
  'unsupported-core',
);

final Matcher throwsUnsupportedCore = throwsA(isUnsupportedCore);

final Matcher throwsDisposed = throwsA(isA<FirebaseAuthDisposedError>());

/// Expects every call on [auth] to throw `no-app`; `idTokenChanges()` and
/// `authStateChanges()` throw it at the call, not as an event.
Future<void> expectNoApp(FirebaseAuth auth) async {
  expect(() => auth.currentUser, throwsNoApp);
  for (final Stream<User?> Function() stream in <Stream<User?> Function()>[
    auth.idTokenChanges,
    auth.authStateChanges,
    auth.userChanges,
  ]) {
    Object? thrown;
    try {
      stream();
    } on Object catch (error) {
      thrown = error;
    }
    expect(thrown, isNoApp, reason: 'thrown at the call');
  }
  expect(() => auth.idTokenChanges().first, throwsNoApp);
  expect(() => auth.tenantId, throwsNoApp);
  await expectLater(
    () => auth.createUserWithEmailAndPassword(
      email: 'nobody@e.com',
      password: 'password',
    ),
    throwsNoApp,
  );
  await expectLater(() => auth.signOut(), throwsNoApp);
}

/// Expects the raw [client] to be retired: no user, no token.
Future<void> expectRetired(dart_auth.FirebaseAuth client) async {
  expect(client.uid, isNull);
  expect(client.currentUser, isNull);
  expect(client.refreshToken, isNull);
  await expectLater(client.getAccessToken(forceRefresh: false), throwsDisposed);
  await expectLater(client.getAccessToken(forceRefresh: true), throwsDisposed);
}

/// Listens to [stream] until the test ends, recording each event as a uid,
/// `null`, `error` or `done`.
List<String> record(Stream<User?> stream) {
  final List<String> events = <String>[];
  final StreamSubscription<User?> subscription = stream.listen(
    (User? user) => events.add(user?.uid ?? 'null'),
    onError: (Object _) => events.add('error'),
    onDone: () => events.add('done'),
  );
  addTearDown(subscription.cancel);
  return events;
}

class _Hold implements FirebaseService {}

/// Starts the delete of [app] held in its dispose phase (the services of the
/// app are being disposed, the core still has the app) and returns in that
/// window. Works on every core: the hold is a service of the app.
Future<EndWindow> disposeWindow(FirebaseApp app) async {
  final Completer<void> hold = Completer<void>();
  app.registerService<_Hold>(_Hold(), dispose: (_) => hold.future);
  bool deleted = false;
  final Future<void> deleting = app
      .delete()
      .catchError((Object _) {})
      .whenComplete(() => deleted = true);
  Future<void> end() async {
    if (!hold.isCompleted) {
      hold.complete();
    }
    await deleting;
    await pump();
  }

  // A test that fails in the window must not leave the delete waiting.
  addTearDown(end);
  await pump();
  expect(deleted, isFalse, reason: 'the delete is held in its window');
  expect(Firebase.app(app.name).name, app.name, reason: 'the app is there');
  return end;
}
