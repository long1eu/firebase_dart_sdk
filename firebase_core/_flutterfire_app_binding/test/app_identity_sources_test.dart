// #346, test N5 (moved here from firebase_auth_dart_platform with the code,
// #485): where the identity of an app comes from. The object of the
// Dart core first, then the JavaScript app; a source that throws or gives a
// new object at each call is passed over; with no source left the identity is
// refused. There is no identity that is always current.

@TestOn('vm')
library;

import 'package:_flutterfire_app_binding/_flutterfire_app_binding.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/matchers.dart';

/// A source of apps by name, as a test sets it.
class _Source {
  /// What the lookups return; a new object at each call when null.
  Object? app = Object();

  /// The lookups throw.
  bool throws = false;

  /// The lookups return null: no app.
  bool none = false;

  int lookups = 0;

  Object? lookup(String name) {
    lookups++;
    if (throws) {
      throw StateError('lookup');
    }
    if (none) {
      return null;
    }
    return app ?? Object();
  }

  /// Whether the app of this source is the app asked about; null throws.
  bool? isApp = true;

  int isAppCalls = 0;

  AppSource get source => (
    lookup: lookup,
    same: identical,
    isApp: (Object found, String name, FirebaseOptions options) {
      isAppCalls++;
      expect(name, 'n');
      expect(options, _options);
      return isApp ?? (throw StateError('isApp'));
    },
  );
}

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'k',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'p',
);

/// [AppIdentity.firstOf] and [AppIdentity.of] with the texts of a caller.
AppIdentity firstOf(
  String name,
  FirebaseOptions options,
  List<AppSource> sources,
) => AppIdentity.firstOf(
  name,
  options,
  sources,
  plugin: testPlugin,
  package: 'the_package',
  made: 'a thing',
);

AppIdentity identityOf(String name, FirebaseOptions options) => AppIdentity.of(
  name,
  options,
  plugin: testPlugin,
  package: 'the_package',
  made: 'a thing',
);

class _Core extends FirebasePlatform {
  _Core(this._app);

  final FirebaseAppPlatform Function(String name) _app;

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _app(name);
}

class _App extends FirebaseAppPlatform {
  _App(super.name, super.options);
}

void main() {
  group('N5 AppIdentity.firstOf', () {
    test('the Dart object wins: the identity follows it, not the JavaScript '
        'app', () {
      final _Source dart = _Source();
      final _Source js = _Source();
      final AppIdentity identity = firstOf('n', _options, <AppSource>[
        dart.source,
        js.source,
      ]);
      expect(identity.isCurrent, isTrue);
      expect(js.lookups, 0, reason: 'not asked');
      js.app = Object();
      expect(identity.isCurrent, isTrue);
      dart.app = Object();
      expect(identity.isCurrent, isFalse);
    });

    test('a Dart object that is new at each call: the JavaScript app', () {
      final _Source dart = _Source()..app = null;
      final _Source js = _Source();
      final Object first = js.app!;
      final AppIdentity identity = firstOf('n', _options, <AppSource>[
        dart.source,
        js.source,
      ]);
      expect(identity.isCurrent, isTrue);
      expect(identity.isCurrent, isTrue);
      js.app = Object();
      expect(identity.isCurrent, isFalse);
      // For good: the first app back under the name is not served either.
      js.app = first;
      expect(identity.isCurrent, isFalse);
    });

    for (final String how in <String>['throws', 'returns null']) {
      test('a Dart source that $how: the JavaScript app', () {
        final _Source dart = _Source()
          ..throws = how == 'throws'
          ..none = how != 'throws';
        final _Source js = _Source();
        final AppIdentity identity = firstOf('n', _options, <AppSource>[
          dart.source,
          js.source,
        ]);
        expect(identity.isCurrent, isTrue);
        js.throws = true;
        expect(identity.isCurrent, isFalse);
        js.throws = false;
        expect(identity.isCurrent, isFalse);
      });
    }

    test('a comparison that throws: the next source', () {
      final _Source js = _Source();
      final AppIdentity identity = firstOf('n', _options, <AppSource>[
        (
          lookup: (String name) => Object(),
          same: (Object a, Object b) => throw StateError('same'),
          isApp: (Object app, String name, FirebaseOptions options) => true,
        ),
        js.source,
      ]);
      expect(identity.isCurrent, isTrue);
      js.none = true;
      expect(identity.isCurrent, isFalse);
    });

    final Map<String, void Function(_Source source)> useless =
        <String, void Function(_Source source)>{
          'gives a new object at each call': (_Source s) => s.app = null,
          'throws': (_Source s) => s.throws = true,
          'has no app': (_Source s) => s.none = true,
        };
    for (final MapEntry<String, void Function(_Source source)> d
        in useless.entries) {
      for (final MapEntry<String, void Function(_Source source)> j
          in useless.entries) {
        test('Dart ${d.key}, JavaScript ${j.key}: refused', () {
          final _Source dart = _Source();
          final _Source js = _Source();
          d.value(dart);
          j.value(js);
          expect(
            () => firstOf('n', _options, <AppSource>[dart.source, js.source]),
            throwsUnsupportedCore,
          );
        });
      }
    }

    for (final String how in <String>['is another app', 'cannot be read']) {
      test('F1: the Dart object $how than the one asked about: refused, the '
          'JavaScript app is not asked', () {
        final _Source dart = _Source()
          ..isApp = how == 'is another app' ? false : null;
        final _Source js = _Source();
        expect(
          () => firstOf('n', _options, <AppSource>[dart.source, js.source]),
          throwsUnsupportedCore,
        );
        expect(dart.isAppCalls, 1);
        expect(js.lookups, 0);
      });

      test('F1: no Dart identity and a JavaScript app that $how: '
          'refused', () {
        final _Source dart = _Source()..app = null;
        final _Source js = _Source()
          ..isApp = how == 'is another app' ? false : null;
        expect(
          () => firstOf('n', _options, <AppSource>[dart.source, js.source]),
          throwsUnsupportedCore,
        );
        expect(dart.isAppCalls, 0, reason: 'it gave no identity');
        expect(js.isAppCalls, 1);
      });
    }

    test('the refusal has the plugin of the caller, and its text names the '
        'package and what is not made', () {
      final _Source dart = _Source()..app = null;
      expect(
        () => firstOf('n', _options, <AppSource>[dart.source]),
        throwsA(
          isA<FirebaseException>()
              .having((FirebaseException e) => e.plugin, 'plugin', testPlugin)
              .having(
                (FirebaseException e) => e.message,
                'message',
                allOf(contains('the_package'), contains('make a thing')),
              ),
        ),
      );
      final _Source another = _Source()..isApp = false;
      expect(
        () => firstOf('n', _options, <AppSource>[another.source]),
        throwsA(
          isA<FirebaseException>()
              .having((FirebaseException e) => e.plugin, 'plugin', testPlugin)
              .having(
                (FirebaseException e) => e.message,
                'message',
                allOf(contains('the_package'), contains('make a thing')),
              ),
        ),
      );
    });

    test('no source at all: refused', () {
      expect(
        () => firstOf('n', _options, const <AppSource>[]),
        throwsUnsupportedCore,
      );
    });
  });

  group('N5 AppIdentity.of, on the VM (no JavaScript app)', () {
    const FirebaseOptions options = _options;
    const FirebaseOptions other = FirebaseOptions(
      apiKey: 'other',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: 'p',
    );

    test('F1: the app of the core has other options, or another name: '
        'refused', () {
      FirebaseAppPlatform app = _App('n', other);
      FirebasePlatform.instance = _Core((String name) => app);
      expect(() => identityOf('n', options), throwsUnsupportedCore);
      app = _App('m', options);
      expect(() => identityOf('n', options), throwsUnsupportedCore);
      // Control: equal options in another object.
      app = _App(
        'n',
        const FirebaseOptions(
          apiKey: 'k',
          appId: '1:1:web:1',
          messagingSenderId: '1',
          projectId: 'p',
        ),
      );
      expect(identityOf('n', options).isCurrent, isTrue);
    });

    test('a core with one object per app: that object', () {
      FirebaseAppPlatform app = _App('n', options);
      FirebasePlatform.instance = _Core((String name) => app);
      final AppIdentity identity = identityOf('n', options);
      expect(identity.isCurrent, isTrue);
      app = _App('n', options);
      expect(identity.isCurrent, isFalse);
    });

    test('a core whose app() is new at each call: refused', () {
      FirebasePlatform.instance = _Core((String name) => _App(name, options));
      expect(() => identityOf('n', options), throwsUnsupportedCore);
    });

    test('a core that does not have the app: no-app', () {
      FirebasePlatform.instance = _Core(
        (String name) => throw StateError('none'),
      );
      expect(() => identityOf('n', options), throwsNoApp);
    });
  });
}
