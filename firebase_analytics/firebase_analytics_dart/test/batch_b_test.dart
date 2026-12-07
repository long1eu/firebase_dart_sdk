import 'dart:convert';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

int _apps = 0;

FirebaseApp _app() => FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: 'key',
    appId: '1:123:web:abc',
    projectId: 'demo-test',
  ),
  name: 'analytics-batch-b-${_apps++}',
);

/// A client that records its requests and answers `status`.
class _Rig {
  _Rig({
    int status = 204,
    AnalyticsStore? store,
    FirebaseApp? app,
    AnalyticsTransport? transport,
    AnalyticsOptions options = const AnalyticsOptions(
      batchDelay: Duration.zero,
    ),
  }) {
    analytics = FirebaseAnalytics.test(
      app ?? _app(),
      measurementId: 'G-TEST1234',
      transport: transport ?? AnalyticsTransport.direct(apiSecret: 'secret'),
      store: store,
      options: options,
      onWarning: warnings.add,
      httpClient: MockClient((http.Request r) async {
        requests.add(r);
        return http.Response('', status);
      }),
    );
    addTearDown(analytics.close);
  }

  late final FirebaseAnalytics analytics;
  final List<http.Request> requests = <http.Request>[];
  final List<AnalyticsWarning> warnings = <AnalyticsWarning>[];

  Map<String, Object?> get lastBody =>
      jsonDecode(requests.last.body) as Map<String, Object?>;
}

class _FailingStore implements AnalyticsStore {
  @override
  Future<String?> read(String key) async => throw StateError('no disk');

  @override
  Future<void> write(String key, String? value) async =>
      throw StateError('no disk');
}

void main() {
  group('ConsentState', () {
    test('setConsent and getConsent round-trip typed values', () async {
      final _Rig rig = _Rig();
      expect(await rig.analytics.getConsent(), const ConsentState());
      await rig.analytics.setConsent(
        adUserData: ConsentStatus.granted,
        adPersonalization: ConsentStatus.denied,
      );
      await rig.analytics.setConsent(adStorage: ConsentStatus.granted);
      expect(
        await rig.analytics.getConsent(),
        const ConsentState(
          adUserData: ConsentStatus.granted,
          adPersonalization: ConsentStatus.denied,
          adStorage: ConsentStatus.granted,
        ),
      );
    });

    test('a null argument leaves a consent as it was', () async {
      final _Rig rig = _Rig();
      await rig.analytics.setConsent(analyticsStorage: ConsentStatus.granted);
      await rig.analytics.setConsent(adUserData: ConsentStatus.denied);
      final ConsentState state = await rig.analytics.getConsent();
      expect(state.analyticsStorage, ConsentStatus.granted);
      expect(state.adUserData, ConsentStatus.denied);
    });

    test('is kept in the store and read back by a new client', () async {
      final AnalyticsStore store = AnalyticsStore.memory();
      final FirebaseApp app = _app();
      final _Rig first = _Rig(store: store, app: app);
      await first.analytics.setConsent(analyticsStorage: ConsentStatus.denied);
      await first.analytics.close();
      final _Rig second = _Rig(store: store, app: app);
      expect(
        (await second.analytics.getConsent()).analyticsStorage,
        ConsentStatus.denied,
      );
    });

    test('denied analytics storage stops sending; granted resumes', () async {
      final _Rig rig = _Rig();
      await rig.analytics.setConsent(analyticsStorage: ConsentStatus.denied);
      await rig.analytics.logEvent(name: 'level_up');
      await rig.analytics.flush();
      expect(rig.requests, isEmpty);
      await rig.analytics.setConsent(analyticsStorage: ConsentStatus.granted);
      await rig.analytics.logEvent(name: 'level_up');
      await rig.analytics.flush();
      expect(rig.requests, hasLength(1));
    });

    test('the request carries GRANTED and DENIED', () async {
      final _Rig rig = _Rig();
      await rig.analytics.setConsent(
        adUserData: ConsentStatus.granted,
        adPersonalization: ConsentStatus.denied,
      );
      await rig.analytics.logEvent(name: 'level_up');
      await rig.analytics.flush();
      expect(rig.lastBody['consent'], <String, String>{
        'ad_user_data': 'GRANTED',
        'ad_personalization': 'DENIED',
      });
    });

    test('copyWith, equality and toString', () {
      const ConsentState base = ConsentState(adUserData: ConsentStatus.granted);
      final ConsentState copy = base.copyWith(
        adPersonalization: ConsentStatus.denied,
      );
      expect(copy.adUserData, ConsentStatus.granted);
      expect(copy.adPersonalization, ConsentStatus.denied);
      expect(base.copyWith(), base);
      expect(copy, isNot(base));
      expect(
        copy.hashCode,
        base.copyWith(adPersonalization: ConsentStatus.denied).hashCode,
      );
      expect(copy.toString(), contains('adPersonalization: denied'));
    });
  });

  group('AnalyticsOptions', () {
    test('defaults, copyWith and equality', () {
      const AnalyticsOptions options = AnalyticsOptions();
      expect(options.sessionTimeout, const Duration(minutes: 30));
      expect(options.collectionEnabledByDefault, isTrue);
      expect(options.batchDelay, const Duration(seconds: 5));
      expect(options.maxQueuedEvents, 1000);
      final AnalyticsOptions copy = options.copyWith(maxQueuedEvents: 50);
      expect(copy.maxQueuedEvents, 50);
      expect(copy.batchDelay, options.batchDelay);
      expect(copy, isNot(options));
      expect(copy.copyWith(maxQueuedEvents: 1000), options);
      expect(options.hashCode, const AnalyticsOptions().hashCode);
    });

    test('FirebaseAnalytics rejects values out of range', () {
      for (final AnalyticsOptions options in <AnalyticsOptions>[
        const AnalyticsOptions(sessionTimeout: Duration.zero),
        const AnalyticsOptions(batchDelay: Duration(seconds: -1)),
        const AnalyticsOptions(maxQueuedEvents: 24),
      ]) {
        expect(
          () => FirebaseAnalytics(
            _app(),
            measurementId: 'G-TEST1234',
            transport: AnalyticsTransport.direct(apiSecret: 's'),
            options: options,
          ),
          throwsArgumentError,
          reason: '$options',
        );
      }
    });

    test(
      'collectionEnabledByDefault false collects nothing until enabled',
      () async {
        final _Rig rig = _Rig(
          options: const AnalyticsOptions(
            collectionEnabledByDefault: false,
            batchDelay: Duration.zero,
          ),
        );
        await rig.analytics.logEvent(name: 'level_up');
        await rig.analytics.flush();
        expect(rig.requests, isEmpty);
        await rig.analytics.setAnalyticsCollectionEnabled(true);
        await rig.analytics.logEvent(name: 'level_up');
        await rig.analytics.flush();
        expect(rig.requests, hasLength(1));
      },
    );

    test('the client keeps the options it was given', () {
      const AnalyticsOptions options = AnalyticsOptions(maxQueuedEvents: 40);
      final _Rig rig = _Rig(options: options);
      expect(rig.analytics.options, options);
    });
  });

  group('AnalyticsTransport.direct', () {
    test('the region is a setting of the transport', () async {
      final _Rig eu = _Rig(
        transport: AnalyticsTransport.direct(
          apiSecret: 'secret',
          region: AnalyticsRegion.eu,
        ),
      );
      await eu.analytics.logEvent(name: 'level_up');
      await eu.analytics.flush();
      expect(eu.requests.single.url.host, 'region1.google-analytics.com');

      final _Rig global = _Rig();
      await global.analytics.logEvent(name: 'level_up');
      await global.analytics.flush();
      expect(global.requests.single.url.host, 'www.google-analytics.com');
    });

    test('the transport names its region and hides the secret', () {
      final AnalyticsTransport transport = AnalyticsTransport.direct(
        apiSecret: 'topsecret',
        region: AnalyticsRegion.eu,
      );
      expect(transport, isA<DirectTransport>());
      expect((transport as DirectTransport).region, AnalyticsRegion.eu);
      expect(transport.toString(), isNot(contains('topsecret')));
      expect(transport.toString(), contains('eu'));
    });
  });

  group('AnalyticsWarning', () {
    test('a refused request is a RequestRejected with its status', () async {
      final _Rig rig = _Rig(status: 400);
      await rig.analytics.logEvent(name: 'level_up');
      await rig.analytics.flush();
      final RequestRejected rejected = rig.warnings
          .whereType<RequestRejected>()
          .single;
      expect(rejected.statusCode, 400);
      expect(rejected.bodyBytes, greaterThan(0));
      expect(rejected.toString(), contains('HTTP 400'));
    });

    test(
      'a 503 is an EndpointUnavailable and keeps the event queued',
      () async {
        final _Rig rig = _Rig(status: 503);
        await rig.analytics.logEvent(name: 'level_up');
        await rig.analytics.flush();
        expect(
          rig.warnings.whereType<EndpointUnavailable>().single.statusCode,
          503,
        );
        expect(await rig.analytics.queuedEventCount, 1);
      },
    );

    test(
      'a store that cannot be read is a StoreReadFailed of the state',
      () async {
        final _Rig rig = _Rig(store: _FailingStore());
        await rig.analytics.logEvent(name: 'level_up');
        final List<StoreReadFailed> failed = rig.warnings
            .whereType<StoreReadFailed>()
            .toList();
        expect(
          failed.map((StoreReadFailed w) => w.item),
          contains(StoredItem.state),
        );
        expect(failed.first.errorType, StateError);
        expect(failed.first.message, contains('opt-out'));
        // Fail closed: nothing was sent.
        await rig.analytics.flush();
        expect(rig.requests, isEmpty);
      },
    );

    test('a store that cannot be written is a StoreWriteFailed', () async {
      final AnalyticsStore store = _WriteFailingStore();
      final _Rig rig = _Rig(store: store);
      await rig.analytics.setUserId(id: 'u1');
      expect(
        rig.warnings.whereType<StoreWriteFailed>().map((w) => w.item),
        contains(StoredItem.state),
      );
    });

    test('the queue overflow is reported once, with the limit', () async {
      final _Rig rig = _Rig(
        status: 503,
        options: const AnalyticsOptions(
          maxQueuedEvents: 25,
          batchDelay: Duration(hours: 1),
        ),
      );
      for (int i = 0; i < 30; i++) {
        await rig.analytics.logEvent(name: 'level_up');
      }
      expect(
        rig.warnings.whereType<QueueOverflow>().single.maxQueuedEvents,
        25,
      );
    });

    test('a switch over the sealed type is exhaustive', () {
      String name(AnalyticsWarning w) => switch (w) {
        StoreReadFailed() => 'read',
        StoreWriteFailed() => 'write',
        StoredStateRepaired() => 'repaired',
        StoredEventsDropped() => 'dropped',
        StoredEventTooLarge() => 'large',
        EventNotEncoded() => 'not encoded',
        QueueOverflow() => 'overflow',
        EventsExpired() => 'expired',
        RequestTimedOut() => 'timeout',
        RequestFailed() => 'failed',
        EndpointRefused() => 'refused',
        EndpointUnavailable() => 'unavailable',
        RequestRejected() => 'rejected',
        IdTokenOfAnotherUser() => 'token',
        IdTokenUnavailable() => 'token',
        EventsHeldForUser() => 'held',
        UserUnreadable() => 'user',
        SendingStopped() => 'stopped',
      };
      expect(name(const QueueOverflow(25)), 'overflow');
      expect(const QueueOverflow(25).toString(), startsWith('Analytics: '));
    });

    test('no warning message carries the secret', () async {
      final _Rig rig = _Rig(
        status: 400,
        transport: AnalyticsTransport.direct(apiSecret: 'topsecret'),
      );
      await rig.analytics.logEvent(name: 'level_up');
      await rig.analytics.flush();
      expect(rig.warnings, isNotEmpty);
      expect(rig.warnings.join('\n'), isNot(contains('topsecret')));
    });
  });

  group('AnalyticsLimits', () {
    test(
      'maxParametersPerEvent is what an event can carry from the caller',
      () async {
        expect(AnalyticsLimits.maxParametersPerEvent, 23);
        final _Rig rig = _Rig();
        Map<String, Object?> params(int n) => <String, Object?>{
          for (int i = 0; i < n; i++) 'p$i': i,
        };
        await rig.analytics.logEvent(name: 'level_up', parameters: params(23));
        await rig.analytics.flush();
        final List<Object?> events = rig.lastBody['events']! as List<Object?>;
        final Map<String, Object?> event =
            events.single! as Map<String, Object?>;
        // 23 of the caller's plus the two of the client: the protocol's 25.
        expect((event['params']! as Map<String, Object?>).length, 25);
        await expectLater(
          rig.analytics.logEvent(name: 'level_up', parameters: params(24)),
          throwsA(
            isA<FirebaseAnalyticsException>().having(
              (FirebaseAnalyticsException e) => e.kind,
              'kind',
              AnalyticsErrorCode.tooManyParameters,
            ),
          ),
        );
      },
    );
  });

  group('DeviceCategory', () {
    test('is sent as the protocol spells it', () async {
      final _Rig rig = _Rig();
      expect(DeviceCategory.smartTv.wire, 'smart TV');
      expect(
        const AnalyticsDevice(
          category: DeviceCategory.tablet,
          model: 'M',
        ).toString(),
        contains('tablet'),
      );
      expect(AnalyticsDevice.detect().category, isNot(DeviceCategory.smartTv));
      expect(rig.analytics.device, isNull);
    });

    test('copyWith replaces the category', () {
      final AnalyticsDevice device = const AnalyticsDevice(
        category: DeviceCategory.desktop,
        model: 'Box',
      ).copyWith(category: DeviceCategory.mobile);
      expect(device.category, DeviceCategory.mobile);
      expect(device.model, 'Box');
    });
  });

  group('constructor', () {
    test('a missing measurement id is a null error, not an empty string', () {
      expect(
        () => FirebaseAnalytics(
          _app(),
          transport: AnalyticsTransport.direct(apiSecret: 's'),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.name,
            'name',
            'measurementId',
          ),
        ),
      );
    });
  });
}

class _WriteFailingStore implements AnalyticsStore {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String? value) async =>
      throw StateError('read-only');
}
