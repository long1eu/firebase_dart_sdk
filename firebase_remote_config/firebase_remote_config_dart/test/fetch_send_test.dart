// The capped send of the fetch, through the transport's sendCapped: the 304, refused redirects,
// answers from another origin, and the cancel of abortAll.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show TransportException, TransportFailure;
import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';
import 'package:firebase_remote_config_dart/src/fetch_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

final Uri _origin = Uri.parse('https://firebaseremoteconfig.googleapis.com');

const FetchRequest _request = FetchRequest(
  installationId: 'fid',
  installationToken: 'fis-token',
  languageCode: 'en',
  customSignals: <String, String>{},
  fetchType: 'BASE/1',
  deadline: Duration(seconds: 5),
  etag: 'etag-1',
);

/// A response that says it came from [url], as a client that followed a redirect gives.
final class _ResponseWithUrl extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _ResponseWithUrl(
    super.stream,
    super.statusCode, {
    required this.url,
    super.headers,
  });

  @override
  final Uri url;
}

/// A client that answers each request with [respond].
final class _Client extends http.BaseClient {
  _Client(this.respond);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  respond;
  final List<http.BaseRequest> requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return respond(request);
  }
}

FetchClient _fetchClient(
  http.Client client, {
  Map<String, String> extraHeaders = const <String, String>{},
}) => FetchClient(
  client: client,
  origin: _origin,
  projectId: 'project',
  apiKey: 'api-key',
  appId: '1:1:web:1',
  extraHeaders: extraHeaders,
  clock: DateTime.now,
);

/// Headers that throw [error] when the request is built: the one way, short of the transport itself,
/// to make the send fail with an exception the transport did not build from a response.
final class _ThrowingHeaders extends MapBase<String, String> {
  _ThrowingHeaders(this.error);

  final Exception error;

  @override
  String? operator [](Object? key) => throw error;

  @override
  void operator []=(String key, String value) => throw error;

  @override
  void clear() => throw error;

  @override
  Iterable<String> get keys => throw error;

  @override
  Iterable<MapEntry<String, String>> get entries => throw error;

  @override
  void forEach(void Function(String key, String value) action) => throw error;

  @override
  String? remove(Object? key) => throw error;
}

Matcher _isRefusal(int status) => isA<TransportException>()
    .having(
      (TransportException e) => e.failure,
      'failure',
      TransportFailure.redirected,
    )
    .having((TransportException e) => e.statusCode, 'statusCode', status);

http.StreamedResponse _answer(
  int status, {
  String body = '',
  Map<String, String> headers = const <String, String>{},
  Uri? url,
}) {
  final Stream<List<int>> stream = Stream<List<int>>.value(utf8.encode(body));
  return url == null
      ? http.StreamedResponse(stream, status, headers: headers)
      : _ResponseWithUrl(stream, status, url: url, headers: headers);
}

const String _errorBody =
    '{"error":{"code":302,"status":"MOVED","message":"server text"}}';

FirebaseRemoteConfigException _failure(FetchOutcome outcome) =>
    (outcome as FetchFailed).error;

void main() {
  test('5.5 a same-origin 304 with an ETag is FetchUnchanged', () async {
    final _Client client = _Client(
      (http.BaseRequest request) async => _answer(
        304,
        headers: <String, String>{'etag': 'etag-1'},
        url: request.url,
      ),
    );

    final FetchOutcome outcome = await _fetchClient(client).fetch(_request);

    expect(outcome, isA<FetchUnchanged>());
    expect(client.requests.single.headers['If-None-Match'], 'etag-1');
  });

  for (final int status in <int>[301, 302, 307]) {
    test(
      '5.5 a $status is fetch-status with its status, the redirect message and no server text',
      () async {
        final _Client client = _Client(
          (http.BaseRequest request) async => _answer(
            status,
            body: _errorBody,
            headers: <String, String>{'location': 'https://elsewhere.test/'},
          ),
        );

        final FirebaseRemoteConfigException error = _failure(
          await _fetchClient(client).fetch(_request),
        );

        expect(error.code, 'fetch-status');
        expect(error, isA<RemoteConfigServerException>());
        final RemoteConfigServerException server =
            error as RemoteConfigServerException;
        expect(server.httpStatus, status);
        expect(server.serverStatus, isNull);
        expect(server.serverMessage, isNull);
        expect(error.message, contains('redirect'));
        expect(client.requests.single.followRedirects, isFalse);
      },
    );
  }

  for (final int status in <int>[
    200,
    304,
    400,
    401,
    403,
    404,
    409,
    429,
    500,
    503,
  ]) {
    test(
      '5.11 rule 5: a $status from another origin (a followed redirect) is refused as fetch-status',
      () async {
        final _Client client = _Client(
          (http.BaseRequest request) async => _answer(
            status,
            body: status == 200 || status == 304
                ? '{"state":"UPDATE","entries":{"k":"stolen"}}'
                : _errorBody,
            url: Uri.parse('https://elsewhere.test/'),
          ),
        );

        final FirebaseRemoteConfigException error = _failure(
          await _fetchClient(client).fetch(_request),
        );

        // A foreign 429 is not the server's throttle: fetch-status, as every other refused answer.
        expect(error.code, 'fetch-status');
        expect(error, isA<RemoteConfigServerException>());
        final RemoteConfigServerException server =
            error as RemoteConfigServerException;
        expect(server.httpStatus, status);
        expect(server.serverStatus, isNull);
        expect(server.serverMessage, isNull);
        expect(server.throttledUntil, isNull);
        expect(error.message, contains('redirect'));
        expect(error.cause, _isRefusal(status));
        expect(client.requests, hasLength(1));
      },
    );
  }

  test('5.5 a same-origin 429 is fetch-throttle with its server text', () async {
    final _Client client = _Client(
      (http.BaseRequest request) async => _answer(
        429,
        body:
            '{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":"slow down"}}',
        url: request.url,
      ),
    );

    final FirebaseRemoteConfigException error = _failure(
      await _fetchClient(client).fetch(_request),
    );

    expect(error.code, 'fetch-throttle');
    final RemoteConfigServerException server =
        error as RemoteConfigServerException;
    expect(server.httpStatus, 429);
    expect(server.serverStatus, 'RESOURCE_EXHAUSTED');
    expect(error.cause, isNull);
  });

  test(
    '5.5 a redirect refusal without a status is fetch-client-network, not a TypeError',
    () async {
      const TransportException refusal = TransportException(
        TransportFailure.redirected,
      );
      final _Client client = _Client(
        (http.BaseRequest request) async => _answer(200),
      );

      final FirebaseRemoteConfigException error = _failure(
        await _fetchClient(
          client,
          extraHeaders: _ThrowingHeaders(refusal),
        ).fetch(_request),
      );

      expect(error.code, 'fetch-client-network');
      expect(error, isA<RemoteConfigClientException>());
      expect(error.cause, same(refusal));
      expect(client.requests, isEmpty);
    },
  );

  test(
    '5.4 abortAll ends a fetch in flight with fetch-client-network, even when the client ignores '
    'the abort',
    () async {
      final Completer<http.StreamedResponse> never =
          Completer<http.StreamedResponse>();
      final _Client client = _Client(
        (http.BaseRequest request) => never.future,
      );
      final FetchClient fetchClient = _fetchClient(client);

      final Future<FetchOutcome> outcome = fetchClient.fetch(_request);
      await pumpEventQueue();
      fetchClient.abortAll();

      final FirebaseRemoteConfigException error = _failure(
        await outcome.timeout(const Duration(seconds: 1)),
      );
      expect(error.code, 'fetch-client-network');
      expect(
        error.cause,
        isA<TransportException>().having(
          (TransportException e) => e.failure,
          'failure',
          TransportFailure.cancelled,
        ),
      );
    },
  );
}
