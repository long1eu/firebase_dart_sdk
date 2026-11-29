// The capped send of the fetch, through the transport's sendCapped: the 304, refused redirects,
// answers from another origin, and the cancel of abortAll.
import 'dart:async';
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

FetchClient _fetchClient(http.Client client) => FetchClient(
  client: client,
  origin: _origin,
  projectId: 'project',
  apiKey: 'api-key',
  appId: '1:1:web:1',
  extraHeaders: const <String, String>{},
  clock: DateTime.now,
);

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

  for (final int status in <int>[200, 304]) {
    test(
      '5.11 rule 5: a $status from another origin (a followed redirect) is refused as fetch-status',
      () async {
        final _Client client = _Client(
          (http.BaseRequest request) async => _answer(
            status,
            body: '{"state":"UPDATE","entries":{"k":"stolen"}}',
            url: Uri.parse('https://elsewhere.test/'),
          ),
        );

        final FirebaseRemoteConfigException error = _failure(
          await _fetchClient(client).fetch(_request),
        );

        expect(error.code, 'fetch-status');
        expect((error as RemoteConfigServerException).httpStatus, status);
        expect(error.message, contains('redirect'));
      },
    );
  }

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
