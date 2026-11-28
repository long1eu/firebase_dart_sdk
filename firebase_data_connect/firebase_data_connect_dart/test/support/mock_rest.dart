/// A scripted `http.Client` for the REST transport: it records every request and answers each
/// from a script with responses that carry their URL (`http.BaseResponseWithUrl`), which
/// `MockClient.streaming` drops.
///
/// ```dart
/// final MockRestClient client = MockRestClient()
///   ..json(200, <String, Object?>{'data': <String, Object?>{}})
///   ..clientException('connection refused');
/// ```
///
/// Each `send` takes the next scripted reply; with none left it answers [MockRestClient.fallback].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// A request [MockRestClient] received, with its body read.
final class RecordedRequest {
  RecordedRequest._(this.request, this.body);

  /// The request as sent.
  final http.BaseRequest request;

  /// The body bytes.
  final Uint8List body;

  /// The method.
  String get method => request.method;

  /// The URL, with its query.
  Uri get url => request.url;

  /// The headers; `package:http` keeps their keys as set, so look them up with [header].
  Map<String, String> get headers => request.headers;

  /// Whether the request lets the client follow redirects.
  bool get followRedirects => request.followRedirects;

  /// The value of the header [name], matched without case; null when absent.
  String? header(String name) {
    final String lower = name.toLowerCase();
    for (final MapEntry<String, String> entry in request.headers.entries) {
      if (entry.key.toLowerCase() == lower) {
        return entry.value;
      }
    }
    return null;
  }

  /// The body decoded as UTF-8 JSON.
  Object? get json => jsonDecode(utf8.decode(body));
}

/// A streamed response that carries the URL it came from, as the clients of `package:http` give.
final class MockRestResponse extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  /// A response from [url].
  MockRestResponse(
    super.stream,
    super.statusCode, {
    required this.url,
    super.headers,
    super.request,
    super.isRedirect,
  });

  @override
  final Uri url;
}

/// One scripted reply of [MockRestClient]: the response (or failure) for a request.
typedef MockReply = Future<http.StreamedResponse> Function(http.BaseRequest);

/// An `http.Client` whose replies a test scripts; it records every request in [requests].
///
/// An `http.Abortable` request whose trigger completes before its reply fails with
/// `http.RequestAbortedException`, as the clients of `package:http` do.
final class MockRestClient extends http.BaseClient {
  /// A client with an empty script.
  MockRestClient();

  /// Every request, with its body, in order.
  final List<RecordedRequest> requests = <RecordedRequest>[];

  /// The completers of the replies scripted with [hold], in order; complete one with a response
  /// (for example from [response]) or an error.
  final List<Completer<http.StreamedResponse>> held =
      <Completer<http.StreamedResponse>>[];

  /// How many times [close] was called.
  int closeCount = 0;

  /// How many requests were aborted through their trigger.
  int abortCount = 0;

  /// What a request gets when the script is empty: 200 with `{"data":{}}`.
  MockReply fallback = _bytesReply(200, utf8.encode('{"data":{}}'), null);

  final List<MockReply> _script = <MockReply>[];

  /// Whether [close] was called; a later [send] throws an `http.ClientException`, as `IOClient`
  /// does, and records nothing.
  bool get isClosed => closeCount > 0;

  /// The scripted replies not yet used.
  int get pending => _script.length;

  /// Scripts a reply with [status] and [body] encoded as JSON.
  void json(
    int status,
    Object? body, {
    Map<String, String> headers = const <String, String>{
      'content-type': 'application/json',
    },
    Uri? url,
  }) =>
      bytes(status, utf8.encode(jsonEncode(body)), headers: headers, url: url);

  /// Scripts a reply with [status] and [body] as UTF-8 text.
  void text(
    int status,
    String body, {
    Map<String, String> headers = const <String, String>{},
    Uri? url,
  }) => bytes(status, utf8.encode(body), headers: headers, url: url);

  /// Scripts a reply with [status] and [body]; [url] overrides the URL the response says it came
  /// from (the request's by default).
  void bytes(
    int status,
    List<int> body, {
    Map<String, String> headers = const <String, String>{},
    Uri? url,
  }) => _script.add(_bytesReply(status, body, url, headers));

  /// Scripts a reply with [status] whose body is [body] (for slow or endless bodies).
  void stream(
    int status,
    Stream<List<int>> body, {
    Map<String, String> headers = const <String, String>{},
  }) => _script.add(
    (http.BaseRequest request) async =>
        response(request, status, body, headers: headers),
  );

  /// Scripts a redirect with [status] to [location], unfollowed (as with `followRedirects` false).
  void redirect(Uri location, {int status = 302}) => _script.add(
    (http.BaseRequest request) async => MockRestResponse(
      const Stream<List<int>>.empty(),
      status,
      url: request.url,
      headers: <String, String>{'location': location.toString()},
      request: request,
      isRedirect: true,
    ),
  );

  /// Scripts a `send` that fails with [error].
  void throwError(Object error) => _script.add(
    (http.BaseRequest _) => Future<http.StreamedResponse>.error(error),
  );

  /// Scripts an `http.ClientException` with [message] and the request's URL (which may hold
  /// `?key=`), as `IOClient` and `BrowserClient` raise.
  void clientException(String message) => _script.add(
    (http.BaseRequest request) => Future<http.StreamedResponse>.error(
      http.ClientException(message, request.url),
    ),
  );

  /// Scripts an `http.RequestAbortedException` for the request's URL.
  void aborted() => _script.add(
    (http.BaseRequest request) => Future<http.StreamedResponse>.error(
      http.RequestAbortedException(request.url),
    ),
  );

  /// Scripts a reply that waits until the test completes its entry of [held]; an abort of the
  /// request fails it first.
  void hold() => _script.add((http.BaseRequest _) {
    final Completer<http.StreamedResponse> completer =
        Completer<http.StreamedResponse>();
    held.add(completer);
    return completer.future;
  });

  /// A response to [request] with [status] and [body], for completing an entry of [held].
  MockRestResponse response(
    http.BaseRequest request,
    int status,
    Stream<List<int>> body, {
    Map<String, String> headers = const <String, String>{},
  }) => MockRestResponse(
    body,
    status,
    url: request.url,
    headers: headers,
    request: request,
  );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (isClosed) {
      // As `IOClient`: a closed client sends nothing.
      throw http.ClientException(
        'HTTP request failed. Client is already closed.',
        request.url,
      );
    }
    final Uint8List body = await request.finalize().toBytes();
    requests.add(RecordedRequest._(request, body));
    final MockReply reply = _script.isEmpty ? fallback : _script.removeAt(0);
    final Future<void>? trigger = switch (request) {
      http.Abortable(:final Future<void>? abortTrigger) => abortTrigger,
      _ => null,
    };
    if (trigger == null) {
      return reply(request);
    }
    final Completer<http.StreamedResponse> result =
        Completer<http.StreamedResponse>();
    unawaited(
      trigger.then((void _) {
        abortCount++;
        if (!result.isCompleted) {
          result.completeError(http.RequestAbortedException(request.url));
        }
      }),
    );
    unawaited(
      reply(request).then(
        (http.StreamedResponse value) {
          if (!result.isCompleted) {
            result.complete(value);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!result.isCompleted) {
            result.completeError(error, stackTrace);
          }
        },
      ),
    );
    return result.future;
  }

  @override
  void close() {
    closeCount++;
  }
}

MockReply _bytesReply(
  int status,
  List<int> body,
  Uri? url, [
  Map<String, String> headers = const <String, String>{},
]) =>
    (http.BaseRequest request) async => MockRestResponse(
      Stream<List<int>>.value(body),
      status,
      url: url ?? request.url,
      headers: headers,
      request: request,
    );
