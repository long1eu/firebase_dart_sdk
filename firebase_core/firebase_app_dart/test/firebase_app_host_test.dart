import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/src/platform_dependencies.dart';
import 'package:test/test.dart';

const FirebaseOptions _options = FirebaseOptions(apiKey: 'k', appId: 'app');

class _Host implements FirebaseAppHost {
  bool current = true;
  int asked = 0;

  @override
  bool get isCurrent {
    asked++;
    return current;
  }
}

class _ThrowingHost implements FirebaseAppHost {
  _ThrowingHost(this.error);

  final Object error;

  @override
  // A host may throw anything, also what is not an Error or Exception.
  // ignore: only_throw_errors
  bool get isCurrent => throw error;
}

class _Provider implements AuthTokenProvider {
  _Provider({this.onAsked, this.throwSync = false});

  /// Runs inside the warm-up request of the setter, before it returns.
  final void Function()? onAsked;
  final bool throwSync;
  int calls = 0;

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) {
    calls++;
    onAsked?.call();
    if (throwSync) {
      throw StateError('sync');
    }
    return Future<GetTokenResult>.error(StateError('no token'));
  }

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();

  @override
  String? get uid => null;
}

/// A host that runs [onAsked] inside `isCurrent`.
class _CallbackHost implements FirebaseAppHost {
  _CallbackHost(this.onAsked, {this.current = true});

  final void Function() onAsked;
  final bool current;

  @override
  bool get isCurrent {
    onAsked();
    return current;
  }
}

/// What code that decorates the provider of an app builds: it answers through [inner].
class _WrappingProvider implements AuthTokenProvider {
  _WrappingProvider(this.inner);

  final AuthTokenProvider inner;

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) =>
      inner.getAccessToken(forceRefresh: forceRefresh);

  @override
  Stream<AuthTokenChange> get onTokenChanged => inner.onTokenChanged;

  @override
  String? get uid => inner.uid;
}

class _WrappingAppCheck extends _AppCheck {
  _WrappingAppCheck(this.inner);

  final AppCheckTokenProvider inner;
}

class _AppCheck implements AppCheckTokenProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Deps extends PlatformDependencies {
  _Deps(this._auth, this._appCheck);

  final AuthTokenProvider _auth;
  final AppCheckTokenProvider _appCheck;

  @override
  AuthTokenProvider get authProvider => _auth;

  @override
  AppCheckTokenProvider get appCheckProvider => _appCheck;
}

void main() {
  tearDown(FirebaseApp.clearInstancesForTest);

  group('an app with no host', () {
    test('has no host, did not outlive one, and its slots have none', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      expect(app.host, isNull);
      expect(app.outlivedHost, isFalse);
      expect(app.authProviderHost, isNull);
      expect(app.appCheckProviderHost, isNull);
      expect(app.authProviderOutlivedHost, isFalse);
      expect(app.appCheckProviderOutlivedHost, isFalse);
    });

    test('providers of the platform dependencies have no host', () {
      final _Provider auth = _Provider();
      final _AppCheck appCheck = _AppCheck();
      final FirebaseApp app = FirebaseApp.withOptions(
        _options,
        dependencies: _Deps(auth, appCheck),
      );
      expect(app.authProvider, same(auth));
      expect(app.appCheckProvider, same(appCheck));
      expect(app.host, isNull);
      expect(app.authProviderHost, isNull);
      expect(app.appCheckProviderHost, isNull);
      // As before 0.2.4: the provider of the dependencies is not warmed up.
      expect(auth.calls, 0);
    });

    test('the provider setters work as before', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      expect(app.authProvider, same(app));
      expect(app.appCheckProvider, isNull);

      final _Provider auth = _Provider();
      final _AppCheck appCheck = _AppCheck();
      app
        ..authProvider = auth
        ..appCheckProvider = appCheck;
      expect(app.authProvider, same(auth));
      expect(auth.calls, 1);
      expect(app.appCheckProvider, same(appCheck));
      expect(app.authProviderHost, isNull);
      expect(app.appCheckProviderHost, isNull);
      expect(app.outlivedHost, isFalse);

      app.appCheckProvider = null;
      expect(app.appCheckProvider, isNull);
    });

    test('is created, listed and found as before', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options, name: 'a');
      expect(Firebase.apps, <FirebaseApp>[app]);
      expect(Firebase.app('a'), same(app));
      expect(
        () => FirebaseApp.withOptions(_options, name: 'a'),
        throwsA(isA<DuplicateAppException>()),
      );
    });
  });

  group('host', () {
    test('outlivedHost follows isCurrent of the host, asked at each read', () {
      final _Host host = _Host();
      final FirebaseApp app = FirebaseApp.withOptions(_options, host: host);
      expect(app.host, same(host));
      expect(host.asked, 0);

      expect(app.outlivedHost, isFalse);
      expect(host.asked, 1);

      // Not remembered: the host is asked at each read.
      expect(app.outlivedHost, isFalse);
      expect(host.asked, 2);

      host.current = false;
      expect(app.outlivedHost, isTrue);
      expect(app.outlivedHost, isTrue);
      expect(host.asked, 4);
      expect(app.host, same(host));
    });

    test('a host whose isCurrent throws counts as not current', () {
      for (final Object error in <Object>[
        StateError('gone'),
        Exception('gone'),
        'gone',
        const NoAppException('gone'),
      ]) {
        final FirebaseApp app = FirebaseApp.withOptions(
          _options,
          host: _ThrowingHost(error),
        );
        expect(app.outlivedHost, isTrue, reason: '$error');
        FirebaseApp.clearInstancesForTest();
      }
    });

    test('is given at creation: the app is listed with it, unasked', () {
      final _Host host = _Host();
      final FirebaseApp app = FirebaseApp.withOptions(
        _options,
        name: 'a',
        host: host,
      );
      expect(Firebase.app('a'), same(app));
      expect(Firebase.app('a').host, same(host));
      expect(host.asked, 0);
    });

    test('a refused duplicate does not change the host of the listed app', () {
      final _Host first = _Host();
      final FirebaseApp app = FirebaseApp.withOptions(
        _options,
        name: 'a',
        host: first,
      );
      expect(
        () => FirebaseApp.withOptions(_options, name: 'a', host: _Host()),
        throwsA(isA<DuplicateAppException>()),
      );
      expect(
        () => FirebaseApp.withOptions(_options, name: 'a'),
        throwsA(isA<DuplicateAppException>()),
      );
      expect(Firebase.app('a'), same(app));
      expect(app.host, same(first));
    });

    test('Firebase.initializeApp creates apps with no host and returns a '
        'listed app with the host it has', () async {
      final FirebaseApp plain = await Firebase.initializeApp(
        name: 'plain',
        options: _options,
      );
      expect(plain.host, isNull);

      final _Host host = _Host();
      final FirebaseApp hosted = FirebaseApp.withOptions(
        _options,
        name: 'hosted',
        host: host,
      );
      expect(await Firebase.initializeApp(name: 'hosted'), same(hosted));
      expect(hosted.host, same(host));
    });

    test('two apps of one name are equal but keep their own hosts', () async {
      final _Host firstHost = _Host();
      final _Host secondHost = _Host();
      final FirebaseApp first = FirebaseApp.withOptions(
        _options,
        name: 'a',
        host: firstHost,
      );
      await first.delete();
      final FirebaseApp second = FirebaseApp.withOptions(
        _options,
        name: 'a',
        host: secondHost,
      );
      // == is by name: it cannot tell the incarnations apart, identical can.
      expect(second, first);
      expect(identical(second, first), isFalse);
      expect(first.host, same(firstHost));
      expect(second.host, same(secondHost));

      firstHost.current = false;
      expect(first.outlivedHost, isTrue);
      expect(second.outlivedHost, isFalse);
    });

    test('an isCurrent that reads and changes the app while it is asked', () {
      late final FirebaseApp app;
      final _Provider replacement = _Provider();
      List<FirebaseApp>? listed;
      FirebaseAppHost? seenHost;
      late final _CallbackHost host;
      host = _CallbackHost(() {
        listed = Firebase.apps;
        seenHost = app.host;
        // The same answer for a slot with no host, from inside the read.
        expect(app.authProviderOutlivedHost, isFalse);
        app
          ..installAuthProvider(replacement, host: host)
          ..appCheckProvider = null;
      }, current: false);
      app = FirebaseApp.withOptions(_options, host: host)
        ..installAppCheckProvider(_AppCheck(), host: _Host());

      expect(app.outlivedHost, isTrue);
      expect(listed, <FirebaseApp>[app]);
      expect(seenHost, same(host));
      // What isCurrent did stays, and the read reported the host that was asked.
      expect(app.authProvider, same(replacement));
      expect(app.authProviderHost, same(host));
      expect(app.appCheckProvider, isNull);
      expect(app.appCheckProviderHost, isNull);
    });

    test('an isCurrent that deletes the app while it is asked', () {
      late final FirebaseApp app;
      app = FirebaseApp.withOptions(
        _options,
        host: _CallbackHost(() => app.delete(), current: false),
      );
      expect(app.outlivedHost, isTrue);
      expect(Firebase.apps, isEmpty);
      expect(app.outlivedHost, isTrue);
    });

    test('a slot host that takes its provider back while it is asked', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _CallbackHost slotHost = _CallbackHost(() {
        app
          ..authProvider = app
          ..appCheckProvider = null;
      }, current: false);
      app
        ..installAuthProvider(_Provider(), host: slotHost)
        ..installAppCheckProvider(_AppCheck(), host: slotHost);

      // The read answers for the host it asked, although the slot is empty when it returns.
      expect(app.authProviderOutlivedHost, isTrue);
      expect(app.authProvider, same(app));
      expect(app.authProviderHost, isNull);
      expect(app.appCheckProviderHost, isNull);
      expect(app.authProviderOutlivedHost, isFalse);
      expect(app.appCheckProviderOutlivedHost, isFalse);
    });

    test('is per app, and does not change the list or equality of apps', () {
      final _Host host = _Host()..current = false;
      final FirebaseApp a = FirebaseApp.withOptions(
        _options,
        name: 'a',
        host: host,
      );
      final FirebaseApp b = FirebaseApp.withOptions(_options, name: 'b');
      expect(b.host, isNull);
      expect(b.outlivedHost, isFalse);

      // An app that outlived its host is still listed and found: the one that reads the marker
      // decides what to do with it.
      expect(Firebase.apps, <FirebaseApp>[a, b]);
      expect(Firebase.app('a'), same(a));
      expect(a.name, 'a');
      expect(a.options, _options);
      expect(a.authProviderHost, isNull);
      expect(a.appCheckProviderHost, isNull);
    });

    test('does not mark the provider slots', () {
      final _Host host = _Host();
      final _Provider auth = _Provider();
      final FirebaseApp app = FirebaseApp.withOptions(_options, host: host)
        ..authProvider = auth
        ..appCheckProvider = _AppCheck();
      expect(app.authProviderHost, isNull);
      expect(app.appCheckProviderHost, isNull);
      host.current = false;
      expect(app.authProviderOutlivedHost, isFalse);
      expect(app.appCheckProviderOutlivedHost, isFalse);
    });
  });

  group('installAuthProvider', () {
    test('sets the provider and its host, and warms the provider up', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      final _Provider auth = _Provider();

      app.installAuthProvider(auth, host: host);
      expect(app.authProvider, same(auth));
      expect(app.authProviderHost, same(host));
      expect(auth.calls, 1);
      // The slot marker says nothing about the app or the other slot.
      expect(app.host, isNull);
      expect(app.appCheckProviderHost, isNull);
    });

    test('without a host is the setter', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      app.installAuthProvider(_Provider(), host: _Host());

      final _Provider auth = _Provider();
      app.installAuthProvider(auth);
      expect(app.authProvider, same(auth));
      expect(app.authProviderHost, isNull);
      expect(auth.calls, 1);
    });

    test('the host is in place when the provider is first asked', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      FirebaseAppHost? seen;
      AuthTokenProvider? seenProvider;
      late final _Provider auth;
      auth = _Provider(
        onAsked: () {
          seen = app.authProviderHost;
          seenProvider = app.authProvider;
        },
      );

      app.installAuthProvider(auth, host: host);
      expect(seen, same(host));
      expect(seenProvider, same(auth));
    });

    test('a provider that throws at once leaves the pair consistent', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      final _Provider auth = _Provider(throwSync: true);

      expect(() => app.installAuthProvider(auth, host: host), throwsStateError);
      expect(app.authProvider, same(auth));
      expect(app.authProviderHost, same(host));
    });

    test(
      'the setter clears the host: a provider set by anybody else has none',
      () {
        final FirebaseApp app = FirebaseApp.withOptions(_options);
        final _Host host = _Host()..current = false;
        app.installAuthProvider(_Provider(), host: host);
        expect(app.authProviderOutlivedHost, isTrue);

        final _Provider other = _Provider();
        app.authProvider = other;
        expect(app.authProvider, same(other));
        expect(app.authProviderHost, isNull);
        expect(app.authProviderOutlivedHost, isFalse);
      },
    );

    test(
      'the setter clears the host when the provider is seen being replaced',
      () {
        final FirebaseApp app = FirebaseApp.withOptions(_options);
        app.installAuthProvider(_Provider(), host: _Host());

        FirebaseAppHost? seen = _Host();
        app.authProvider = _Provider(
          onAsked: () => seen = app.authProviderHost,
        );
        expect(seen, isNull);
      },
    );

    test('the setter clears the host when the same provider is set again', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Provider auth = _Provider();
      app.installAuthProvider(auth, host: _Host());

      app.authProvider = auth;
      expect(app.authProviderHost, isNull);
    });

    test(
      'taking the provider back (the app as its own provider) clears it',
      () {
        final FirebaseApp app = FirebaseApp.withOptions(_options);
        app.installAuthProvider(_Provider(), host: _Host());

        app.authProvider = app;
        expect(app.authProvider, same(app));
        expect(app.authProviderHost, isNull);
      },
    );

    test('an install made by the provider during the warm-up stays', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host outerHost = _Host();
      final _Host innerHost = _Host();
      final _Provider inner = _Provider();
      final _Provider outer = _Provider(
        onAsked: () => app.installAuthProvider(inner, host: innerHost),
      );

      app.installAuthProvider(outer, host: outerHost);
      expect(app.authProvider, same(inner));
      expect(app.authProviderHost, same(innerHost));
      expect(outer.calls, 1);
      expect(inner.calls, 1);
    });

    test('a set made by the provider during the warm-up stays', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Provider inner = _Provider();
      final _Provider outer = _Provider(
        onAsked: () => app.authProvider = inner,
      );

      app.installAuthProvider(outer, host: _Host());
      expect(app.authProvider, same(inner));
      expect(app.authProviderHost, isNull);
    });

    test('a take-back made by the provider during the warm-up stays', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Provider outer = _Provider(onAsked: () => app.authProvider = app);

      app.installAuthProvider(outer, host: _Host());
      expect(app.authProvider, same(app));
      expect(app.authProviderHost, isNull);
    });

    test('an install made during the warm-up of the setter stays', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host innerHost = _Host();
      final _Provider inner = _Provider();
      final _Provider outer = _Provider(
        onAsked: () => app.installAuthProvider(inner, host: innerHost),
      );

      app.authProvider = outer;
      expect(app.authProvider, same(inner));
      expect(app.authProviderHost, same(innerHost));
    });

    test('a wrapper keeps the host when it is installed with the host read '
        'from the slot; the setter would clear it', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      final _Provider minted = _Provider();
      app.installAuthProvider(minted, host: host);

      // The idiom for code that decorates the provider it found.
      final _WrappingProvider wrapper = _WrappingProvider(app.authProvider);
      app.installAuthProvider(wrapper, host: app.authProviderHost);
      expect(app.authProvider, same(wrapper));
      expect(app.authProviderHost, same(host));

      // So the provider of a host app that is gone is still seen through the wrapper.
      host.current = false;
      expect(app.authProviderOutlivedHost, isTrue);

      // The plain setter loses that.
      app.authProvider = _WrappingProvider(app.authProvider);
      expect(app.authProviderHost, isNull);
      expect(app.authProviderOutlivedHost, isFalse);
    });

    test(
      'the wrapper idiom on a provider with no host keeps it without one',
      () {
        final FirebaseApp app = FirebaseApp.withOptions(_options)
          ..authProvider = _Provider();
        app.installAuthProvider(
          _WrappingProvider(app.authProvider),
          host: app.authProviderHost,
        );
        expect(app.authProviderHost, isNull);
      },
    );

    test('installing the app itself keeps no host', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      app.installAuthProvider(_Provider(), host: _Host());

      app.installAuthProvider(app, host: _Host());
      expect(app.authProvider, same(app));
      expect(app.authProviderHost, isNull);
    });

    test('a later install replaces the host', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host first = _Host();
      final _Host second = _Host();
      app.installAuthProvider(_Provider(), host: first);
      app.installAuthProvider(_Provider(), host: second);
      expect(app.authProviderHost, same(second));
    });

    test('does not touch the App Check slot', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      final _AppCheck appCheck = _AppCheck();
      app.installAppCheckProvider(appCheck, host: host);

      app.authProvider = _Provider();
      app.installAuthProvider(_Provider(), host: _Host());
      expect(app.appCheckProvider, same(appCheck));
      expect(app.appCheckProviderHost, same(host));
    });
  });

  group('installAppCheckProvider', () {
    test('sets the provider and its host', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      final _AppCheck appCheck = _AppCheck();

      app.installAppCheckProvider(appCheck, host: host);
      expect(app.appCheckProvider, same(appCheck));
      expect(app.appCheckProviderHost, same(host));
      expect(app.host, isNull);
      expect(app.authProviderHost, isNull);
      expect(app.authProvider, same(app));
    });

    test('without a host is the setter', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      app.installAppCheckProvider(_AppCheck(), host: _Host());

      final _AppCheck appCheck = _AppCheck();
      app.installAppCheckProvider(appCheck);
      expect(app.appCheckProvider, same(appCheck));
      expect(app.appCheckProviderHost, isNull);
    });

    test('a wrapper keeps the host when it is installed with the host read '
        'from the slot; the setter would clear it', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      app.installAppCheckProvider(_AppCheck(), host: host);

      final _WrappingAppCheck wrapper = _WrappingAppCheck(
        app.appCheckProvider!,
      );
      app.installAppCheckProvider(wrapper, host: app.appCheckProviderHost);
      expect(app.appCheckProvider, same(wrapper));
      expect(app.appCheckProviderHost, same(host));

      host.current = false;
      expect(app.appCheckProviderOutlivedHost, isTrue);

      app.appCheckProvider = _WrappingAppCheck(app.appCheckProvider!);
      expect(app.appCheckProviderHost, isNull);
      expect(app.appCheckProviderOutlivedHost, isFalse);
    });

    test('null removes the provider; a host given with it is not kept', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      app.installAppCheckProvider(_AppCheck(), host: _Host());

      app.installAppCheckProvider(null, host: _Host());
      expect(app.appCheckProvider, isNull);
      expect(app.appCheckProviderHost, isNull);
    });

    test(
      'the setter clears the host: a provider set by anybody else has none',
      () {
        final FirebaseApp app = FirebaseApp.withOptions(_options);
        final _Host host = _Host()..current = false;
        app.installAppCheckProvider(_AppCheck(), host: host);
        expect(app.appCheckProviderOutlivedHost, isTrue);

        final _AppCheck other = _AppCheck();
        app.appCheckProvider = other;
        expect(app.appCheckProvider, same(other));
        expect(app.appCheckProviderHost, isNull);
        expect(app.appCheckProviderOutlivedHost, isFalse);
      },
    );

    test('the setter clears the host when the same provider is set again', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _AppCheck appCheck = _AppCheck();
      app.installAppCheckProvider(appCheck, host: _Host());

      app.appCheckProvider = appCheck;
      expect(app.appCheckProviderHost, isNull);
    });

    test('setting null clears the host', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      app.installAppCheckProvider(_AppCheck(), host: _Host());

      app.appCheckProvider = null;
      expect(app.appCheckProvider, isNull);
      expect(app.appCheckProviderHost, isNull);
    });

    test('does not touch the auth slot', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      final _Provider auth = _Provider();
      app.installAuthProvider(auth, host: host);

      app.appCheckProvider = _AppCheck();
      app.installAppCheckProvider(_AppCheck(), host: _Host());
      app.appCheckProvider = null;
      expect(app.authProvider, same(auth));
      expect(app.authProviderHost, same(host));
      expect(auth.calls, 1);
    });
  });

  group('a slot whose host is no longer current', () {
    test('is reported per slot, following the host', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host authHost = _Host();
      final _Host appCheckHost = _Host();
      app
        ..installAuthProvider(_Provider(), host: authHost)
        ..installAppCheckProvider(_AppCheck(), host: appCheckHost);
      expect(app.authProviderOutlivedHost, isFalse);
      expect(app.appCheckProviderOutlivedHost, isFalse);

      authHost.current = false;
      expect(app.authProviderOutlivedHost, isTrue);
      expect(app.appCheckProviderOutlivedHost, isFalse);

      appCheckHost.current = false;
      expect(app.authProviderOutlivedHost, isTrue);
      expect(app.appCheckProviderOutlivedHost, isTrue);

      // The app itself has no host: only the slots are marked.
      expect(app.outlivedHost, isFalse);
    });

    test('a slot host whose isCurrent throws counts as not current', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options)
        ..installAuthProvider(_Provider(), host: _ThrowingHost(StateError('x')))
        ..installAppCheckProvider(_AppCheck(), host: _ThrowingHost('x'));
      expect(app.authProviderOutlivedHost, isTrue);
      expect(app.appCheckProviderOutlivedHost, isTrue);
    });

    test('the provider stays until somebody removes it', () {
      final FirebaseApp app = FirebaseApp.withOptions(_options);
      final _Host host = _Host();
      final _Provider auth = _Provider();
      final _AppCheck appCheck = _AppCheck();
      app
        ..installAuthProvider(auth, host: host)
        ..installAppCheckProvider(appCheck, host: host);
      host.current = false;

      // Reading the marker changes nothing.
      expect(app.authProviderOutlivedHost, isTrue);
      expect(app.authProvider, same(auth));
      expect(app.appCheckProvider, same(appCheck));
      expect(app.authProviderHost, same(host));

      // What a reader does with it: take both back.
      app
        ..authProvider = app
        ..appCheckProvider = null;
      expect(app.authProvider, same(app));
      expect(app.appCheckProvider, isNull);
      expect(app.authProviderOutlivedHost, isFalse);
      expect(app.appCheckProviderOutlivedHost, isFalse);
    });
  });

  group('delete', () {
    test('keeps the hosts, and the markers still answer', () async {
      final _Host host = _Host();
      final _Host slotHost = _Host();
      final _Provider auth = _Provider();
      final _AppCheck appCheck = _AppCheck();
      final FirebaseApp app = FirebaseApp.withOptions(_options, host: host)
        ..installAuthProvider(auth, host: slotHost)
        ..installAppCheckProvider(appCheck, host: slotHost);
      final int askedBefore = host.asked + slotHost.asked;

      await app.delete();
      // delete does not ask the hosts.
      expect(host.asked + slotHost.asked, askedBefore);

      expect(() => app.name, throwsA(isA<AppDeletedException>()));
      expect(app.host, same(host));
      expect(app.outlivedHost, isFalse);
      expect(app.authProviderHost, same(slotHost));
      expect(app.appCheckProviderHost, same(slotHost));
      expect(app.authProvider, same(auth));
      expect(app.appCheckProvider, same(appCheck));

      // A deleted app that outlived its host keeps saying so to whoever still holds it.
      host.current = false;
      slotHost.current = false;
      expect(app.outlivedHost, isTrue);
      expect(app.authProviderOutlivedHost, isTrue);
      expect(app.appCheckProviderOutlivedHost, isTrue);
    });

    test(
      'of an app that outlived its host works, also with a throwing host',
      () async {
        final FirebaseApp app = FirebaseApp.withOptions(
          _options,
          name: 'a',
          host: _ThrowingHost(StateError('gone')),
        );
        final Future<String> deleted = app.onDeleteApp.first;
        expect(app.outlivedHost, isTrue);

        await app.delete();
        expect(await deleted, 'a');
        expect(Firebase.apps, isEmpty);
      },
    );

    test(
      'an app created again under the name has no host and no slot hosts',
      () async {
        final _Host host = _Host();
        final FirebaseApp first =
            FirebaseApp.withOptions(_options, name: 'a', host: host)
              ..installAuthProvider(_Provider(), host: host)
              ..installAppCheckProvider(_AppCheck(), host: host);
        await first.delete();

        final FirebaseApp second = FirebaseApp.withOptions(_options, name: 'a');
        expect(second, isNot(same(first)));
        expect(second.host, isNull);
        expect(second.outlivedHost, isFalse);
        expect(second.authProviderHost, isNull);
        expect(second.appCheckProviderHost, isNull);
        expect(second.authProvider, same(second));
        expect(second.appCheckProvider, isNull);
      },
    );
  });
}
