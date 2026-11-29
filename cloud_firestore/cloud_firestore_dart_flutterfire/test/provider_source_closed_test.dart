// The provider fails closed once its source is gone, and never returns a token under the uid of another user.
//
// The fakes stand for firebase_auth as it behaves around FirebaseApp.delete(): the token of a User is the token
// of whoever is signed in natively (the plugin addresses the native user by app name), currentUser is a field
// that a re-attached FirebaseAuth can overwrite with an old user, and idTokenChanges() ends when the FirebaseAuth
// is disposed.

import 'dart:async';
import 'dart:convert';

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
  StreamController<flutterfire.User?> changes =
      StreamController<flutterfire.User?>.broadcast(sync: true);

  /// How often idTokenChanges() was asked for.
  int streams = 0;

  @override
  flutterfire.User? currentUser;

  @override
  Stream<flutterfire.User?> idTokenChanges() {
    streams++;
    return changes.stream;
  }

  FakePluginUser userOf(String uid) => FakePluginUser(uid, native);

  /// A sign-in (or a sign-out, with null): native first, then currentUser, then the event.
  void signIn(String? uid, {bool emit = true}) {
    native.uid = uid;
    currentUser = uid == null ? null : userOf(uid);
    if (emit) {
      changes.add(currentUser);
    }
  }

  /// firebase_auth_web: the last userChanges() listener cancels after an idTokenChanges() listener did, and the
  /// plugin closes the controller under the listeners that are left. Nobody was deleted; the next
  /// idTokenChanges() gets a new controller, which starts with the current user.
  Future<void> closeStreamLikeTheWeb() async {
    final StreamController<flutterfire.User?> old = changes;
    late final StreamController<flutterfire.User?> next;
    next = StreamController<flutterfire.User?>.broadcast(
      sync: true,
      onListen: () => scheduleMicrotask(() => next.add(currentUser)),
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
  flutterfire.FirebaseOptions get options => const flutterfire.FirebaseOptions(
    apiKey: 'key',
    appId: 'app',
    messagingSenderId: 'sender',
    projectId: 'project',
  );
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
      auth.native.gate = Completer<void>();
      final Future<GetTokenResult> token = provider.getAccessToken(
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
      final FakeFlutterFireApp app = FakeFlutterFireApp('closed-provider-app');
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
      auth.native.uid = 'bob';

      final Future<GetTokenResult> token = provider.getAccessToken(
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
    late bool appExists;

    FlutterFireAuthTokenProvider webProvider() => providerOfPlugin(
      auth,
      userChangeTimeout: const Duration(seconds: 10),
      web: true,
      appExists: () => appExists,
    );

    setUp(() => appExists = true);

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
      // The replay of the new stream is not a change for Firestore.
      expect(tokens, isEmpty);
      expect(
        (await atOnce(
          provider.getAccessToken(forceRefresh: false),
        )).claims['sub'],
        'alice',
      );

      // It follows the new stream: a switch, and a second close.
      auth.signIn('bob');
      expect(provider.uid, 'bob');
      expect(tokens, hasLength(1));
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
      appExists = false;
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
      final Future<GetTokenResult> token = provider.getAccessToken(
        forceRefresh: false,
      );
      final Future<void> expectation = expectLater(atOnce(token), throwsClosed);
      await Future<void>.delayed(Duration.zero);
      appExists = false;
      auth.native.gate!.complete();
      await expectation;
      expect(provider.isClosed, isTrue);
      expect(provider.uid, isNull);
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
    });

    test('the app is gone before the call: closed without a fetch', () async {
      auth.signIn('alice');
      final FlutterFireAuthTokenProvider provider = webProvider();
      appExists = false;
      await expectLater(
        atOnce(provider.getAccessToken(forceRefresh: false)),
        throwsClosed,
      );
      expect(auth.native.fetches, 0);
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
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 10),
        web: false,
        appExists: () => true,
      );
      await auth.closeStreamLikeTheWeb();
      expect(provider.isClosed, isTrue);
      expect(auth.streams, 1);
    });
  });

  group('with a live FirebaseAuth nothing changes', () {
    test('sign-in, token refresh, switch and sign-out', () async {
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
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
      final GetTokenResult first = await provider.getAccessToken(
        forceRefresh: false,
      );
      expect(first.claims['sub'], 'alice');
      final GetTokenResult refreshed = await provider.getAccessToken(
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
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
      auth.signIn('bob', emit: false);

      final Future<GetTokenResult> token = provider.getAccessToken(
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
