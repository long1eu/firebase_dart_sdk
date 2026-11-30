// What a FirebaseAuth, a User and an authStateChanges subscription held from
// one incarnation of a FlutterFire app show in the next incarnation of the
// same name (design note "auth window instance", 2026-11-30, section 2b and
// test 6b). The rule: a held object never shows the user of a later
// incarnation. firebase_auth 7.x drives the package as an app would, against
// the fake Identity Toolkit, on a core that knows nothing of
// firebase_app_dart and whose delete can be held (window_core.dart).
//
// Each test prints what every held object returned, so that a failure shows
// the observed values.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show InMemoryAuthStorage;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_backend.dart';
import 'window_core.dart';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-held',
);

const String _u1 = 'u1@example.com';
const String _u2 = 'u2@example.com';

/// The uid the fake backend gives the account of [email].
String _uidOf(String email) => 'uid-of-$email';

/// The `sub` claim of [token].
String _subOf(String token) {
  final Object? claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))),
  );
  return (claims! as Map<String, Object?>)['sub']! as String;
}

/// What [read] returns, or what it throws, as text.
Future<String> _observe(FutureOr<Object?> Function() read) async {
  try {
    final Object? value = await read();
    return value == null ? 'null' : '$value';
  } on FirebaseException catch (e) {
    return 'threw ${e.code}';
  } on TimeoutException {
    return 'no event within 2s';
  } on Object catch (e) {
    return 'threw ${e.runtimeType}';
  }
}

/// What [auth] shows on fresh calls: its current user, the first event of a
/// new authStateChanges(), and the subject of the current user's ID token.
Future<Map<String, String>> _freshCalls(String label, FirebaseAuth auth) async {
  return <String, String>{
    '$label.currentUser.uid': await _observe(() => auth.currentUser?.uid),
    '$label.currentUser.email': await _observe(() => auth.currentUser?.email),
    '$label.authStateChanges().first': await _observe(
      () => auth
          .authStateChanges()
          .first
          .timeout(const Duration(seconds: 2))
          .then((User? user) => user?.uid),
    ),
    '$label.currentUser.getIdToken() sub': await _observe(() async {
      final String? token = await auth.currentUser?.getIdToken();
      return token == null ? null : _subOf(token);
    }),
  };
}

/// What a [user] held from an earlier incarnation gives.
Future<Map<String, String>> _heldUser(String label, User user) async {
  return <String, String>{
    '$label.uid': await _observe(() => user.uid),
    '$label.email': await _observe(() => user.email),
    '$label.getIdToken() sub': await _observe(() async {
      final String? token = await user.getIdToken();
      return token == null ? null : _subOf(token);
    }),
    '$label.getIdTokenResult() sub': await _observe(
      () async => (await user.getIdTokenResult()).claims?['sub'],
    ),
  };
}

/// Listens to [stream], recording each event as a uid, `null`, an error or
/// `done`.
List<String> _record(Stream<User?> stream) {
  final List<String> events = <String>[];
  stream.listen(
    (User? user) => events.add(user?.uid ?? 'null'),
    onError: (Object e) =>
        events.add('error ${e is FirebaseException ? e.code : e.runtimeType}'),
    onDone: () => events.add('done'),
  );
  return events;
}

/// The entries of [observed] that show [email]'s user: its uid, its email or
/// a token for it.
List<String> _showing(Map<String, String> observed, String email) => <String>[
  for (final MapEntry<String, String> entry in observed.entries)
    if (entry.value.contains(_uidOf(email)) || entry.value == email)
      '${entry.key} = ${entry.value}',
];

void _print(String name, Map<String, String> observed) {
  // ignore: avoid_print
  print('--- $name');
  for (final MapEntry<String, String> entry in observed.entries) {
    // ignore: avoid_print
    print('  ${entry.key}: ${entry.value}');
  }
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  final WindowCore core = WindowCore();
  final FakeBackend backend = FakeBackend();

  setUpAll(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseAuthDart.use(
      httpClient: backend.client,
      useDartCore: false,
      // A storage for each instance: no incarnation restores the user of an
      // earlier one from storage, so a user that shows up came through the
      // instance.
      storageFor: (FirebaseApp app) => InMemoryAuthStorage(),
    );
    FirebasePlatform.instance = core;
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  tearDown(() async {
    for (final FirebaseApp app in Firebase.apps.toList()) {
      await app.delete();
    }
    expect(backend.unhandled, isEmpty);
  });

  test(
    '6b: a FirebaseAuth used in n#1 (FA1), its User and its '
    'authStateChanges subscription never show the user signed in to n#2',
    () async {
      const String name = 'held-6b';
      final FirebaseApp first = await Firebase.initializeApp(
        name: name,
        options: _options,
      );
      final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: first);
      await fa1.createUserWithEmailAndPassword(email: _u1, password: 'p');
      final User user1 = fa1.currentUser!;
      expect(user1.uid, _uidOf(_u1));
      final List<String> events = _record(fa1.authStateChanges());
      await _settle();

      await first.delete();

      final FirebaseApp second = await Firebase.initializeApp(
        name: name,
        options: _options,
      );
      final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: second);
      await fa2.setPersistence(Persistence.NONE);
      await fa2.createUserWithEmailAndPassword(email: _u2, password: 'p');
      await _settle();

      final Map<String, String> observed = <String, String>{
        'n#2 FirebaseAuth is FA1': '${identical(fa1, fa2)}',
        'n#2 currentUser.uid': '${fa2.currentUser?.uid}',
        ...await _freshCalls('FA1', fa1),
        ...await _heldUser('held User', user1),
        'held subscription events': events.join(', '),
      };
      await _settle();
      observed['held subscription events'] = events.join(', ');
      _print('6b', observed);

      expect(_showing(observed..remove('n#2 currentUser.uid'), _u2), isEmpty);
    },
  );

  test('6b twin: a FirebaseAuth created in the delete window of n#1 (FA_w) '
      'never shows the user signed in to n#2, in n#3', () async {
    const String name = 'held-window';
    final FirebaseApp first = await Firebase.initializeApp(
      name: name,
      options: _options,
    );
    final ({Future<void> deleting, void Function() release}) window = await core
        .startDelete(first);
    final FirebaseAuth faW = FirebaseAuth.instanceFor(app: first);
    final String inWindow = await _observe(() => faW.currentUser?.uid);
    window.release();
    await window.deleting;

    final FirebaseApp second = await Firebase.initializeApp(
      name: name,
      options: _options,
    );
    final FirebaseAuth auth2 = FirebaseAuth.instanceFor(app: second);
    final bool secondIsW = identical(auth2, faW);
    await auth2.setPersistence(Persistence.NONE);
    await auth2.createUserWithEmailAndPassword(email: _u2, password: 'p');
    final Map<String, String> inSecond = await _freshCalls('n#2: FA_w', faW);
    await second.delete();

    final FirebaseApp third = await Firebase.initializeApp(
      name: name,
      options: _options,
    );
    final FirebaseAuth auth3 = FirebaseAuth.instanceFor(app: third);
    final Map<String, String> inThird = <String, String>{
      'n#3 FirebaseAuth is FA_w': '${identical(auth3, faW)}',
      ...await _freshCalls('n#3: FA_w', faW),
    };
    _print('FA_w', <String, String>{
      'window: FA_w.currentUser.uid': inWindow,
      'n#2 FirebaseAuth is FA_w': '$secondIsW',
      ...inSecond,
      ...inThird,
    });

    expect(_showing(inThird, _u2), isEmpty);
  });

  test(
    '6b twin: a FirebaseAuth created in n#1 but never used there never shows '
    'the user signed in to n#2',
    () async {
      const String name = 'held-unused';
      final FirebaseApp first = await Firebase.initializeApp(
        name: name,
        options: _options,
      );
      final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: first);

      await first.delete();

      final FirebaseApp second = await Firebase.initializeApp(
        name: name,
        options: _options,
      );
      final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: second);
      await fa2.setPersistence(Persistence.NONE);
      await fa2.createUserWithEmailAndPassword(email: _u2, password: 'p');

      final Map<String, String> observed = <String, String>{
        'n#2 FirebaseAuth is FA1': '${identical(fa1, fa2)}',
        ...await _freshCalls('FA1', fa1),
      };
      _print('unused FA1', observed);

      expect(_showing(observed, _u2), isEmpty);
    },
    skip:
        'Known residual (design 2b): an FA1 never used in n#1 never handed its '
        'wrapper to this package, so it cannot be told from n#2 here; '
        'firebase_auth re-resolves the delegate after _dispose. Upstream '
        'FlutterFire issue.',
  );
}
