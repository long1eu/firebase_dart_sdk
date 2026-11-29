import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_analytics_dart/src/exception.dart'
    show analyticsException;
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
  name: 'analytics-idiomatic-${_apps++}',
);

void main() {
  group('AnalyticsErrorCode', () {
    test('maps every code and the exception exposes it', () {
      for (final AnalyticsErrorCode value in AnalyticsErrorCode.values) {
        expect(AnalyticsErrorCode.fromCode(value.code), value);
        final FirebaseAnalyticsException e = analyticsException(value, 'm');
        expect(e.kind, value);
        expect(e.errorCode, value);
        expect(e.code, value.code);
        expect(e.toString(), '[firebase_analytics/${value.code}] m');
      }
    });

    test('an unlisted code string is unknown', () {
      expect(AnalyticsErrorCode.fromCode('x-y'), AnalyticsErrorCode.unknown);
    });

    test('thrown validation errors carry the typed code', () async {
      final FirebaseAnalytics analytics = FirebaseAnalytics.test(
        _app(),
        measurementId: 'G-TEST1234',
        transport: AnalyticsTransport.direct(apiSecret: 's'),
        onWarning: (_) {},
        httpClient: MockClient(
          (http.Request _) async => http.Response('', 204),
        ),
      );
      addTearDown(analytics.close);
      await expectLater(
        analytics.logEvent(name: '1bad'),
        throwsA(
          isA<FirebaseAnalyticsException>().having(
            (FirebaseAnalyticsException e) => e.kind,
            'kind',
            AnalyticsErrorCode.invalidEventName,
          ),
        ),
      );
    });
  });

  group('FirebaseAnalytics.test', () {
    test('takes the clock, random and http client hooks', () async {
      final List<http.Request> requests = <http.Request>[];
      final FirebaseAnalytics analytics = FirebaseAnalytics.test(
        _app(),
        measurementId: 'G-TEST1234',
        transport: AnalyticsTransport.direct(apiSecret: 's'),
        onWarning: (_) {},
        clock: () => DateTime.utc(2030),
        httpClient: MockClient((http.Request r) async {
          requests.add(r);
          return http.Response('', 204);
        }),
      );
      await analytics.logEvent(name: 'level_up');
      await analytics.close();
      expect(requests, hasLength(1));
    });

    test('the main constructor still takes an httpClient', () async {
      final List<http.Request> requests = <http.Request>[];
      final FirebaseAnalytics analytics = FirebaseAnalytics(
        _app(),
        measurementId: 'G-TEST1234',
        transport: AnalyticsTransport.direct(apiSecret: 's'),
        onWarning: (_) {},
        httpClient: MockClient((http.Request r) async {
          requests.add(r);
          return http.Response('', 204);
        }),
      );
      await analytics.logEvent(name: 'level_up');
      await analytics.close();
      expect(requests, hasLength(1));
    });

    test('keeps the validation of the main constructor', () {
      expect(
        () => FirebaseAnalytics.test(
          _app(),
          measurementId: 'nope',
          transport: AnalyticsTransport.direct(apiSecret: 's'),
        ),
        throwsArgumentError,
      );
    });
  });

  group('value types', () {
    test('AnalyticsDevice.copyWith replaces only the given fields', () {
      const AnalyticsDevice device = AnalyticsDevice(
        category: DeviceCategory.desktop,
        model: 'Box',
      );
      final AnalyticsDevice copy = device.copyWith(browser: 'Chrome');
      expect(copy.category, DeviceCategory.desktop);
      expect(copy.model, 'Box');
      expect(copy.browser, 'Chrome');
      expect(device.copyWith(), device);
      expect(copy, isNot(device));
      expect(copy.hashCode, device.copyWith(browser: 'Chrome').hashCode);
    });

    test('AnalyticsUserLocation.copyWith and equality', () {
      const AnalyticsUserLocation place = AnalyticsUserLocation(
        countryId: 'FR',
      );
      final AnalyticsUserLocation copy = place.copyWith(city: 'Paris');
      expect(copy.countryId, 'FR');
      expect(copy.city, 'Paris');
      expect(copy, place.copyWith(city: 'Paris'));
      expect(copy.hashCode, place.copyWith(city: 'Paris').hashCode);
      expect(copy, isNot(place));
      expect(copy.toString(), contains('Paris'));
    });
  });
}
