// A fake callable server behind an http.Client: it records each request and
// answers by the function name (the last path segment of the URL) from what
// the test scripted, as the callable protocol does.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A recorded request.
class Recorded {
  Recorded(this.request, this.body);

  final http.BaseRequest request;
  final String body;

  Uri get url => request.url;

  /// The header [name] (lowercase), or null.
  String? header(String name) => request.headers[name];

  /// The `data` field of the JSON body.
  Object? get data => (jsonDecode(body) as Map<String, Object?>)['data'];

  /// The token of `Authorization: Bearer <token>`, or null.
  String? get bearer {
    return header('authorization')?.substring('Bearer '.length);
  }
}

/// How the server answers a function.
sealed class Answer {
  const Answer();
}

/// `{"result": value}`.
final class Returns extends Answer {
  const Returns(this.value);

  final Object? value;
}

/// An `HttpsError` with [status] (`NOT_FOUND`, ...) and HTTP [httpStatus].
final class Fails extends Answer {
  const Fails(this.status, this.httpStatus, this.message, [this.details]);

  final String status;
  final int httpStatus;
  final String message;
  final Object? details;
}

/// A server-sent event stream: the [chunks] as messages, then [result]. With
/// [live] the body stays open until the test closes it.
final class Streams extends Answer {
  Streams(this.chunks, {this.result, this.live = false});

  final List<Object?> chunks;
  final Object? result;
  final bool live;

  /// The body of the last request answered with this, while [live].
  StreamController<List<int>>? body;
}

/// An answer that never comes.
final class Hangs extends Answer {
  const Hangs();
}

class FakeServer {
  FakeServer() {
    client = MockClient.streaming(_handle);
  }

  late final http.Client client;

  final List<Recorded> requests = <Recorded>[];

  /// The answer of each function name; a name without one returns its data.
  final Map<String, Answer> answers = <String, Answer>{};

  void reset() {
    requests.clear();
    answers.clear();
  }

  Future<http.StreamedResponse> _handle(
    http.BaseRequest request,
    http.ByteStream bodyStream,
  ) async {
    final String body = await bodyStream.bytesToString();
    final Recorded recorded = Recorded(request, body);
    requests.add(recorded);
    final Answer answer =
        answers[request.url.pathSegments.lastOrNull ?? ''] ??
        _Echo(recorded.data);
    switch (answer) {
      case _Echo(:final Object? data):
        return _json(200, <String, Object?>{'result': data});
      case Returns(:final Object? value):
        return _json(200, <String, Object?>{'result': value});
      case Fails():
        return _json(answer.httpStatus, <String, Object?>{
          'error': <String, Object?>{
            'status': answer.status,
            'message': answer.message,
            if (answer.details != null) 'details': answer.details,
          },
        });
      case Hangs():
        return Completer<http.StreamedResponse>().future;
      case Streams():
        final StreamController<List<int>> out = StreamController<List<int>>();
        for (final Object? chunk in answer.chunks) {
          out.add(_event(<String, Object?>{'message': chunk}));
        }
        if (answer.live) {
          answer.body = out;
        } else {
          out.add(_event(<String, Object?>{'result': answer.result}));
          unawaited(out.close());
        }
        return http.StreamedResponse(
          out.stream,
          200,
          headers: <String, String>{'content-type': 'text/event-stream'},
        );
    }
  }

  static List<int> _event(Map<String, Object?> json) =>
      utf8.encode('data: ${jsonEncode(json)}\n\n');

  static http.StreamedResponse _json(int status, Object json) =>
      http.StreamedResponse(
        Stream<List<int>>.value(utf8.encode(jsonEncode(json))),
        status,
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );
}

/// Adds the result event and closes a live stream.
void finish(Streams stream, Object? result) {
  final StreamController<List<int>> body = stream.body!;
  body.add(utf8.encode('data: ${jsonEncode({'result': result})}\n\n'));
  unawaited(body.close());
}

/// Adds a message event to a live stream.
void send(Streams stream, Object? chunk) {
  stream.body!.add(utf8.encode('data: ${jsonEncode({'message': chunk})}\n\n'));
}

final class _Echo extends Answer {
  const _Echo(this.data);

  final Object? data;
}
