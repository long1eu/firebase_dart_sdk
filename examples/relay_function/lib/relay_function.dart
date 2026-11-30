/// A relay of `package:shelf` (`relay_guard` and the handler behind it) on `function_server`.
library;

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show exit;
import 'dart:typed_data' show Uint8List;

import 'package:function_server/function_server.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

/// A setting that is missing or wrong. Names the variable only, never its value.
final class BadSetting implements Exception {
  const BadSetting(this.name);

  final String name;

  @override
  String toString() => 'Missing or wrong setting: $name';
}

/// What [make] makes; a [BadSetting] ends the process with 64, named, before anything listens.
Future<Handler> configured(Handler Function() make) async {
  String wrong = 'unknown';
  try {
    return make();
  } on BadSetting catch (e) {
    wrong = e.name;
  } on Object {
    // Nothing of it is shown.
  }
  try {
    await log('configuration', <String, Object>{
      'parameter': wrong,
    }).timeout(const Duration(seconds: 1));
  } finally {
    exit(64);
  }
}

/// The only headers of a request that a relay sees. The address of the caller is not among them: with App Check
/// required, no limit of `relayGuard` goes by it.
const List<String> _headers = <String>[
  'content-type',
  'x-firebase-appcheck',
  'authorization',
];

const String _key = 'relay_function.exchange';
final Object _zoneKey = Object();

/// The `readBody` for `relayGuard`: the server reads the body, with its cap and the only deadline there is.
Future<({Uint8List? bytes, int? refusal})> readBody(Request request) async {
  final Body body = await (request.context[_key]! as Exchange).read();
  return body.refusal == null
      ? (bytes: body.bytes, refusal: null)
      : (bytes: null, refusal: body.refusal);
}

/// [relay] as a handler of the server. Its body comes from [readBody] and from nowhere else: reading the request
/// itself throws. A relay that throws, or answers what cannot be sent as it is ([_answer]), is a 503, which
/// clients retry.
Future<Answer> Function(Exchange) serve(Handler relay) => (Exchange x) async {
  if (x.uri.hasAuthority || !x.uri.path.startsWith('/')) {
    return _plain(404);
  }
  final Request request;
  try {
    request = Request(
      x.method,
      Uri(scheme: 'http', host: 'relay', path: x.uri.path, query: x.uri.query),
      headers: <String, String>{
        // All of them: of two tokens none must be taken for "no token".
        for (final String name in _headers) name: ?x.headers[name]?.join(', '),
        if (x.contentLength >= 0) 'content-length': '${x.contentLength}',
      },
      body: Stream<List<int>>.error(StateError('not by readBody')),
      context: <String, Object>{_key: x},
    );
  } on Object {
    return _plain(400); // nothing shelf can hold
  }
  try {
    request.mimeType;
  } on Object {
    return _plain(415); // not a type
  }
  final Completer<void> over = Completer<void>();
  x.whenOver(over.complete);
  try {
    return await _answer(
      await runZoned(
        () async => relay(request),
        zoneValues: <Object?, Object?>{_zoneKey: (x, over.future)},
      ),
    );
  } on Object catch (e) {
    unawaited(log('relay', <String, Object>{'type': '${e.runtimeType}'}));
    return _plain(503, retryAfter: _later);
  }
};

/// [response], as the server sends it. Throws rather than lose something: for a header the server cannot be given,
/// and for a body whose length is not known. `Connection: close` and the length are the server's own doing.
Future<Answer> _answer(Response response) async {
  String? retry, allow, type, policy, referrer, location;
  response.headers.forEach((String name, String value) {
    switch (name.toLowerCase()) {
      case 'retry-after':
        retry = value;
      case 'allow':
        allow = value;
      case 'content-type':
        type = value;
      case 'content-security-policy':
        policy = value;
      case 'referrer-policy':
        referrer = value;
      case 'location':
        location = value;
      case 'content-length':
        break;
      case 'connection' when value == 'close':
        break;
      default:
        throw ArgumentError('a header');
    }
  });
  if (response.contentLength == null) {
    throw ArgumentError('a streamed body');
  }
  final String body = await response.readAsString(utf8);
  final Duration? retryAfter = retry == null
      ? null
      : Duration(seconds: int.parse(retry!));
  if (body.isEmpty &&
      response.statusCode >= 400 &&
      (type, policy, referrer, location) == (null, null, null, null)) {
    return _plain(response.statusCode, retryAfter: retryAfter, allow: allow);
  }
  return Answer(
    response.statusCode,
    body: body,
    contentType: type,
    retryAfter: retryAfter,
    allow: allow,
    contentSecurityPolicy: policy,
    referrerPolicy: referrer,
    location: location == null ? null : Uri.parse(location!),
  );
}

/// A refusal with the body `{}`: without a body, dart:io would send nothing of it before the server's linger is over
/// (a second, and a reset can overtake it then). A 204 comes after the whole body, where nothing lingers.
Answer _plain(int status, {Duration? retryAfter, String? allow}) => Answer.json(
  status,
  const <String, Object>{},
  retryAfter: retryAfter,
  allow: allow,
);

/// What the server answers in the relay's place. The clients keep what they sent and try again.
final Answer timedOut = _plain(504, retryAfter: _later);
final Answer failed = _plain(500, retryAfter: _later);

const Duration _later = Duration(minutes: 1);

/// The client a relay forwards with: nothing is sent for a request that has its answer, and what is on its way
/// when the answer goes out is broken off.
final class ForwardClient extends http.BaseClient {
  ForwardClient([http.Client? inner]) : _inner = inner ?? http.Client();

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final (Exchange x, Future<void> over) =
        Zone.current[_zoneKey]! as (Exchange, Future<void>);
    final List<int> body = await request.finalize().toBytes();
    if (x.over) {
      throw http.ClientException('answered already');
    }
    return _inner.send(
      http.AbortableRequest(
          request.method,
          request.url,
          abortTrigger: Future.any<void>(<Future<void>>[
            over,
            if (request case http.Abortable(:final Future<void> abortTrigger?))
              abortTrigger,
          ]),
        )
        ..followRedirects = request.followRedirects
        ..headers.addAll(request.headers)
        ..bodyBytes = body,
    );
  }
}

/// The log of a relay. Only what says how Google answered, or failed to: these lines are constants and types.
/// Why a caller was refused is not logged: anyone can cause it as often as they like, and the line may hold
/// what they sent. The status is in the request log of Cloud Run.
void relayLog(String note) {
  if (_logged.hasMatch(note)) {
    unawaited(log('relay', <String, Object>{'note': note}));
  }
}

final RegExp _logged = RegExp(
  r'^(Error Reporting|Google Analytics|no access token|could not check the tokens) [ ()\w]+$',
);
