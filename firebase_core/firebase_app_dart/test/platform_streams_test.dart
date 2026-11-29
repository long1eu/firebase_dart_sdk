// ignore_for_file: close_sinks, deprecated_member_use_from_same_package

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/platform_dependencies.dart';
import 'package:rxdart/rxdart.dart';
import 'package:test/test.dart';

const FirebaseOptions _options = FirebaseOptions(apiKey: 'k', appId: 'app');

/// Dependencies written against the 0.2 API: they override the subjects.
class _LegacyDeps extends PlatformDependencies {
  final BehaviorSubject<bool> network = BehaviorSubject<bool>.seeded(false);
  final BehaviorSubject<bool> background = BehaviorSubject<bool>.seeded(true);

  @override
  BehaviorSubject<bool> get onNetworkConnected => network;

  @override
  BehaviorSubject<bool> get onBackgroundChanged => background;
}

class _Storage extends LocalStorage {
  final Map<String, String> values = <String, String>{};

  @override
  String? get(String key) => values[key];

  @override
  Future<void> set(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _AuthProvider implements AuthTokenProvider {
  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async =>
      GetTokenResult('token');

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();

  @override
  String? get uid => null;
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  tearDown(FirebaseApp.clearInstancesForTest);

  group('streams given to the constructor', () {
    test('the initial values, then the events, without replay', () async {
      final StreamController<bool> network = StreamController<bool>();
      final StreamController<bool> background = StreamController<bool>();
      final FirebaseApp app = FirebaseApp.withOptions(
        _options,
        dependencies: PlatformDependencies(
          onNetworkConnectedChange: network.stream,
          isNetworkConnected: false,
          onBackgroundChange: background.stream,
          isInBackground: true,
        ),
      );
      expect(app.isNetworkConnected, isFalse);
      expect(app.isInBackground, isTrue);

      final List<bool> networkEvents = <bool>[];
      final List<bool> backgroundEvents = <bool>[];
      app.onNetworkConnectedChange.listen(networkEvents.add);
      app.onBackgroundChange.listen(backgroundEvents.add);
      await _settle();
      expect(networkEvents, isEmpty, reason: 'no replay of the initial value');
      expect(backgroundEvents, isEmpty);

      network
        ..add(true)
        ..add(true);
      background.add(false);
      await _settle();
      expect(networkEvents, <bool>[true, true]);
      expect(backgroundEvents, <bool>[false]);
      expect(app.isNetworkConnected, isTrue);
      expect(app.isInBackground, isFalse);
    });

    test('the legacy subjects of the app follow them', () async {
      final StreamController<bool> network = StreamController<bool>();
      final FirebaseApp app = FirebaseApp.withOptions(
        _options,
        dependencies: PlatformDependencies(
          onNetworkConnectedChange: network.stream,
        ),
      );
      expect(app.onNetworkConnected.value, isTrue);
      network.add(false);
      await _settle();
      expect(app.onNetworkConnected.value, isFalse);
    });

    test('delete cancels them and closes the streams of the app', () async {
      final StreamController<bool> network = StreamController<bool>();
      final StreamController<bool> background = StreamController<bool>();
      final FirebaseApp app = FirebaseApp.withOptions(
        _options,
        dependencies: PlatformDependencies(
          onNetworkConnectedChange: network.stream,
          onBackgroundChange: background.stream,
        ),
      );
      expect(network.hasListener, isTrue);
      final Future<void> networkDone = app.onNetworkConnectedChange
          .drain<void>();
      final Future<void> backgroundDone = app.onBackgroundChange.drain<void>();
      await app.delete();
      await networkDone;
      await backgroundDone;
      await _settle();
      expect(network.hasListener, isFalse);
      expect(background.hasListener, isFalse);
    });

    test('storage and token providers', () {
      final _Storage storage = _Storage()
        ..values['firebase_data_collection_default_enabled'] = 'false';
      final _AuthProvider auth = _AuthProvider();
      final FirebaseApp app = FirebaseApp.withOptions(
        _options,
        dependencies: PlatformDependencies(
          storage: storage,
          authProvider: auth,
        ),
      );
      expect(app.storage, same(storage));
      expect(app.authProvider, same(auth));
      expect(app.appCheckProvider, isNull);
      expect(app.isAutomaticDataCollectionEnabled, isFalse);
    });
  });

  group('legacy subjects', () {
    test(
      'a subclass that overrides them still feeds the new streams',
      () async {
        final _LegacyDeps deps = _LegacyDeps();
        final FirebaseApp app = FirebaseApp.withOptions(
          _options,
          dependencies: deps,
        );
        expect(identical(app.onNetworkConnected, deps.network), isTrue);
        expect(app.isNetworkConnected, isFalse);
        expect(app.isInBackground, isTrue);

        final List<bool> networkEvents = <bool>[];
        final List<bool> backgroundEvents = <bool>[];
        app.onNetworkConnectedChange.listen(networkEvents.add);
        app.onBackgroundChange.listen(backgroundEvents.add);
        await _settle();
        expect(networkEvents, isEmpty, reason: 'the seed is not an event');

        deps.network.add(true);
        deps.background.add(false);
        await _settle();
        expect(networkEvents, <bool>[true]);
        expect(backgroundEvents, <bool>[false]);
        expect(app.isNetworkConnected, isTrue);
        expect(app.isInBackground, isFalse);

        await app.delete();
        expect(deps.network.isClosed, isFalse, reason: 'the caller owns it');
      },
    );

    test(
      'without dependencies: the defaults, and adds to the app subject',
      () async {
        final FirebaseApp app = FirebaseApp.withOptions(_options);
        expect(app.isNetworkConnected, isTrue);
        expect(app.isInBackground, isFalse);
        final List<bool> events = <bool>[];
        app.onNetworkConnectedChange.listen(events.add);
        app.onNetworkConnected.add(false);
        await _settle();
        expect(events, <bool>[false]);
        expect(app.isNetworkConnected, isFalse);
      },
    );

    test(
      'the default subjects of PlatformDependencies use the initial values',
      () {
        final PlatformDependencies deps = PlatformDependencies(
          isNetworkConnected: false,
          isInBackground: true,
        );
        expect(deps.onNetworkConnected.value, isFalse);
        expect(deps.onBackgroundChanged.value, isTrue);
        expect(deps.onNetworkConnectedChange, isNull);
        expect(deps.onBackgroundChange, isNull);
      },
    );
  });
}
