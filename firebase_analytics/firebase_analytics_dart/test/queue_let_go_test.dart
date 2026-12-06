// A client that the program let go without `close` gives the stored queue back once it is collected, and
// not before: what keeps it reachable (a batch timer, a retry, a request in the air) keeps the next client
// out.

@TestOn('vm')
library;

import 'dart:async';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

int _n = 0;

/// For the tests that pass only once a client was collected: collection has no deadline, so one that took
/// longer than the bound is tried again. A retry cannot make a test of the opposite (still refused) pass.
const int _gcRetries = 2;

/// A real app whose `onDeleteApp` counts who listens. Everything else is the app's own.
class _WatchedApp implements FirebaseApp {
  _WatchedApp(this._app);

  final FirebaseApp _app;

  /// The subscriptions to [onDeleteApp] that were not cancelled.
  int listeners = 0;

  @override
  Stream<String> get onDeleteApp {
    late final StreamSubscription<String> inner;
    late final StreamController<String> out;
    out = StreamController<String>(
      sync: true,
      onListen: () {
        listeners++;
        inner = _app.onDeleteApp.listen(out.add, onDone: out.close);
      },
      onCancel: () {
        listeners--;
        return inner.cancel();
      },
    );
    return out.stream;
  }

  @override
  String get name => _app.name;

  @override
  FirebaseOptions get options => _app.options;

  @override
  bool get outlivedHost => _app.outlivedHost;

  @override
  AuthTokenProvider get authProvider => _app.authProvider;

  @override
  AppCheckTokenProvider? get appCheckProvider => _app.appCheckProvider;

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FirebaseAnalytics _make(
  FirebaseApp app,
  AnalyticsStore store,
  Future<http.Response> Function(http.Request) answer, {
  Duration batchDelay = const Duration(hours: 1),
}) => FirebaseAnalytics.test(
  app,
  measurementId: 'G-TEST1234',
  transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
  store: store,
  onWarning: (AnalyticsWarning _) {},
  options: AnalyticsOptions(batchDelay: batchDelay),
  httpClient: MockClient(answer),
);

bool _isInUse(Object e) =>
    e is FirebaseAnalyticsException &&
    e.errorCode == AnalyticsErrorCode.clientInUse;

/// Allocates and waits, until [attempt] no longer throws `client-in-use`: after how many ms, or null when
/// it still does after [bound].
Future<int?> _untilFree(Future<void> Function() attempt, Duration bound) async {
  final Stopwatch watch = Stopwatch()..start();
  while (watch.elapsed < bound) {
    final List<List<int>> junk = <List<int>>[
      for (int j = 0; j < 300; j++) List<int>.filled(100000, j),
    ];
    junk.clear();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    try {
      await attempt();
      return watch.elapsedMilliseconds;
    } on FirebaseAnalyticsException catch (e) {
      if (!_isInUse(e)) {
        rethrow;
      }
    }
  }
  return null;
}

Future<http.Response> _ok(http.Request _) async => http.Response('', 204);
Future<http.Response> _down(http.Request _) async => http.Response('', 503);

void main() {
  late FirebaseApp app;
  late AnalyticsStore store;

  setUp(() {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: 'let-go-${_n++}',
    );
    addTearDown(app.delete);
    store = AnalyticsStore.memory();
  });

  // Whether the client had something to send, and whether it was sent, changes what still refers to it.
  for (final (String what, Future<void> Function(FirebaseAnalytics) use)
      in <(String, Future<void> Function(FirebaseAnalytics))>[
        (
          'logged and flushed',
          (FirebaseAnalytics x) async {
            await x.logEvent(name: 'first');
            await x.flush();
          },
        ),
        ('read only', (FirebaseAnalytics x) async => x.sessionId),
        (
          'opted out',
          (FirebaseAnalytics x) => x.setAnalyticsCollectionEnabled(false),
        ),
      ]) {
    test(
      'a client used ($what) and let go without close: the next one is '
      'refused, then works once the first is collected',
      () async {
        Future<void> once() async => use(_make(app, store, _ok));
        await once();
        final FirebaseAnalytics y = _make(app, store, _ok);
        await expectLater(
          y.sessionId,
          throwsA(predicate((Object e) => _isInUse(e))),
        );
        // Generous: collection has no deadline. It takes a second or two under allocation.
        final int? ms = await _untilFree(
          () async => y.sessionId,
          const Duration(seconds: 20),
        );
        expect(ms, isNotNull, reason: 'the first client was never collected');
        await y.logEvent(name: 'next');
        await y.close();
      },
      timeout: const Timeout(Duration(seconds: 60)),
      retry: _gcRetries,
    );
  }

  test(
    'a client that was collected: the delete of its app, later, does '
    'nothing and does not fail',
    () async {
      Future<void> once() async => _make(app, store, _ok).sessionId;
      await once();
      final FirebaseAnalytics y = _make(app, store, _ok);
      expect(
        await _untilFree(() async => y.sessionId, const Duration(seconds: 20)),
        isNotNull,
      );
      await y.logEvent(name: 'kept');
      await app.delete();
      expect(y.isClosed, isTrue);
    },
    timeout: const Timeout(Duration(seconds: 60)),
    retry: _gcRetries,
  );

  test(
    'a client that was collected no longer listens to the delete of its '
    'app',
    () async {
      final _WatchedApp watched = _WatchedApp(app);
      Future<void> once() async => _make(watched, store, _ok).sessionId;
      await once();
      expect(watched.listeners, 1);
      final FirebaseAnalytics y = _make(watched, store, _ok);
      expect(watched.listeners, 2);
      expect(
        await _untilFree(() async => y.sessionId, const Duration(seconds: 20)),
        isNotNull,
      );
      // The first was collected: what released the queue cancelled its subscription too.
      expect(watched.listeners, 1, reason: 'only that of the second client');
      await y.close();
      expect(watched.listeners, 0);
    },
    timeout: const Timeout(Duration(seconds: 60)),
    retry: _gcRetries,
  );

  test('one client per call, as a helper function would make them: the second '
      'call throws client-in-use', () async {
    Future<void> track(String event) => _make(
      app,
      store,
      _ok,
      batchDelay: const Duration(seconds: 5),
    ).logEvent(name: event);
    await track('one');
    await expectLater(
      track('two'),
      throwsA(predicate((Object e) => _isInUse(e))),
    );
  });

  test('limit: an event that waits for the batch delay keeps the client let '
      'go, and the next one out, until it was sent', () async {
    Future<void> once() async => _make(
      app,
      store,
      _ok,
      batchDelay: const Duration(seconds: 1),
    ).logEvent(name: 'first');
    await once();
    final FirebaseAnalytics y = _make(app, store, _ok);
    final int? ms = await _untilFree(
      () => y.logEvent(name: 'next'),
      const Duration(seconds: 20),
    );
    expect(ms, isNotNull);
    // Not at the attempts made before the batch delay was over.
    expect(ms, greaterThan(700));
    await y.close();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('limit: with an endpoint that fails, the retries keep the client let '
      'go for as long as they go on', () async {
    int requests = 0;
    Future<void> once() async => _make(app, store, (http.Request request) {
      requests++;
      return _down(request);
    }, batchDelay: const Duration(milliseconds: 100)).logEvent(name: 'first');
    await once();
    final FirebaseAnalytics y = _make(app, store, _down);
    // Longer than the first retry waits (1 to 2 seconds): a later one is pending by then.
    final int? ms = await _untilFree(
      () => y.logEvent(name: 'next'),
      const Duration(seconds: 3),
    );
    expect(ms, isNull, reason: 'pins the documented limit');
    expect(requests, greaterThan(0));
    await y.close();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('limit: a request in the air keeps the client let go until it is '
      'answered', () async {
    final Completer<http.Response> net = Completer<http.Response>();
    Future<void> once() async {
      final FirebaseAnalytics x = _make(app, store, (_) => net.future);
      await x.logEvent(name: 'first');
      unawaited(x.flush());
    }

    await once();
    final FirebaseAnalytics y = _make(app, store, _ok);
    expect(
      await _untilFree(
        () => y.logEvent(name: 'next'),
        const Duration(seconds: 2),
      ),
      isNull,
    );
    net.complete(http.Response('', 204));
    expect(
      await _untilFree(
        () => y.logEvent(name: 'next'),
        const Duration(seconds: 20),
      ),
      isNotNull,
    );
    await y.close();
  }, timeout: const Timeout(Duration(seconds: 60)));
}
