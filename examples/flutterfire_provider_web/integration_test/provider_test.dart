// FlutterFireAuthTokenProvider in Chrome, against the real firebase_auth_web plugin and the Auth emulator.
//
// See README.md for how to run it. Every line that starts with "[provider-web]" is evidence for the report:
// what the plugin and the provider did, in order.

import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart'
    show AuthTokenChange, FirebaseNoSignedInUserException;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const String _projectId = 'demo-provider-web';
const String _authHost = String.fromEnvironment(
  'AUTH_HOST',
  defaultValue: '127.0.0.1',
);
const int _authPort = int.fromEnvironment('AUTH_PORT', defaultValue: 9099);

/// Makes the app names and the e-mail addresses of this run unique, so that a stored session or an account of
/// an earlier run plays no part.
final String _run = DateTime.now().millisecondsSinceEpoch.toString();

/// The evidence lines. On the web-server device the prints of the page stay in the browser, so the lines also
/// go to the driver as the report data, which test_driver/integration_test.dart prints.
final List<String> _lines = <String>[];

void _log(String message) {
  _lines.add(message);
  IntegrationTestWidgetsFlutterBinding.instance.reportData = <String, Object?>{
    'log': _lines,
  };
  // ignore: avoid_print
  print('[provider-web] $message');
}

/// The Auth emulator writes `iat` in seconds, and the JS SDK only reports a refreshed token that differs from
/// the last one: a refresh in the same second as the sign-in brings no idTokenChanges event.
Future<void> _nextSecond() =>
    Future<void>.delayed(const Duration(milliseconds: 1100));

Future<(FirebaseApp, FirebaseAuth)> _openApp(String name) async {
  final FirebaseApp app = await Firebase.initializeApp(
    name: name,
    options: const FirebaseOptions(
      apiKey: 'demo-api-key',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: _projectId,
    ),
  );
  final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
  await auth.useAuthEmulator(_authHost, _authPort);
  return (app, auth);
}

String _email(String tag) => '$tag-$_run@example.com';
const String _password = 'secret-password';

/// Creates the account [tag] and signs it in; returns its uid.
Future<String> _createUser(FirebaseAuth auth, String tag) async {
  final UserCredential credential = await auth.createUserWithEmailAndPassword(
    email: _email(tag),
    password: _password,
  );
  return credential.user!.uid;
}

/// The `sub` claim of a JWT.
String? _subOf(String token) {
  final List<String> parts = token.split('.');
  if (parts.length != 3) {
    return null;
  }
  final Object? claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
  );
  return claims is Map<String, Object?> ? claims['sub'] as String? : null;
}

Future<void> _until(
  bool Function() condition,
  String what, {
  Duration timeout = const Duration(seconds: 10),
  WidgetTester? pumping,
}) async {
  final Stopwatch stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > timeout) {
      _log('TIMEOUT waiting for: $what');
      fail('Timed out waiting for: $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await pumping?.pump();
  }
}

/// Lets the `async*` streams of the plugin get past their first `yield` and listen to their controller.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 200));

Future<String> _tokenOf(
  FlutterFireAuthTokenProvider provider, {
  bool forceRefresh = false,
}) async => (await provider.getAccessToken(forceRefresh: forceRefresh)).token;

/// Records the events of [provider.onTokenChanged] and whether it ended.
class _Events {
  _Events(FlutterFireAuthTokenProvider provider) {
    provider.onTokenChanged.listen(
      (AuthTokenChange change) =>
          tokens.add(change.token.isEmpty ? 'signed-out' : 'changed'),
      onError: (Object error) => tokens.add('error: $error'),
      onDone: () => done = true,
    );
  }

  final List<String> tokens = <String>[];
  bool done = false;
}

/// After a spurious end of `idTokenChanges()`: the provider still follows [auth] (refresh, sign-out, sign-in).
Future<void> _expectStillFollows(
  FirebaseAuth auth,
  FlutterFireAuthTokenProvider provider,
  _Events events,
  String uid,
  String email,
) async {
  expect(provider.isClosed, isFalse);
  expect(provider.uid, uid);
  final String token = await _tokenOf(provider);
  expect(_subOf(token), uid);
  _log('after the end: isClosed=false, uid=$uid, token sub=${_subOf(token)}');

  // A refresh by the plugin reaches the provider: it listens to the plugin again.
  final int before = events.tokens.length;
  await _nextSecond();
  await auth.currentUser!.getIdToken(true);
  await _until(() => events.tokens.length > before, 'the refresh event');
  _log(
    'refresh after the end: onTokenChanged ${events.tokens.sublist(before)}',
  );

  await auth.signOut();
  await _until(() => provider.uid == null, 'the sign-out event');
  await expectLater(
    provider.getAccessToken(forceRefresh: false),
    throwsA(isA<FirebaseNoSignedInUserException>()),
  );
  _log(
    'sign-out after the end: uid=null, getAccessToken throws FirebaseNoSignedInUserException',
  );

  await auth.signInWithEmailAndPassword(email: email, password: _password);
  await provider.waitForCurrentUser();
  expect(provider.uid, uid);
  final String again = await _tokenOf(provider);
  expect(_subOf(again), uid);
  _log(
    'sign-in after the end: uid=$uid, token sub=${_subOf(again)}, events ${events.tokens}',
  );
  expect(provider.isClosed, isFalse);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Scenario 1 runs last: run first, flutter_test reported "A SemanticsHandle was active at the end of the
  // test" for its two tests (a known leak of the web engine, https://github.com/flutter/flutter/issues/121640),
  // and that report hid their real failure.

  /// Scenarios 2 and 3: the app of [oldProvider] is deleted and created again under the same name; the user of
  /// the new app is [sameUser] or another one.
  Future<void> deleteAndRecreate({required bool sameUser}) async {
    final String tag = sameUser ? 's3' : 's2';
    final String name = '$tag-$_run';
    final (FirebaseApp app1, FirebaseAuth auth1) = await _openApp(name);
    final String uidA = await _createUser(auth1, '$tag-a');
    final FlutterFireAuthTokenProvider old = FlutterFireAuthTokenProvider(
      auth1,
    );
    final _Events oldEvents = _Events(old);
    await old.ready;
    expect(old.uid, uidA);
    expect(_subOf(await _tokenOf(old)), uidA);
    _log('$tag: old provider on app "$name" serves user A=$uidA');

    await app1.delete();
    _log('$tag: app1 deleted; old provider events so far ${oldEvents.tokens}');

    final (FirebaseApp app2, FirebaseAuth auth2) = await _openApp(name);
    _log(
      '$tag: app2 created under the same name; identical(auth1, auth2)=${identical(auth1, auth2)}',
    );
    expect(identical(auth1, auth2), isFalse);

    final List<String?> authStates = <String?>[];
    final StreamSubscription<User?> authStateSub = auth2
        .authStateChanges()
        .listen((User? user) => authStates.add(user?.uid));
    await _until(
      () => authStates.isNotEmpty,
      'the first authStateChanges event of app2',
    );
    _log(
      '$tag: app2 starts with user ${authStates.first} (restored from the stored session of "$name")',
    );

    final String uidB;
    if (sameUser) {
      if (auth2.currentUser?.uid != uidA) {
        await auth2.signInWithEmailAndPassword(
          email: _email('$tag-a'),
          password: _password,
        );
      }
      uidB = uidA;
    } else {
      if (auth2.currentUser != null) {
        await auth2.signOut();
        await _until(() => authStates.last == null, 'the sign-out on app2');
      }
      uidB = await _createUser(auth2, '$tag-b');
    }
    await _until(
      () => authStates.last == uidB,
      'authStateChanges of app2 with ${sameUser ? 'A' : 'B'}',
    );
    final FlutterFireAuthTokenProvider fresh = FlutterFireAuthTokenProvider(
      auth2,
    );
    await fresh.ready;
    await fresh.waitForCurrentUser();
    expect(fresh.uid, uidB);
    expect(_subOf(await _tokenOf(fresh)), uidB);
    _log(
      '$tag: app2 signed in as ${sameUser ? 'A' : 'B'}=$uidB; new provider serves it',
    );

    // The old provider, asked after the new app has its user: never a token. getAccessToken is asked first, as
    // Firestore would.
    // The first call closes the provider, which drops its subscription without a cancel: errors that reach
    // the zone all the same (the cancel handlers of the plugin) are recorded.
    Object? error;
    final List<Object> zoneErrors = <Object>[];
    await runZonedGuarded<Future<void>>(() async {
      try {
        final String token = await _tokenOf(old);
        fail('The old provider returned a token with sub ${_subOf(token)}');
      } on Object catch (e) {
        error = e;
      }
      await _settle();
    }, (Object e, StackTrace stackTrace) => zoneErrors.add(e));
    _log('$tag: old.getAccessToken -> ${error.runtimeType}: $error');
    _log('$tag: errors in the zone of that call: $zoneErrors');
    expect(error, isA<FlutterFireAuthProviderClosedError>());
    expect(old.uid, isNull);
    expect(old.isClosed, isTrue);
    await expectLater(
      old.waitForCurrentUser(),
      throwsA(isA<FlutterFireAuthProviderClosedError>()),
    );
    await expectLater(
      old.getAccessToken(forceRefresh: true),
      throwsA(isA<FlutterFireAuthProviderClosedError>()),
    );
    await _until(
      () => oldEvents.done,
      'the end of onTokenChanged of the old provider',
    );
    _log(
      '$tag: old provider: uid=null, isClosed=true, waitForCurrentUser and getAccessToken(true) throw '
      'FlutterFireAuthProviderClosedError; onTokenChanged ${oldEvents.tokens} then done',
    );

    // The new app was not cut off its streams: its listener and its provider follow the next changes.
    await auth2.signOut();
    await _until(
      () => authStates.last == null,
      'authStateChanges of app2: sign-out after the old provider was asked',
    );
    await _until(() => fresh.uid == null, 'the new provider: sign-out');
    final String uidC = await _createUser(auth2, '$tag-c');
    await _until(
      () => authStates.last == uidC,
      'authStateChanges of app2: user C',
    );
    await fresh.waitForCurrentUser();
    expect(fresh.uid, uidC);
    expect(_subOf(await _tokenOf(fresh)), uidC);
    _log(
      '$tag: after the old provider was asked, app2 authStateChanges $authStates; new provider follows C=$uidC',
    );

    await authStateSub.cancel();
    await fresh.dispose();
    await old.dispose();
    await auth2.signOut();
    await app2.delete();
  }

  testWidgets('2. delete and recreate under the same name, another user', (
    WidgetTester tester,
  ) async {
    await deleteAndRecreate(sameUser: false);
  });

  testWidgets('3. delete and recreate under the same name, the same user', (
    WidgetTester tester,
  ) async {
    await deleteAndRecreate(sameUser: true);
  });

  testWidgets('4. sign-in, refresh, switch of users, sign-out', (
    WidgetTester tester,
  ) async {
    final (FirebaseApp app, FirebaseAuth auth) = await _openApp('s4-$_run');
    final FlutterFireAuthTokenProvider provider = FlutterFireAuthTokenProvider(
      auth,
    );
    final _Events events = _Events(provider);
    await provider.ready;
    expect(provider.uid, isNull);
    await expectLater(
      provider.getAccessToken(forceRefresh: false),
      throwsA(isA<FirebaseNoSignedInUserException>()),
    );

    final String uidA = await _createUser(auth, 's4-a');
    await provider.waitForCurrentUser();
    expect(provider.uid, uidA);
    final String tokenA = await _tokenOf(provider);
    expect(_subOf(tokenA), uidA);
    _log('4: sign-in A=$uidA, token sub=${_subOf(tokenA)}');

    final int before = events.tokens.length;
    await _nextSecond();
    final String refreshed = await _tokenOf(provider, forceRefresh: true);
    _log('4: forced refresh gave a new token string: ${refreshed != tokenA}');
    expect(_subOf(refreshed), uidA);
    await _until(() => events.tokens.length > before, 'the refresh event');
    expect(provider.uid, uidA);
    _log(
      '4: refresh, token sub=${_subOf(refreshed)}, events ${events.tokens.sublist(before)}',
    );

    // A switch without a sign-out in between.
    await auth.signInAnonymously();
    final String uidB = auth.currentUser!.uid;
    await provider.waitForCurrentUser();
    expect(provider.uid, uidB);
    final String tokenB = await _tokenOf(provider);
    expect(_subOf(tokenB), uidB);
    _log('4: switch to B=$uidB, token sub=${_subOf(tokenB)}');

    await auth.signOut();
    await provider.waitForCurrentUser();
    expect(provider.uid, isNull);
    await expectLater(
      provider.getAccessToken(forceRefresh: false),
      throwsA(isA<FirebaseNoSignedInUserException>()),
    );
    expect(provider.isClosed, isFalse);
    _log('4: sign-out, uid=null; onTokenChanged ${events.tokens}');
    expect(events.tokens.first, 'changed');
    expect(events.tokens.last, 'signed-out');

    await provider.dispose();
    await app.delete();
  });

  for (final bool disposeFirst in <bool>[false, true]) {
    final String s5 = disposeFirst ? 's5b' : 's5';
    testWidgets(
      disposeFirst
          ? '5b. the old provider, disposed first thing after a recreate, leaves the new app on its streams'
          : '5. the old provider, asked after a recreate, leaves the new app on its streams',
      (WidgetTester tester) async {
        // firebase_auth_web 6.4.0 keeps its stream controllers in static maps keyed by the app NAME, and the
        // onCancel handlers of the old FirebaseAuthWeb look them up by that name. After a userChanges listener
        // of the old app cancelled (as a disposed StreamBuilder does), the old instance has _cancelUserStream
        // set. If the old provider cancelled its idTokenChanges subscription then, that onCancel could close the
        // controllers of the NEW app of the same name. The provider drops the subscription instead, whether the
        // first call after the recreate is a read (5) or dispose() (5b).
        final String name = '$s5-$_run';
        final (FirebaseApp app1, FirebaseAuth auth1) = await _openApp(name);
        final String uidA = await _createUser(auth1, '$s5-a');
        final FlutterFireAuthTokenProvider old = FlutterFireAuthTokenProvider(
          auth1,
        );
        await old.ready;
        expect(old.uid, uidA);

        final List<String?> oldUserEvents = <String?>[];
        final StreamSubscription<User?> oldUserSub = auth1.userChanges().listen(
          (User? user) => oldUserEvents.add(user?.uid),
        );
        await _until(() => oldUserEvents.isNotEmpty, 'userChanges of app1');
        await _settle();
        await oldUserSub.cancel();
        _log('$s5: a userChanges listener of app1 was added and cancelled');

        await app1.delete();
        final (FirebaseApp app2, FirebaseAuth auth2) = await _openApp(name);
        if (auth2.currentUser != null) {
          await auth2.signOut();
        }

        final List<String?> userEvents = <String?>[];
        final List<String?> idTokenEvents = <String?>[];
        bool userDone = false;
        bool idTokenDone = false;
        final StreamSubscription<User?> userSub = auth2.userChanges().listen(
          (User? user) => userEvents.add(user?.uid),
          onDone: () => userDone = true,
        );
        final StreamSubscription<User?> idTokenSub = auth2
            .idTokenChanges()
            .listen(
              (User? user) => idTokenEvents.add(user?.uid),
              onDone: () => idTokenDone = true,
            );
        await _until(
          () => userEvents.isNotEmpty && idTokenEvents.isNotEmpty,
          'the first events of app2',
        );
        await _settle();

        // The first call on the old provider: it sees the replacement and drops its subscription, without a
        // cancel.
        final List<Object> zoneErrors = <Object>[];
        await runZonedGuarded<Future<void>>(() async {
          if (disposeFirst) {
            await old.dispose();
          }
          expect(old.uid, isNull);
          expect(old.isClosed, isTrue);
          await _settle();
        }, (Object error, StackTrace stackTrace) => zoneErrors.add(error));
        _log(
          '$s5: old provider ${disposeFirst ? 'disposed' : 'asked'} (uid=null, isClosed=true); '
          'zone errors $zoneErrors; '
          'app2 userChanges done=$userDone, idTokenChanges done=$idTokenDone',
        );

        final String uidB = await _createUser(auth2, '$s5-b');
        await _settle();
        await auth2.signOut();
        await _settle();
        _log(
          '$s5: after sign-in B=$uidB and sign-out on app2: userChanges $userEvents (done=$userDone), '
          'idTokenChanges $idTokenEvents (done=$idTokenDone)',
        );

        expect(zoneErrors, isEmpty);
        expect(userDone, isFalse, reason: 'userChanges() of the new app ended');
        expect(
          idTokenDone,
          isFalse,
          reason: 'idTokenChanges() of the new app ended',
        );
        expect(userEvents, containsAllInOrder(<String?>[uidB, null]));
        expect(idTokenEvents, containsAllInOrder(<String?>[uidB, null]));

        await userSub.cancel();
        await idTokenSub.cancel();
        await old.dispose();
        await app2.delete();
      },
    );
  }

  group('1. a spurious end of idTokenChanges()', () {
    // firebase_auth_web 6.4.0 (_createStreamListener): when the idTokenChanges controller loses its last
    // listener while the userChanges controller of the app exists, it only sets _cancelIdTokenStream. The next
    // time the userChanges controller loses its last listener, its onCancel sees _cancelIdTokenStream and
    // closes the idTokenChanges controller, with every listener still on it: their streams end, with the app
    // alive and the user signed in. The provider must have joined the controller between the two cancels.

    testWidgets(
      'a StreamBuilder on idTokenChanges, then userChanges cancels',
      semanticsEnabled: false,
      (WidgetTester tester) async {
        final (FirebaseApp app, FirebaseAuth auth) = await _openApp(
          's1a-$_run',
        );
        final String uid = await _createUser(auth, 's1a');

        final List<String?> userEvents = <String?>[];
        final StreamSubscription<User?> userSub = auth.userChanges().listen(
          (User? user) => userEvents.add(user?.uid),
        );
        await _until(
          () => userEvents.isNotEmpty,
          'the first userChanges event',
        );
        await _settle();

        final List<String?> builderEvents = <String?>[];
        await tester.pumpWidget(
          StreamBuilder<User?>(
            stream: auth.idTokenChanges(),
            builder: (BuildContext context, AsyncSnapshot<User?> snapshot) {
              if (snapshot.connectionState != ConnectionState.waiting) {
                builderEvents.add(snapshot.data?.uid);
              }
              return const SizedBox();
            },
          ),
        );
        await _until(
          () => builderEvents.isNotEmpty,
          'the StreamBuilder event',
          pumping: tester,
        );
        await _settle();
        // Disposing the StreamBuilder cancels the last listener of the idTokenChanges controller.
        await tester.pumpWidget(const SizedBox());
        _log(
          '1a: StreamBuilder removed (idTokenChanges listener cancelled), builder saw $builderEvents',
        );

        final FlutterFireAuthTokenProvider provider =
            FlutterFireAuthTokenProvider(auth);
        final _Events events = _Events(provider);
        await provider.ready;
        expect(provider.uid, uid);
        bool witnessDone = false;
        final StreamSubscription<User?> witness = auth.idTokenChanges().listen(
          (_) {},
          onDone: () => witnessDone = true,
        );
        await _settle();

        await userSub.cancel();
        await _until(
          () => witnessDone,
          'the end of idTokenChanges() for a plain listener',
        );
        _log(
          '1a: userChanges cancelled -> the plugin ended idTokenChanges() (a plain listener got onDone)',
        );
        await _settle();

        await _expectStillFollows(auth, provider, events, uid, _email('s1a'));
        await witness.cancel();
        _log(
          '1a: disposing the provider (it holds the last idTokenChanges listener)',
        );
        await provider.dispose();
        await _settle();
        _log('1a: provider disposed');
        await auth.signOut();
        await app.delete();
      },
    );

    testWidgets('firstWhere on idTokenChanges, then userChanges cancels', (
      WidgetTester tester,
    ) async {
      final (FirebaseApp app, FirebaseAuth auth) = await _openApp('s1b-$_run');
      final List<String?> userEvents = <String?>[];
      final StreamSubscription<User?> userSub = auth.userChanges().listen(
        (User? user) => userEvents.add(user?.uid),
      );
      await _until(() => userEvents.isNotEmpty, 'the first userChanges event');
      await _settle();

      // Signed out: firstWhere skips the replay, listens to the controller, and cancels on the sign-in event.
      final Future<User?> signedIn = auth.idTokenChanges().firstWhere(
        (User? user) => user != null,
      );
      await _settle();
      final String uid = await _createUser(auth, 's1b');
      expect((await signedIn)!.uid, uid);
      _log(
        '1b: firstWhere completed with the sign-in and cancelled its idTokenChanges listener',
      );

      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
      final _Events events = _Events(provider);
      await provider.ready;
      expect(provider.uid, uid);
      bool witnessDone = false;
      final StreamSubscription<User?> witness = auth.idTokenChanges().listen(
        (_) {},
        onDone: () => witnessDone = true,
      );
      await _settle();

      await userSub.cancel();
      await _until(
        () => witnessDone,
        'the end of idTokenChanges() for a plain listener',
      );
      _log(
        '1b: userChanges cancelled -> the plugin ended idTokenChanges() (a plain listener got onDone)',
      );
      await _settle();

      await _expectStillFollows(auth, provider, events, uid, _email('s1b'));
      await witness.cancel();
      _log(
        '1b: disposing the provider (it holds the last idTokenChanges listener)',
      );
      await provider.dispose();
      await _settle();
      _log('1b: provider disposed');
      await auth.signOut();
      await app.delete();
    });
  });
}
