// #346 in Chrome, the cases of `jsAppIs` (moved here from
// firebase_auth_dart_platform with the code, #485; that package keeps the
// same cases for its auth instances): on the web the identity of an app is
// the JavaScript app of firebase_core_web (`getApp(name)`, compared with
// `===`) when the Dart core gives no stable object, and only when that
// JavaScript app is the app asked about: same name, API key and app id, a
// value the JavaScript options do not have counting as the empty string.
//
//   flutter test --platform chrome test/web/app_identity_web_test.dart
//
// firebase_core_web loads the JavaScript SDK of its pinned version from
// www.gstatic.com, as in an app: the run needs that host.

@TestOn('browser')
library;

import 'package:_flutterfire_app_binding/_flutterfire_app_binding.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_core_web/firebase_core_web.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/matchers.dart';
import 'support/js_apps_vm.dart'
    if (dart.library.js_interop) 'support/js_apps_web.dart';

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

class _App extends FirebaseAppPlatform {
  _App(super.name, super.options);
}

/// A core whose `app()` returns a new object at each call: it gives no
/// identity of its apps.
class _UnstableCore extends FirebasePlatform {
  final Map<String, FirebaseOptions> _options = <String, FirebaseOptions>{};

  void add(String name, FirebaseOptions options) => _options[name] = options;

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    final FirebaseOptions? options = _options[name];
    return options == null ? (throw noAppExists(name)) : _App(name, options);
  }
}

final FirebaseCoreWeb _webCore = FirebaseCoreWeb();
int _names = 0;

String fresh(String tag) => 'binding-$tag-${++_names}';

AppIdentity identityOf(String name, FirebaseOptions options) => AppIdentity.of(
  name,
  options,
  plugin: testPlugin,
  package: 'the_package',
  made: 'a thing',
);

/// An unstable core is asked from now on, and has an app of [name] with
/// [options].
void useUnstableCore(String name, [FirebaseOptions options = k1]) {
  FirebasePlatform.instance = _UnstableCore()..add(name, options);
}

void main() {
  setUpAll(() async {
    // The first app loads the JavaScript SDK.
    final FirebaseAppPlatform warmUp = await _webCore.initializeApp(
      name: 'binding-load',
      options: k1,
    );
    expect(hasJsSdk, isTrue);
    await warmUp.delete();
  });
  setUp(() => FirebasePlatform.instance = _webCore);

  test('firebase_core_web: the JavaScript app is the identity, until it is '
      'deleted; the next app of the name is another one', () async {
    final String name = fresh('web');
    final FirebaseAppPlatform a1 = await _webCore.initializeApp(
      name: name,
      options: k1,
    );
    expect(
      identical(_webCore.app(name), _webCore.app(name)),
      isFalse,
      reason: 'the Dart object is new at each call',
    );
    final AppIdentity identity = identityOf(name, k1);
    expect(identity.isCurrent, isTrue);
    await a1.delete();
    expect(identity.isCurrent, isFalse);
    final FirebaseAppPlatform a2 = await _webCore.initializeApp(
      name: name,
      options: k1,
    );
    addTearDown(() => a2.delete().catchError((Object _) {}));
    expect(identity.isCurrent, isFalse, reason: 'for good');
    expect(identityOf(name, k1).isCurrent, isTrue);
  });

  // Not asked between the delete and the next app: only the comparison of the
  // JavaScript apps (`===`) can tell that the app of the name is another one.
  test('firebase_core_web: an identity that is first asked after its app was '
      'deleted and made again with the same options is not current', () async {
    final String name = fresh('web-again');
    final FirebaseAppPlatform a1 = await _webCore.initializeApp(
      name: name,
      options: k1,
    );
    final AppIdentity identity = identityOf(name, k1);
    await a1.delete();
    final FirebaseAppPlatform a2 = await _webCore.initializeApp(
      name: name,
      options: k1,
    );
    addTearDown(() => a2.delete().catchError((Object _) {}));
    expect(identity.isCurrent, isFalse);
    expect(identityOf(name, k1).isCurrent, isTrue);
  });

  group('a core that gives no identity of its apps', () {
    test('no JavaScript app of the name: refused', () {
      final String name = fresh('w1');
      useUnstableCore(name);
      expect(() => identityOf(name, k1), throwsUnsupportedCore);
    });

    test('no app of the name in the core: no-app', () {
      final String name = fresh('w2');
      useUnstableCore(fresh('another'));
      expect(() => identityOf(name, k1), throwsNoApp);
    });

    test('a JavaScript app of the name with other options is not its '
        'identity: refused', () async {
      final String name = fresh('w3');
      final FirebaseAppPlatform js = await _webCore.initializeApp(
        name: name,
        options: k2,
      );
      addTearDown(() => js.delete().catchError((Object _) {}));
      useUnstableCore(name);
      expect(() => identityOf(name, k1), throwsUnsupportedCore);
    });

    // k1 of the fake core against a JavaScript app that differs from it in
    // one of the two fields the web compares.
    const Map<String, FirebaseOptions> oneField = <String, FirebaseOptions>{
      'another API key': FirebaseOptions(
        apiKey: 'k2',
        appId: '1:1:web:1',
        messagingSenderId: '1',
        projectId: 'demo-k1',
      ),
      'another app id': FirebaseOptions(
        apiKey: 'k1',
        appId: '1:2:web:2',
        messagingSenderId: '1',
        projectId: 'demo-k1',
      ),
    };
    for (final MapEntry<String, FirebaseOptions> other in oneField.entries) {
      test('a JavaScript app of the name with ${other.key} only: '
          'refused', () async {
        final String name = fresh('w5');
        final FirebaseAppPlatform js = await _webCore.initializeApp(
          name: name,
          options: other.value,
        );
        addTearDown(() => js.delete().catchError((Object _) {}));
        useUnstableCore(name);
        expect(() => identityOf(name, k1), throwsUnsupportedCore);
      });
    }

    for (final String missing in <String>['apiKey', 'appId']) {
      test('a JavaScript app of the name without $missing is not the app '
          'that has one: refused', () {
        final String name = fresh('w6');
        jsInitializeApp(
          name,
          <String, String>{
            'apiKey': k1.apiKey,
            'appId': k1.appId,
            'projectId': k1.projectId,
          }..remove(missing),
        );
        addTearDown(
          () => _webCore.app(name).delete().catchError((Object _) {}),
        );
        useUnstableCore(name);
        expect(() => identityOf(name, k1), throwsUnsupportedCore);
      });
    }

    test('a JavaScript app of the name with the same API key and app id is '
        'its identity, and ends with it', () async {
      final String name = fresh('w3b');
      final FirebaseAppPlatform js = await _webCore.initializeApp(
        name: name,
        options: const FirebaseOptions(
          apiKey: 'k1',
          appId: '1:1:web:1',
          messagingSenderId: '1',
          projectId: 'other',
        ),
      );
      addTearDown(() => js.delete().catchError((Object _) {}));
      useUnstableCore(name);
      final AppIdentity identity = identityOf(name, k1);
      expect(identity.isCurrent, isTrue);
      await js.delete();
      expect(identity.isCurrent, isFalse);
      expect(() => identityOf(name, k1), throwsUnsupportedCore);
    });

    test('the JavaScript app deleted and made again with the same options, '
        'and the identity first asked then: not current', () async {
      final String name = fresh('w3c');
      final FirebaseAppPlatform js1 = await _webCore.initializeApp(
        name: name,
        options: k1,
      );
      useUnstableCore(name);
      final AppIdentity identity = identityOf(name, k1);
      await js1.delete();
      final FirebaseAppPlatform js2 = await _webCore.initializeApp(
        name: name,
        options: k1,
      );
      addTearDown(() => js2.delete().catchError((Object _) {}));
      expect(identity.isCurrent, isFalse);
      expect(identityOf(name, k1).isCurrent, isTrue);
    });
  });

  group('G2 a JavaScript app the page made from a config without a '
      'field', () {
    for (final String missing in <String>['apiKey', 'appId']) {
      test('without $missing: firebase_core_web reads it as empty, and the '
          'JavaScript app is its identity', () async {
        final String name = fresh('wa');
        jsInitializeApp(
          name,
          <String, String>{
            'apiKey': k1.apiKey,
            'appId': k1.appId,
            'projectId': k1.projectId,
          }..remove(missing),
        );
        final FirebaseAppPlatform app = _webCore.app(name);
        addTearDown(() => app.delete().catchError((Object _) {}));
        expect(
          missing == 'apiKey' ? app.options.apiKey : app.options.appId,
          isEmpty,
        );
        final AppIdentity identity = identityOf(name, app.options);
        expect(identity.isCurrent, isTrue);
        await app.delete();
        expect(identity.isCurrent, isFalse);
      });
    }
  });
}
