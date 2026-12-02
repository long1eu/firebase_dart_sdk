// The lookup that asks firebase_auth for its FirebaseAuth without letting it create one (T11 and D-3 of the #346
// design), the binding of a provider to the platform app of its name, and what the provider does with an
// unknown answer.
//
// T11 ran on firebase_auth 7.0.1 with firebase_core 5.1.0 (the lock of this package when it was written). The
// read order it relies on was read in the source of firebase_auth 5.0.0, 6.7.1, 7.0.1 and 7.1.0; the check of the
// shape that runs once per process is what guards any other version.

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart';
import 'package:cloud_firestore_dart_flutterfire/src/app_binding.dart';
import 'package:cloud_firestore_dart_flutterfire/src/auth_token_provider.dart'
    show authIsOfItsApp, providerOfPlugin;
import 'package:firebase_app_dart/firebase_app_dart.dart'
    show FirebaseNoSignedInUserException;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
// A dependency of firebase_core, for its test setup.
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'provider_source_closed_test.dart'
    show FakeFirebaseAuth, FakeFlutterFireApp;

const FirebaseOptions _options = FirebaseOptions(
  apiKey: 'key',
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

/// A fake FirebaseAuth whose `app` can be read.
class NamedFakeAuth extends FakeFirebaseAuth {
  NamedFakeAuth(this._app);

  FirebaseApp _app;

  @override
  FirebaseApp get app => _app;

  @override
  set app(FirebaseApp value) => _app = value;
}

/// A FirebaseAuth of a fake firebase_auth, made by the shapes below. Its constructor reads the name of the app, as
/// that of firebase_auth does.
class ShapeAuth extends Fake implements FirebaseAuth {
  ShapeAuth(FirebaseApp app) : label = app.name;

  ShapeAuth.unread() : label = '?';

  final String label;
}

/// The cache of a fake firebase_auth, and how often it was asked.
class Shape {
  Shape(this._body);

  final FirebaseAuth Function(Shape shape, FirebaseApp app) _body;
  final Map<String, FirebaseAuth> cache = <String, FirebaseAuth>{};
  final List<String> asked = <String>[];

  FirebaseAuth instanceFor(FirebaseApp app) {
    asked.add('call');
    return _body(this, app);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  // The mocks of firebase_core have no native side for FirebaseApp.delete(): it succeeds.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler(
        'dev.flutter.pigeon.firebase_core_platform_interface.FirebaseAppHostApi.delete',
        (ByteData? message) async =>
            const StandardMessageCodec().encodeMessage(<Object?>[null]),
      );

  group('T11 the lookup of firebase_auth (7.0.1 when written)', () {
    test('its shape passes the check that runs once per process', () {
      AuthLookup.resetPluginCheck();
      expect(AuthLookup.plugin.works, isTrue);
    });

    test('finds the FirebaseAuth of a live app', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'lookup-live',
        options: _options,
      );
      final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
      final AuthLookupAnswer answer = AuthLookup.plugin.find(app.name);
      expect(answer.kind, AuthLookupKind.found);
      expect(identical(answer.auth, auth), isTrue);
      expect(authIsOfItsApp(auth), isTrue);
    });

    test('creates nothing for an app without a FirebaseAuth, asked any number '
        'of times', () async {
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'lookup-absent',
        options: _options,
      );
      for (int i = 0; i < 3; i++) {
        expect(AuthLookup.plugin.find(app.name).kind, AuthLookupKind.absent);
      }
      // Checked without the lookup: the next FirebaseAuth is one the app registers for itself.
      expect(app.getService<FirebaseAuth>(), isNull);
      final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
      expect(identical(app.getService<FirebaseAuth>(), auth), isTrue);
    });

    test(
      'creates nothing for a deleted app, and does not hand its FirebaseAuth '
      'to the next app of the name',
      () async {
        final FirebaseApp a1 = await Firebase.initializeApp(
          name: 'lookup-again',
          options: _options,
        );
        final FirebaseAuth fa1 = FirebaseAuth.instanceFor(app: a1);
        await a1.delete();
        expect(AuthLookup.plugin.find(a1.name).kind, AuthLookupKind.absent);
        expect(authIsOfItsApp(fa1), isFalse);
        final FirebaseApp a2 = await Firebase.initializeApp(
          name: 'lookup-again',
          options: _options,
        );
        expect(authIsOfItsApp(fa1), isFalse);
        expect(AuthLookup.plugin.find(a2.name).kind, AuthLookupKind.absent);
        final FirebaseAuth fa2 = FirebaseAuth.instanceFor(app: a2);
        expect(identical(a2.getService<FirebaseAuth>(), fa2), isTrue);
        expect(identical(fa2, fa1), isFalse);
        expect(authIsOfItsApp(fa2), isTrue);
      },
    );
  });

  group('D-3 the lookup checks its own shape', () {
    test('the shape of firebase_auth: found, absent, nothing stored', () {
      final Shape shape = Shape(
        (Shape s, FirebaseApp app) =>
            s.cache.putIfAbsent(app.name, () => ShapeAuth(app)),
      );
      final AuthLookup lookup = AuthLookup(shape.instanceFor);
      expect(lookup.works, isTrue);
      expect(shape.cache, isEmpty);
      expect(lookup.find('x').kind, AuthLookupKind.absent);
      final ShapeAuth kept = ShapeAuth.unread();
      shape.cache['x'] = kept;
      final AuthLookupAnswer answer = lookup.find('x');
      expect(answer.kind, AuthLookupKind.found);
      expect(identical(answer.auth, kept), isTrue);
    });

    test('a shape that creates without a second read fails the check, and is '
        'never asked again', () {
      final Shape shape = Shape((Shape s, FirebaseApp app) {
        final String name = app.name;
        return s.cache.putIfAbsent(name, ShapeAuth.unread);
      });
      final AuthLookup lookup = AuthLookup(shape.instanceFor);
      expect(lookup.works, isFalse);
      expect(lookup.find('x').kind, AuthLookupKind.unknown);
      expect(lookup.find('y').kind, AuthLookupKind.unknown);
      // Only the first run of the check asked it; what it made is under the reserved name only.
      expect(shape.asked, hasLength(1));
      expect(shape.cache.keys, <String>[AuthLookup.reservedName]);
    });

    test('a shape that asks another member of the app fails the check', () {
      final Shape shape = Shape((Shape s, FirebaseApp app) {
        final String name = app.name;
        app.options;
        return s.cache.putIfAbsent(name, () => ShapeAuth(app));
      });
      final AuthLookup lookup = AuthLookup(shape.instanceFor);
      expect(lookup.works, isFalse);
      expect(lookup.find('x').kind, AuthLookupKind.unknown);
    });

    test('a shape that throws its own error fails the check', () {
      final Shape shape = Shape(
        (Shape s, FirebaseApp app) => throw StateError('other'),
      );
      expect(AuthLookup(shape.instanceFor).works, isFalse);
    });

    // A shape that reads the name again to return the object it keeps passes the check (under the reserved name
    // it creates, so the second read throws), but its "found" reads the name twice: it is classified absent. That
    // fails closed: the kept FirebaseAuth counts as not the one of its app, and a provider of it is closed and
    // never serves, on every platform.
    test('a shape that reads the name twice to return the kept object: '
        'classified absent, the provider closed and never served', () async {
      final Shape shape = Shape(
        (Shape s, FirebaseApp app) =>
            s.cache.containsKey(app.name) ? s.cache[app.name]! : ShapeAuth(app),
      );
      final AuthLookup lookup = AuthLookup(shape.instanceFor);
      expect(lookup.works, isTrue);
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'lookup-twice',
        options: _options,
      );
      addTearDown(app.delete);
      final NamedFakeAuth kept = NamedFakeAuth(app)..signIn('alice');
      shape.cache[app.name] = kept;
      expect(lookup.find(app.name).kind, AuthLookupKind.absent);
      expect(authIsOfItsApp(kept, lookup: lookup), isFalse);
      final Object platformApp = Object();
      for (final bool web in <bool>[false, true]) {
        final FlutterFireAuthTokenProvider provider = providerOfPlugin(
          kept,
          userChangeTimeout: const Duration(seconds: 1),
          web: web,
          isLive: () => authIsOfItsApp(kept, lookup: lookup),
          binding: AppBinding.bindWith(
            app.name,
            (String name) => platformApp,
            identical,
          ),
        );
        expect(provider.isClosed, isTrue, reason: 'web: $web');
        expect(provider.uid, isNull, reason: 'web: $web');
        await expectLater(
          provider.getAccessToken(forceRefresh: false),
          throwsA(
            anyOf(
              isA<FlutterFireAuthProviderClosedError>(),
              isA<FirebaseNoSignedInUserException>(),
            ),
          ),
          reason: 'web: $web',
        );
      }
      expect(
        kept.streams,
        0,
        reason: 'the kept FirebaseAuth is not listened to',
      );
    });

    test('an answer of another kind after a passing check is unknown, and '
        'unknown is not "not live"', () async {
      final Shape shape = Shape((Shape s, FirebaseApp app) {
        final String name = app.name;
        if (name == 'lookup-odd') {
          throw StateError('odd');
        }
        return s.cache.putIfAbsent(name, () => ShapeAuth(app));
      });
      final AuthLookup lookup = AuthLookup(shape.instanceFor);
      expect(lookup.works, isTrue);
      final FirebaseApp app = await Firebase.initializeApp(
        name: 'lookup-odd',
        options: _options,
      );
      expect(lookup.find(app.name).kind, AuthLookupKind.unknown);
      expect(authIsOfItsApp(NamedFakeAuth(app), lookup: lookup), isNull);
      await app.delete();
      // No app of the name: not live, whatever the lookup.
      expect(authIsOfItsApp(NamedFakeAuth(app), lookup: lookup), isFalse);
    });
  });

  group('the binding of the constructor', () {
    test('a fake FirebaseAuth whose app throws still constructs, open, with '
        'the identity unused', () {
      final FakeFirebaseAuth auth = FakeFirebaseAuth()..signIn('alice');
      final AppBinding binding = AppBinding.of(auth);
      expect(binding.kind, AppBindingKind.unused);
      expect(binding.name, isNull);
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
      expect(provider.isClosed, isFalse);
      expect(provider.uid, 'alice');
    });

    test('a readable name with no app of that name: closed from the start, '
        'the FirebaseAuth not asked', () async {
      final NamedFakeAuth auth = NamedFakeAuth(FakeFlutterFireApp('nowhere'))
        ..signIn('alice');
      expect(AppBinding.of(auth).kind, AppBindingKind.noApp);
      final FlutterFireAuthTokenProvider provider =
          FlutterFireAuthTokenProvider(auth);
      expect(provider.isClosed, isTrue);
      expect(provider.uid, isNull);
      expect(auth.streams, 0);
      await provider.onTokenChanged.drain<void>().timeout(
        const Duration(seconds: 1),
      );
    });

    test('two lookups that differ: no identity', () {
      expect(
        AppBinding.bindWith('n', (String name) => Object(), identical),
        isNull,
      );
      expect(
        AppBinding.bindWith(
          'n',
          (String name) => throw StateError('no core'),
          identical,
        ),
        isNull,
      );
    });

    test('bound to the app of the name: another app of the name, or none, is '
        'not it', () async {
      final FirebaseApp a1 = await Firebase.initializeApp(
        name: 'bound',
        options: _options,
      );
      final AppBinding binding = AppBinding.of(
        FirebaseAuth.instanceFor(app: a1),
      );
      expect(binding.kind, AppBindingKind.bound);
      expect(binding.stillBound(), isTrue);
      await a1.delete();
      expect(binding.stillBound(), isFalse);
      final FirebaseApp a2 = await Firebase.initializeApp(
        name: 'bound',
        options: _options,
      );
      expect(binding.stillBound(), isFalse);
      expect(AppBinding.of(FirebaseAuth.instanceFor(app: a2)).isBound, isTrue);
    });
  });

  group('the provider with a binding', () {
    late FakeFirebaseAuth auth;
    late Object current;
    late bool throwing;

    AppBinding bindingOf() => AppBinding.bindWith('n', (String name) {
      if (throwing) {
        throw StateError('lookup');
      }
      return current;
    }, identical)!;

    setUp(() {
      auth = FakeFirebaseAuth()..signIn('alice');
      current = Object();
      throwing = false;
    });

    test('off the web an identity close cancels the subscription', () async {
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: false,
        isLive: () => true,
        binding: bindingOf(),
      );
      expect(provider.uid, 'alice');
      current = Object();
      expect(provider.isClosed, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(auth.cancels, 1);
      auth.signIn('bob');
      expect(provider.uid, isNull);
    });

    test('on the web an identity close drops the subscription', () async {
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: true,
        isLive: () => true,
        binding: bindingOf(),
      );
      expect(provider.uid, 'alice');
      current = Object();
      expect(provider.isClosed, isTrue);
      await provider.dispose();
      expect(auth.cancels, 0);
    });

    test('an event after the app was replaced is not taken over', () async {
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: false,
        isLive: () => true,
        binding: bindingOf(),
      );
      current = Object();
      auth.signIn('bob');
      expect(provider.isClosed, isTrue);
      expect(provider.uid, isNull);
    });

    test('a lookup that throws after the binding closes the provider', () {
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: false,
        isLive: () => true,
        binding: bindingOf(),
      );
      expect(provider.uid, 'alice');
      throwing = true;
      expect(provider.isClosed, isTrue);
    });

    test('a comparison that throws closes the provider', () {
      bool fail = false;
      final Object app = Object();
      final AppBinding binding = AppBinding.bindWith(
        'n',
        (String name) => app,
        (Object a, Object b) => fail ? throw StateError('compare') : true,
      )!;
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: true,
        isLive: () => true,
        binding: binding,
      );
      expect(provider.uid, 'alice');
      fail = true;
      expect(provider.isClosed, isTrue);
    });

    test('positive control: the same app keeps the provider open', () async {
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: true,
        isLive: () => true,
        binding: bindingOf(),
      );
      for (int i = 0; i < 3; i++) {
        expect(provider.uid, 'alice');
      }
      auth.signIn('bob');
      expect(provider.uid, 'bob');
      expect(
        (await provider.getAccessToken(forceRefresh: false)).claims['sub'],
        'bob',
      );
      expect(provider.isClosed, isFalse);
    });
  });

  group('an unknown lookup never closes', () {
    late FakeFirebaseAuth auth;

    setUp(() => auth = FakeFirebaseAuth()..signIn('alice'));

    test('with an identity, the identity alone decides, and the provider '
        'listens again at the end of the stream', () async {
      Object current = Object();
      final Object first = current;
      final AppBinding binding = AppBinding.bindWith(
        'n',
        (String name) => current,
        identical,
      )!;
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: true,
        isLive: () => null,
        binding: binding,
      );
      expect(provider.uid, 'alice');
      await auth.closeStreamLikeTheWeb();
      expect(provider.isClosed, isFalse);
      expect(auth.streams, 2);
      expect(provider.uid, 'alice');
      current = Object();
      expect(identical(first, current), isFalse);
      expect(provider.isClosed, isTrue);
    });

    test('without an identity, checks keep it open and the end of the stream '
        'closes it', () async {
      final FlutterFireAuthTokenProvider provider = providerOfPlugin(
        auth,
        userChangeTimeout: const Duration(seconds: 1),
        web: true,
        isLive: () => null,
      );
      for (int i = 0; i < 3; i++) {
        expect(provider.uid, 'alice');
      }
      expect(provider.isClosed, isFalse);
      expect(
        (await provider.getAccessToken(forceRefresh: false)).claims['sub'],
        'alice',
      );
      await auth.closeStreamLikeTheWeb();
      expect(provider.isClosed, isTrue);
      expect(auth.streams, 1);
    });
  });
}
