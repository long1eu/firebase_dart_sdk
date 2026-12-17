// #346, test N5: where the identity of an app comes from. The object of the
// Dart core first, then the JavaScript app; a source that throws or gives a
// new object at each call is passed over; with no source left the identity is
// refused. There is no identity that is always current.

@TestOn('vm')
library;

import 'package:firebase_auth_dart_platform/src/app_binding.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_identity_support.dart';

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

  AppSource get source => (lookup: lookup, same: identical);
}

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
      final AppIdentity identity = AppIdentity.firstOf('n', <AppSource>[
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
      final AppIdentity identity = AppIdentity.firstOf('n', <AppSource>[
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
        final AppIdentity identity = AppIdentity.firstOf('n', <AppSource>[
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
      final AppIdentity identity = AppIdentity.firstOf('n', <AppSource>[
        (
          lookup: (String name) => Object(),
          same: (Object a, Object b) => throw StateError('same'),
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
            () => AppIdentity.firstOf('n', <AppSource>[dart.source, js.source]),
            throwsUnsupportedCore,
          );
        });
      }
    }

    test('no source at all: refused', () {
      expect(
        () => AppIdentity.firstOf('n', const <AppSource>[]),
        throwsUnsupportedCore,
      );
    });
  });

  group('N5 AppIdentity.of, on the VM (no JavaScript app)', () {
    const FirebaseOptions options = FirebaseOptions(
      apiKey: 'k',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: 'p',
    );

    test('a core with one object per app: that object', () {
      FirebaseAppPlatform app = _App('n', options);
      FirebasePlatform.instance = _Core((String name) => app);
      final AppIdentity identity = AppIdentity.of('n');
      expect(identity.isCurrent, isTrue);
      app = _App('n', options);
      expect(identity.isCurrent, isFalse);
    });

    test('a core whose app() is new at each call: refused', () {
      FirebasePlatform.instance = _Core((String name) => _App(name, options));
      expect(() => AppIdentity.of('n'), throwsUnsupportedCore);
    });

    test('a core that does not have the app: no-app', () {
      FirebasePlatform.instance = _Core(
        (String name) => throw StateError('none'),
      );
      expect(() => AppIdentity.of('n'), throwsNoApp);
    });
  });
}
