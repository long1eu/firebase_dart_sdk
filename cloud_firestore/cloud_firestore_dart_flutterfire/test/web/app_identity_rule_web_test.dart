// #485 in Chrome, case B5 of the design note of 2026-12-17: the identity of the app of a provider is the
// JavaScript app of its name only when that app is the same app, compared by name, API key and app id. A
// firebase_core that gives no stable object of its own, next to a JavaScript app of the name that another core
// made with other options, gives no identity: the provider is not made.
//
//   flutter test --platform chrome test/web/app_identity_rule_web_test.dart
//
// firebase_core_web loads the JS SDK of its pinned version from www.gstatic.com, as in an app: the run needs
// that host. Real firebase_core, firebase_core_web (the JavaScript apps), firebase_auth and the provider; the
// fakes are the core without identity and NamedAuth, a firebase_auth platform that keeps its user by app name.

@TestOn('browser')
library;

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart'
    show FirebaseAuthPlatform;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_core_web/firebase_core_web.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/cores.dart';
import '../support/harness.dart';
import '../support/named_auth.dart';
import 'support/web_setup_vm.dart'
    if (dart.library.js_interop) 'support/web_setup_web.dart';

final FirebaseCoreWeb _webCore = FirebaseCoreWeb();
int _names = 0;

String fresh(String tag) => 'web-rule-$tag-${++_names}';

final Matcher isUnsupportedCore = isA<FirebaseException>()
    .having((FirebaseException e) => e.code, 'code', 'unsupported-core')
    .having(
      (FirebaseException e) => e.plugin,
      'plugin',
      'cloud_firestore_dart_flutterfire',
    );

void main() {
  setUpAll(() async {
    FirebaseAuthPlatform.instance = NamedAuth();
    // The first app loads the JS SDK.
    useCore(_webCore);
    final FirebaseApp warmUp = await make('web-rule-warm-up');
    await warmUp.delete();
  });
  tearDown(() => useCore(_webCore));

  /// An app of [name] with [optionsA] on a core without identity, signed in, next to whatever JavaScript app of
  /// the name there is; returns its FirebaseAuth.
  Future<FirebaseAuth> fakeCoreApp(String name) async {
    useCore(NoIdentityCore());
    final FirebaseApp app = await make(name);
    final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
    NamedAuth.signIn(name, 'u1');
    return auth;
  }

  // optionsA of the fake core against a JavaScript app that differs from it in one of the two fields the web
  // compares.
  final Map<String, FirebaseOptions> oneField = <String, FirebaseOptions>{
    'another API key': FirebaseOptions(
      apiKey: 'another-key',
      appId: optionsA.appId,
      messagingSenderId: optionsA.messagingSenderId,
      projectId: optionsA.projectId,
    ),
    'another app id': FirebaseOptions(
      apiKey: optionsA.apiKey,
      appId: '1:9:web:other',
      messagingSenderId: optionsA.messagingSenderId,
      projectId: optionsA.projectId,
    ),
  };
  for (final MapEntry<String, FirebaseOptions> other in oneField.entries) {
    test('B5 a core without identity next to a JavaScript app of the name '
        'with ${other.key} only: unsupported-core, the FirebaseAuth not '
        'asked', () async {
      final String name = fresh('b5');
      final FirebaseAppPlatform js = await _webCore.initializeApp(
        name: name,
        options: other.value,
      );
      addTearDown(() => js.delete().catchError((Object _) {}));
      final FirebaseAuth auth = await fakeCoreApp(name);
      final int askedBefore = NamedAuth.asked;
      FlutterFireAuthTokenProvider? made;
      Object? refused;
      try {
        made = FlutterFireAuthTokenProvider(auth);
      } on Object catch (error) {
        refused = error;
      }
      final int askedAfter = NamedAuth.asked;
      // The JavaScript app of the name ends; the app of the fake core is still there with its user.
      await js.delete();
      await pump();
      if (made != null) {
        expect(
          made.uid,
          isNot('u1'),
          reason: 'bound to the JavaScript app of another app, and serving',
        );
      }
      expect(refused, isUnsupportedCore);
      expect(askedAfter, askedBefore);
    });
  }

  test('B5 a core without identity and no JavaScript app of the name: '
      'unsupported-core', () async {
    final FirebaseAuth auth = await fakeCoreApp(fresh('b5-none'));
    final int askedBefore = NamedAuth.asked;
    expect(
      () => FlutterFireAuthTokenProvider(auth),
      throwsA(isUnsupportedCore),
    );
    expect(NamedAuth.asked, askedBefore);
  });

  test('B5 control: a JavaScript app of the name with the same API key and '
      'app id is the identity; the provider serves, and ends with that '
      'app', () async {
    final String name = fresh('b5-same');
    final FirebaseAppPlatform js = await _webCore.initializeApp(
      name: name,
      options: FirebaseOptions(
        apiKey: optionsA.apiKey,
        appId: optionsA.appId,
        messagingSenderId: optionsA.messagingSenderId,
        projectId: 'another-project',
      ),
    );
    addTearDown(() => js.delete().catchError((Object _) {}));
    final FirebaseAuth auth = await fakeCoreApp(name);
    final FlutterFireAuthTokenProvider provider = FlutterFireAuthTokenProvider(
      auth,
    );
    await pump();
    expect(provider.isClosed, isFalse);
    expect(provider.uid, 'u1');
    expect(await tokenOf(provider), 'u1');
    await js.delete();
    await pump();
    expect(provider.uid, isNull);
    expect(provider.isClosed, isTrue);
  });

  test('B5 control: a JavaScript app the page made without an app id, next '
      'to an app of the name whose app id is empty: the missing value '
      'counts as empty, a provider', () async {
    final String name = fresh('b5-empty');
    jsInitializeApp(name, <String, String>{
      'apiKey': optionsA.apiKey,
      'projectId': optionsA.projectId,
    });
    addTearDown(() => _webCore.app(name).delete().catchError((Object _) {}));
    useCore(NoIdentityCore());
    final FirebaseApp app = await make(
      name,
      FirebaseOptions(
        apiKey: optionsA.apiKey,
        appId: '',
        messagingSenderId: optionsA.messagingSenderId,
        projectId: optionsA.projectId,
      ),
    );
    NamedAuth.signIn(name, 'u1');
    final FlutterFireAuthTokenProvider provider = FlutterFireAuthTokenProvider(
      FirebaseAuth.instanceFor(app: app),
    );
    await pump();
    expect(provider.isClosed, isFalse);
    expect(provider.uid, 'u1');
    await provider.dispose();
  });
}
