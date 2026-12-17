// The provider fails closed once its source is gone, and never returns a token under the uid of another user.
//
// The fakes stand for firebase_auth as it behaves around FirebaseApp.delete(): the token of a User is the token
// of whoever is signed in natively (the plugin addresses the native user by app name), currentUser is a field
// that a re-attached FirebaseAuth can overwrite with an old user, and idTokenChanges() ends when the FirebaseAuth
// is disposed.
//
// A fake FirebaseAuth has no app, and the constructor makes no provider without the identity of one (#485), so
// the providers here are made by [pluginProvider]: the provider of the constructor, with an identity that never
// changes in the place of the one of the app.

import 'dart:async';
import 'dart:convert';

import 'package:_flutterfire_app_binding/_flutterfire_app_binding.dart';
import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:cloud_firestore_dart_flutterfire/src/auth_token_provider.dart'
    show providerOfPlugin;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth/firebase_auth.dart' as flutterfire;
import 'package:firebase_core/firebase_core.dart' as flutterfire;
import 'package:flutter_test/flutter_test.dart';

/// An unsigned ID token of [uid], in the form of the Auth emulator.
String idTokenOf(String uid, {String tag = '0'}) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'none'})}.'
      '${part(<String, Object?>{'sub': uid, 'user_id': uid, 'tag': tag})}.';
}

/// The native side of the plugin: who is signed in there, by app name and not by Dart object.
class NativeAuth {
  String? uid;
  int fetches = 0;

  /// Set to hold the next token fetches until it completes.
  Completer<void>? gate;

  /// A token that is not a JWT, when set.
  String? opaqueToken;
}

class FakePluginUser extends Fake implements flutterfire.User {
  FakePluginUser(this.uid, this._native);

  @override
  final String uid;
  final NativeAuth _native;

  /// Like MethodChannelUser.getIdToken: the token of the native current user, whoever this object stands for.
  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async {
    _native.fetches++;
    await _native.gate?.future;
    return _native.opaqueToken ??
        (_native.uid == null
            ? null
            : idTokenOf(_native.uid!, tag: '${_native.fetches}'));
  }
}

class FakeFirebaseAuth extends Fake implements flutterfire.FirebaseAuth {
  final NativeAuth native = NativeAuth();
  late StreamController<flutterfire.User?> changes =
      StreamController<flutterfire.User?>.broadcast(
        sync: true,
        onCancel: () => cancels++,
      );

  /// How often the last listener of the first stream cancelled.
  int cancels = 0;

  /// How often idTokenChanges() was asked for.
  int streams = 0;

  /// The FirebaseAuth of the app that was created under the same name after this one was deleted.
  FakeFirebaseAuth? successor;

  /// How often this object was asked after it was replaced.
  int staleAccesses = 0;

  flutterfire.User? _currentUser;

  @override
  flutterfire.User? get currentUser {
    _touch();
    return _currentUser;
  }

  set currentUser(flutterfire.User? user) => _currentUser = user;

  @override
  Stream<flutterfire.User?> idTokenChanges() {
    _touch();
    streams++;
    return changes.stream;
  }

  /// firebase_auth_web: asking a FirebaseAuth that was replaced builds a new platform object for the app name,
  /// which replaces the stream controllers of the new app. Its listeners hear nothing from then on.
  void _touch() {
    final FakeFirebaseAuth? successor = this.successor;
    if (successor != null) {
      staleAccesses++;
      successor.changes = StreamController<flutterfire.User?>.broadcast(
        sync: true,
      );
    }
  }

  FakePluginUser userOf(String uid) => FakePluginUser(uid, native);

  /// A sign-in (or a sign-out, with null): native first, then currentUser, then the event.
  void signIn(String? uid, {bool emit = true}) {
    native.uid = uid;
    _currentUser = uid == null ? null : userOf(uid);
    if (emit) {
      changes.add(_currentUser);
    }
  }

  /// firebase_auth_web: the last userChanges() listener cancels after an idTokenChanges() listener did, and the
  /// plugin closes the controller under the listeners that are left. Nobody was deleted; the next
  /// idTokenChanges() gets a new controller, which reports the current user twice: once by the plugin, once
  /// by the JS SDK when the plugin listens to it again.
  Future<void> closeStreamLikeTheWeb() async {
    final StreamController<flutterfire.User?> old = changes;
    late final StreamController<flutterfire.User?> next;
    next = StreamController<flutterfire.User?>.broadcast(
      sync: true,
      onListen: () => scheduleMicrotask(() {
        next.add(_currentUser);
        next.add(_currentUser);
      }),
    );
    changes = next;
    await old.close();
    await Future<void>.delayed(Duration.zero);
  }

  /// FirebaseApp.delete(): the FirebaseAuth is disposed and its streams end.
  Future<void> disposeLikeAppDelete() async {
    await changes.close();
    // The done event passes through the map() of the provider.
    await Future<void>.delayed(Duration.zero);
  }
}

class FakeFlutterFireApp extends Fake implements flutterfire.FirebaseApp {
  FakeFlutterFireApp(this.name);

  @override
  final String name;

  @override
  flutterfire.FirebaseOptions get options => _fakeOptions;
}

const flutterfire.FirebaseOptions _fakeOptions = flutterfire.FirebaseOptions(
  apiKey: 'key',
  appId: 'app',
  messagingSenderId: 'sender',
  projectId: 'project',
);

/// The provider the constructor makes for [auth] once it has the identity of its app, with an identity that
/// stays current: what closes it is [isLive] (unknown by default) and the end of the stream.
FlutterFireAuthTokenProvider pluginProvider(
  flutterfire.FirebaseAuth auth, {
  Duration userChangeTimeout = const Duration(seconds: 10),
  bool web = false,
  bool? Function()? isLive,
  String appName = 'fake',
}) {
  final Object app = Object();
  return providerOfPlugin(
    auth,
    userChangeTimeout: userChangeTimeout,
    web: web,
    isLive: isLive ?? () => null,
    identity: AppIdentity.from(appName, (String name) => app, identical)!,
    appName: appName,
    options: _fakeOptions,
  );
}

/// A fake FirebaseAuth whose `app` can be read.
class AppFakeAuth extends FakeFirebaseAuth {
  AppFakeAuth(String name) : _app = FakeFlutterFireApp(name);

  flutterfire.FirebaseApp _app;

  @override
  flutterfire.FirebaseApp get app => _app;

  @override
  set app(flutterfire.FirebaseApp value) => _app = value;
}

final Matcher throwsClosed = throwsA(isA<FlutterFireAuthProviderClosedError>());

/// Fails when [future] has not completed within a second: "at once", against the 10 s wait for an event.
Future<T> atOnce<T>(Future<T> future) =>
    future.timeout(const Duration(seconds: 1));

void main() {
  late FakeFirebaseAuth auth;

  setUp(() => auth = FakeFirebaseAuth());

  group('after the source closes', () {
    test('getAccessToken throws at once, also for the same uid', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      expect(
        (await provider.getAccessToken(forceRefresh: false)).claims['sub'],
        'alice',
      );

      await auth.disposeLikeAppDelete();
      // The next app of that name has the same user: the old object would get her new token.
      final int fetches = auth.native.fetches;

      expect(provider.isClosed, isTrue);
      expect(provider.uid, isNull);
      for (final bool forceRefresh in <bool>[false, true]) {
        await expectLater(
          atOnce(provider.getAccessToken(forceRefresh: forceRefresh)),
          throwsClosed,
        );
      }
      expect(auth.native.fetches, fetches, reason: 'the plugin is not asked');
      await expectLater(atOnce(provider.waitForCurrentUser()), throwsClosed);
    });

    test('throws at once, without the 10 s wait, when the next app has '
        'another user', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      await auth.disposeLikeAppDelete();
      auth.signIn('bob', emit: false);

      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      await expectLater(atOnce(provider.waitForCurrentUser()), throwsClosed);
    });

    test('the stale currentUser overwrite: no token of bob under the uid of '
        'alice', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      await auth.disposeLikeAppDelete();
      // The next app of that name: bob is signed in natively, and the re-attached FirebaseAuth wrote its old
      // user over currentUser (setInitialValues with the plugin constants of the deleted app).
      auth.native.uid = 'bob';
      auth.currentUser = auth.userOf('alice');

      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      expect(provider.uid, isNull);
      expect(auth.native.fetches, 0);
    });

    test('Firestore hears a sign-out, then the end of the stream', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      final List<(String, String?)> events = <(String, String?)>[];
      final Completer<void> done = Completer<void>();
      provider.onTokenChanged.listen(
        (AuthTokenChange change) => events.add((change.token, provider.uid)),
        onDone: done.complete,
      );

      await auth.disposeLikeAppDelete();
      await atOnce(done.future);
      expect(events, <(String, String?)>[('', null)]);
      await atOnce(provider.ready);
    });

    test('a token fetched while the source closes is dropped', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      auth.native.gate = Completer<void>();
      final Future<IdTokenResult> token = provider.getAccessToken(
        forceRefresh: false,
      );
      final Future<void> expectation = expectLater(atOnce(token), throwsClosed);
      await Future<void>.delayed(Duration.zero);
      expect(auth.native.fetches, 1);

      // The plugin still shows alice and the token is hers (the next app of that name has the same user): only
      // the close tells that the provider must not answer.
      await auth.disposeLikeAppDelete();
      auth.native.gate!.complete();
      await expectation;
      expect(auth.native.fetches, 1);
    });

    test('closed while signed out: no token and no error of its own, so '
        'requests without a user go on', () async {
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      await auth.disposeLikeAppDelete();
      expect(provider.isClosed, isTrue);
      expect(provider.uid, isNull);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsA(isA<FirebaseNoSignedInUserException>()),
      );

      // A user of the next app of that name is not the provider's: still no token.
      auth.signIn('bob', emit: false);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: true)),
        throwsA(isA<FirebaseNoSignedInUserException>()),
      );
      expect(auth.native.fetches, 0);
      await expectLater(atOnce(provider.waitForCurrentUser()), throwsClosed);
    });

    test('a call that waits for the event of a user fails at once', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      auth.signIn('bob', emit: false);
      final Future<void> token = expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      final Future<void> waiting = expectLater(
        atOnce(provider.waitForCurrentUser()),
        throwsClosed,
      );
      await Future<void>.delayed(Duration.zero);

      await auth.disposeLikeAppDelete();
      await token;
      await waiting;
    });

    test('dispose closes the provider the same way', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      await provider.dispose();

      expect(provider.isClosed, isTrue);
      expect(provider.uid, isNull);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      // An event of the plugin after that changes nothing.
      auth.signIn('bob');
      expect(provider.uid, isNull);
    });

    test('FlutterFireBridge.firestore refuses the app of a closed '
        'provider', () async {
      final AppFakeAuth auth = AppFakeAuth('closed-provider-app')
        ..signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(
        auth,
        appName: 'closed-provider-app',
      );
      final flutterfire.FirebaseApp app = auth.app;
      final FirebaseApp dartApp = dartAppFor(
        app.name,
        app.options,
        authProvider: provider,
      );
      addTearDown(dartApp.delete);
      await auth.disposeLikeAppDelete();

      await expectLater(
        FlutterFireBridge.firestore(app: app, auth: auth),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('is closed'),
          ),
        ),
      );
    });
  });

  group('the uid of the token', () {
    test('a token of another user is never returned under the uid of the '
        'provider', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(
        auth,
        userChangeTimeout: const Duration(milliseconds: 200),
      );
      // The source is alive, currentUser says alice (overwritten), and the native user is bob.
      auth.native.uid = 'bob';

      await expectLater(
        provider.getAccessToken(forceRefresh: false),
        throwsA(isA<TimeoutException>()),
      );
      expect(auth.native.fetches, 1);
      expect(provider.uid, 'alice');
      await provider.dispose();
    });

    test('once the event of that user comes, the token is returned under '
        'its uid', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      auth.native.uid = 'bob';

      final Future<IdTokenResult> token = provider.getAccessToken(
        forceRefresh: false,
      );
      await Future<void>.delayed(Duration.zero);
      auth.signIn('bob');

      expect((await atOnce(token)).claims['sub'], 'bob');
      expect(provider.uid, 'bob');
      await provider.dispose();
    });

    test('a token of firebase_auth that names no user is refused', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      auth.native.opaqueToken = 'not-a-jwt';

      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('does not name its user'),
          ),
        ),
      );
      await provider.dispose();
    });

    test('fromSource: a JWT of another user is refused, another kind of '
        'token passes', () async {
      final _SourceUser alice = _SourceUser('alice');
      final StreamController<IdTokenUser?> changes =
          StreamController<IdTokenUser?>.broadcast(sync: true);
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider.fromSource(
            currentUser: () => alice,
            idTokenChanges: changes.stream,
            userChangeTimeout: const Duration(milliseconds: 200),
          );

      alice.token = 'opaque';
      expect(
        (await provider.getAccessToken(forceRefresh: false)).token,
        'opaque',
      );
      alice.token = idTokenOf('alice');
      expect(
        (await provider.getAccessToken(forceRefresh: false)).claims['sub'],
        'alice',
      );
      alice.token = idTokenOf('bob');
      await expectLater(
        provider.getAccessToken(forceRefresh: false),
        throwsA(isA<TimeoutException>()),
      );

      // And the end of any source closes the provider.
      await changes.close();
      await Future<void>.delayed(Duration.zero);
      alice.token = idTokenOf('alice');
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
    });
  });

  group('on the web the end of the stream is not the end of the app', () {
    late bool isLive;

    FlutterFireAuthTokenProvider webProvider() =>
        pluginProvider(auth, web: true, isLive: () => isLive);

    setUp(() => isLive = true);

    test('the plugin closes the stream with the app alive: the provider '
        'listens again and keeps serving', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      final List<String> tokens = <String>[];
      provider.onTokenChanged.listen(
        (AuthTokenChange change) => tokens.add(change.token),
      );
      expect(auth.streams, 1);

      await auth.closeStreamLikeTheWeb();
      expect(auth.streams, 2);
      expect(provider.isClosed, isFalse);
      expect(provider.uid, 'alice');
      // Firestore hears the second report of the same user as a token refresh, and no change of user.
      expect(tokens, <String>[FlutterFireAuthTokenProvider.changedTokenMarker]);
      expect(
        (await atOnce(
          provider.getAccessToken(forceRefresh: false),
        )).claims['sub'],
        'alice',
      );

      // It follows the new stream: a switch, and a second close.
      auth.signIn('bob');
      expect(provider.uid, 'bob');
      expect(tokens, hasLength(2));
      expect(tokens, isNot(contains('')));
      await auth.closeStreamLikeTheWeb();
      expect(auth.streams, 3);
      expect(
        (await atOnce(
          provider.getAccessToken(forceRefresh: false),
        )).claims['sub'],
        'bob',
      );
      await provider.dispose();
    });

    test('a user that changed while nobody listened is picked up', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      final StreamController<flutterfire.User?> old = auth.changes;
      auth.changes = StreamController<flutterfire.User?>.broadcast(sync: true);
      await old.close();
      auth.signIn('bob', emit: false);
      await Future<void>.delayed(Duration.zero);
      auth.changes.add(auth.currentUser);
      expect(provider.uid, 'bob');
      expect(
        (await atOnce(
          provider.getAccessToken(forceRefresh: false),
        )).claims['sub'],
        'bob',
      );
    });

    test('the stream ends and the app is gone: closed', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      isLive = false;
      await auth.closeStreamLikeTheWeb();
      expect(auth.streams, 1);
      expect(provider.isClosed, isTrue);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
    });

    test('the app is gone and the stream never ends: closed at the next '
        'token, also during the fetch', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      auth.native.gate = Completer<void>();
      final Future<IdTokenResult> token = provider.getAccessToken(
        forceRefresh: false,
      );
      final Future<void> expectation = expectLater(atOnce(token), throwsClosed);
      await Future<void>.delayed(Duration.zero);
      auth.successor = FakeFirebaseAuth();
      isLive = false;
      auth.native.gate!.complete();
      await expectation;
      expect(provider.isClosed, isTrue);
      expect(auth.staleAccesses, 0);
      expect(provider.uid, isNull);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
    });

    test('the app is gone before the call: closed without a fetch', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      isLive = false;
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      expect(auth.native.fetches, 0);
    });

    test('deleted and created again with another user: closed, and the '
        'replaced FirebaseAuth is never asked', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      final List<String> tokens = <String>[];
      provider.onTokenChanged.listen(
        (AuthTokenChange change) => tokens.add(change.token),
      );

      // The new app of that name, with its own FirebaseAuth, its own listener and bob signed in.
      final FakeFirebaseAuth next = FakeFirebaseAuth();
      final List<String?> heardByTheNewApp = <String?>[];
      next.idTokenChanges().listen(
        (flutterfire.User? user) => heardByTheNewApp.add(user?.uid),
      );
      auth.successor = next;
      auth.native.uid = 'bob';
      isLive = false;

      expect(provider.uid, isNull);
      expect(provider.isClosed, isTrue);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      await expectLater(atOnce(provider.waitForCurrentUser()), throwsClosed);
      expect(tokens, <String>['']);
      expect(auth.native.fetches, 0);
      await provider.dispose();
      expect(auth.staleAccesses, 0);

      // The listeners of the new app were not cut off.
      next.signIn('bob');
      expect(heardByTheNewApp, <String?>['bob']);
    });

    for (final String call in <String>[
      'uid',
      'isClosed',
      'getAccessToken',
      'waitForCurrentUser',
    ]) {
      test('$call alone sees that the FirebaseAuth was replaced', () async {
        auth.signIn('alice');
        final FlutterFireAuthTokenProvider provider = webProvider();
        auth.successor = FakeFirebaseAuth();
        isLive = false;
        switch (call) {
          case 'uid':
            expect(provider.uid, isNull);
          case 'isClosed':
            expect(provider.isClosed, isTrue);
          case 'getAccessToken':
            await expectLater(
              atOnce(provider.getAccessToken(forceRefresh: false)),
              throwsClosed,
            );
          case 'waitForCurrentUser':
            await expectLater(
              atOnce(provider.waitForCurrentUser()),
              throwsClosed,
            );
        }
        expect(auth.staleAccesses, 0);
        expect(provider.isClosed, isTrue);
      });
    }

    test('replaced while a call waits for the event of a user: the call '
        'fails and the object is not asked again', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      auth.signIn('bob', emit: false);
      final Future<void> waiting = expectLater(
        atOnce(provider.waitForCurrentUser()),
        throwsClosed,
      );
      auth.successor = FakeFirebaseAuth();
      isLive = false;
      expect(provider.uid, isNull);
      await waiting;
      expect(auth.staleAccesses, 0);
    });

    test('made for a FirebaseAuth that is already replaced: closed from the '
        'start', () async {
      auth.signIn('alice');
      auth.successor = FakeFirebaseAuth();
      isLive = false;
      final FlutterFireAuthTokenProvider provider = webProvider();
      expect(provider.isClosed, isTrue);
      expect(provider.uid, isNull);
      await atOnce(provider.ready);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      await provider.dispose();
      expect(auth.staleAccesses, 0);
      expect(auth.streams, 0);
    });

    test('the close seen inside a listener of onTokenChanged does not '
        'emit from inside the event', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      final List<String> tokens = <String>[];
      final List<String?> uids = <String?>[];
      provider.onTokenChanged.listen((AuthTokenChange change) {
        tokens.add(change.token);
        uids.add(provider.uid);
      });
      auth.changes.add(auth.currentUser); // the replay
      isLive = false;
      auth.changes.add(auth.currentUser); // a refresh: Firestore reads uid
      await Future<void>.delayed(Duration.zero);
      expect(tokens, <String>[
        FlutterFireAuthTokenProvider.changedTokenMarker,
        '',
      ]);
      expect(uids, <String?>[null, null]);
    });

    test('replaced: the subscription is dropped, never cancelled, also by '
        'dispose', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      auth.successor = FakeFirebaseAuth();
      isLive = false;
      expect(provider.isClosed, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(auth.cancels, 0);
      await provider.dispose();
      expect(auth.cancels, 0);

      // An event that still comes through the dropped subscription changes nothing.
      auth.changes.add(auth.userOf('alice'));
      expect(provider.uid, isNull);
    });

    test('dispose is the first to see that the FirebaseAuth is gone: no '
        'cancel', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      auth.successor = FakeFirebaseAuth();
      isLive = false;
      await provider.dispose();
      expect(auth.cancels, 0);
      expect(auth.staleAccesses, 0);
    });

    test('dispose with the FirebaseAuth alive does not cancel either, and '
        'a late event changes nothing', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      await provider.dispose();
      expect(auth.cancels, 0);
      auth.signIn('bob');
      expect(provider.uid, isNull);
      expect(provider.isClosed, isTrue);
    });

    test('off the web dispose cancels the subscription', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(
        auth,
        isLive: () => true,
      );
      await provider.dispose();
      expect(auth.cancels, 1);
    });

    test('closed at construction: onTokenChanged ends', () async {
      isLive = false;
      final FlutterFireAuthTokenProvider provider = webProvider();
      await atOnce(provider.onTokenChanged.drain<void>());
    });

    test('a stream that ends each time it is listened to closes the '
        'provider instead of a loop', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      for (int i = 0; i < 6 && !provider.isClosed; i++) {
        final StreamController<flutterfire.User?> old = auth.changes;
        auth.changes = StreamController<flutterfire.User?>.broadcast(
          sync: true,
        );
        await old.close();
        await Future<void>.delayed(Duration.zero);
      }
      expect(provider.isClosed, isTrue);
      expect(auth.streams, 4);
    });

    test('off the web the same end closes the provider', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(
        auth,
        isLive: () => true,
      );
      await auth.closeStreamLikeTheWeb();
      expect(provider.isClosed, isTrue);
      expect(auth.streams, 1);
    });
  });

  group('with a live FirebaseAuth nothing changes', () {
    test('sign-in, token refresh, switch and sign-out', () async {
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      final List<(String, String?)> events = <(String, String?)>[];
      provider.onTokenChanged.listen(
        (AuthTokenChange change) => events.add((change.token, provider.uid)),
      );
      const String marker = FlutterFireAuthTokenProvider.changedTokenMarker;

      auth.changes.add(null); // the replay of the current state
      await expectLater(
        provider.getAccessToken(forceRefresh: false),
        throwsA(isA<FirebaseNoSignedInUserException>()),
      );

      auth.signIn('alice');
      await provider.waitForCurrentUser();
      final IdTokenResult first = await provider.getAccessToken(
        forceRefresh: false,
      );
      expect(first.claims['sub'], 'alice');
      final IdTokenResult refreshed = await provider.getAccessToken(
        forceRefresh: true,
      );
      expect(refreshed.claims['sub'], 'alice');
      expect(refreshed.token, isNot(first.token));
      auth.changes.add(auth.currentUser); // the event of the refresh

      auth.signIn('bob');
      await provider.waitForCurrentUser();
      expect(
        (await provider.getAccessToken(forceRefresh: false)).claims['sub'],
        'bob',
      );

      auth.signIn(null);
      await provider.waitForCurrentUser();
      await expectLater(
        provider.getAccessToken(forceRefresh: false),
        throwsA(isA<FirebaseNoSignedInUserException>()),
      );

      expect(events, <(String, String?)>[
        (marker, 'alice'),
        (marker, 'alice'),
        (marker, 'bob'),
        ('', null),
      ]);
      expect(provider.isClosed, isFalse);
      await provider.dispose();
    });

    test('the gap after a sign-in: the token waits for the event', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = pluginProvider(auth);
      auth.signIn('bob', emit: false);

      final Future<IdTokenResult> token = provider.getAccessToken(
        forceRefresh: false,
      );
      await Future<void>.delayed(Duration.zero);
      expect(auth.native.fetches, 0);
      expect(provider.uid, 'alice');
      auth.changes.add(auth.currentUser);

      expect((await atOnce(token)).claims['sub'], 'bob');
      expect(provider.uid, 'bob');
      await provider.dispose();
    });
  });
}

class _SourceUser implements IdTokenUser {
  _SourceUser(this.uid);

  @override
  final String uid;
  String? token;

  @override
  Future<String?> getIdToken({required bool forceRefresh}) async => token;
}
