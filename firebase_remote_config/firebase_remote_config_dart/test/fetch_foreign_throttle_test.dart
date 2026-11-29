// A fetch answered from another origin (a client that followed a redirect) is refused by the
// transport. Its status is kept for the caller, but it is not the server's: a foreign 429 or 503 opens
// no throttle window, while the same statuses from the server's own origin still do.
import 'package:fake_async/fake_async.dart';
import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/error_fields.dart';
import 'support/fakes.dart';
import 'support/rc_fetch_harness.dart';

void main() {
  for (final int status in <int>[429, 503]) {
    fakeTest(
      '5.11 rule 5: a $status from another origin is fetch-status and does not throttle the next '
      'fetch',
      (FakeAsync async, Harness h) {
        final RcEnv env = h.env();
        final _OriginSwitch client = _OriginSwitch(env.backend.client);
        final FirebaseRemoteConfig remoteConfig = _remoteConfig(h, env, client);
        env.backend.enqueue(FakeRoute.fetch, FakeAnswer.status(status));
        client.foreign = true;

        final FirebaseRemoteConfigException error = h.rcError(
          remoteConfig.fetch(),
        );
        expect(error.code, 'fetch-status');
        expect(error.httpStatus, status);
        expect(error.throttledUntil, isNull);
        expect(remoteConfig.info.throttledUntil, isNull);

        client.foreign = false;
        env.backend.enqueue(
          FakeRoute.fetch,
          FakeAnswer.fetch(entries: <String, String>{'a': '1'}),
        );
        expect(h.settle(remoteConfig.fetch()), FetchResult.updated);
        expect(env.backend.requestsTo(FakeRoute.fetch), hasLength(2));
        h.settle(remoteConfig.close());
      },
    );

    fakeTest(
      '5.5 a $status from the server\'s own origin still throttles the next fetch',
      (FakeAsync async, Harness h) {
        final RcEnv env = h.env();
        final _OriginSwitch client = _OriginSwitch(env.backend.client);
        final FirebaseRemoteConfig remoteConfig = _remoteConfig(h, env, client);
        env.backend.enqueue(FakeRoute.fetch, FakeAnswer.status(status));
        final DateTime failedAt = h.now();

        final FirebaseRemoteConfigException error = h.rcError(
          remoteConfig.fetch(),
        );
        expect(error.code, status == 429 ? 'fetch-throttle' : 'fetch-status');
        expect(error.throttledUntil, failedAt.add(const Duration(minutes: 2)));

        expect(h.rcError(remoteConfig.fetch()).code, 'fetch-throttle');
        expect(env.backend.requestsTo(FakeRoute.fetch), hasLength(1));
        h.settle(remoteConfig.close());
      },
    );
  }
}

FirebaseRemoteConfig _remoteConfig(Harness h, RcEnv env, http.Client client) =>
    FirebaseRemoteConfig.test(
      env.app,
      installations: env.installations,
      httpClient: client,
      languageCode: 'en-US',
      clock: h.now,
      random: () => 0.5,
    );

/// Passes requests to [inner]; while [foreign] is set, a fetch answer says it came from another
/// origin, as a client that followed a redirect gives.
final class _OriginSwitch extends http.BaseClient {
  _OriginSwitch(this.inner);

  final http.Client inner;
  bool foreign = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final http.StreamedResponse response = await inner.send(request);
    if (!foreign || !request.url.path.endsWith('firebase:fetch')) {
      return response;
    }
    return _FromElsewhere(response.stream, response.statusCode);
  }
}

final class _FromElsewhere extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _FromElsewhere(super.stream, super.statusCode);

  @override
  Uri get url => Uri.parse('https://evil.example/v1/projects/x/namespaces');
}
