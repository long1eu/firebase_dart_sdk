// The user of an event and the token of its request are answered by one provider: the one the client was
// created with, and only without one that of the app.

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _Auth extends AuthTokenProvider {
  _Auth(this.uid, this.tag);

  @override
  String uid;
  final String tag;

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async =>
      GetTokenResult('token-$tag-of-$uid');

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

int _n = 0;

void main() {
  /// Logs one event and flushes: the `Authorization` of each request, then the number of events still queued.
  Future<String> run({required _Auth? onApp, required _Auth? onClient}) async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: 'provider-${_n++}',
    );
    addTearDown(app.delete);
    if (onApp != null) {
      app.authProvider = onApp;
    }
    final List<String> sent = <String>[];
    final FirebaseAnalytics analytics = FirebaseAnalytics.test(
      app,
      measurementId: 'G-TEST1234',
      transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
      authProvider: onClient,
      onWarning: (AnalyticsWarning _) {},
      options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
      httpClient: MockClient((http.Request request) async {
        sent.add(request.headers['authorization'] ?? 'none');
        return http.Response('', 204);
      }),
    );
    await analytics.logEvent(name: 'e');
    await analytics.flush();
    final int queued = await analytics.queuedEventCount;
    await analytics.close();
    return '${sent.join(',')}; $queued';
  }

  test(
    'another user on the app: delivered with the client provider\'s token',
    () async {
      expect(
        await run(onApp: _Auth('bob', 'app'), onClient: _Auth('alice', 'own')),
        'Bearer token-own-of-alice; 0',
      );
    },
  );

  test('the same uid on the app, from another provider object: the client '
      'provider\'s token', () async {
    expect(
      await run(onApp: _Auth('u1', 'app'), onClient: _Auth('u1', 'own')),
      'Bearer token-own-of-u1; 0',
    );
  });

  test(
    'no provider on the app: delivered with the client provider\'s token',
    () async {
      expect(
        await run(onApp: null, onClient: _Auth('alice', 'own')),
        'Bearer token-own-of-alice; 0',
      );
    },
  );

  test('no provider on the client: that of the app', () async {
    expect(
      await run(onApp: _Auth('bob', 'app'), onClient: null),
      'Bearer token-app-of-bob; 0',
    );
  });

  test('no provider at all: sent as nobody', () async {
    expect(await run(onApp: null, onClient: null), 'none; 0');
  });

  test('AnalyticsEventUser.of reads the provider it is given, and an app as '
      'the provider is nobody', () async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: 'provider-${_n++}',
    );
    addTearDown(app.delete);
    final List<String> sent = <String>[];
    final _Auth own = _Auth('alice', 'own');
    final FirebaseAnalytics analytics = FirebaseAnalytics.test(
      app,
      measurementId: 'G-TEST1234',
      transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
      authProvider: own,
      onWarning: (AnalyticsWarning _) {},
      options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
      httpClient: MockClient((http.Request request) async {
        sent.add(request.headers['authorization'] ?? 'none');
        return http.Response('', 204);
      }),
    );
    // The app has no provider, so it is its own: a label read from it is nobody, and goes without a token.
    await analytics.logEvent(
      name: 'of_nobody',
      user: AnalyticsEventUser.of(() => app.authProvider),
    );
    await analytics.flush();
    expect(sent, <String>['none']);
    // A label of another uid never picks a token: the event waits for that user on the client's provider.
    await analytics.logEvent(
      name: 'of_bob',
      user: AnalyticsEventUser.of(() => _Auth('bob', 'elsewhere')),
    );
    await analytics.flush();
    expect(sent, <String>['none']);
    expect(await analytics.queuedEventCount, 1);
    own.uid = 'bob';
    await analytics.flush();
    expect(sent, <String>['none', 'Bearer token-own-of-bob']);
    await analytics.close();
  });
}
