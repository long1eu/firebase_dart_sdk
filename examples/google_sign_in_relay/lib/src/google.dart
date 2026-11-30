import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:function_server/function_server.dart';

import 'answers.dart';
import 'google_endpoint.dart';

/// One call, all of it: the name, the connection, TLS, the headers and the body.
const Duration googleTimeout = Duration(seconds: 8);

/// The most bytes of an answer.
const int answerCap = 64 * 1024;

/// The most calls whose headers have not come. Closing a client does not end a TLS handshake, so a
/// call can outlive its request; this bounds how many do.
const int maxUnfinished = 20;

/// When so many are unfinished and the oldest is older than this, they will not end: the process
/// must, and a new one takes its place.
const Duration stuckAfter = Duration(seconds: 60);

/// The fields of Google's answer that are passed on, and whether one must be there.
const Set<String> _strings = <String>{
  'refresh_token',
  'id_token',
  'token_type',
  'scope',
};

/// Google's token endpoint.
final class Google {
  /// [_secret] is never passed on, should an answer have it.
  Google(this._secret);

  final String _secret;
  final List<Stopwatch> _unfinished = <Stopwatch>[];

  /// Whether another call may be started.
  bool get free => _unfinished.length < maxUnfinished;

  /// Whether none can be started, and has not been for so long that it stays so.
  bool get stuck => !free && _unfinished.first.elapsed > stuckAfter;

  /// Sends [form] for [x], at most once, and never after the answer to [x].
  Future<Answer> call(Exchange x, List<int> form) {
    final Completer<Answer> result = Completer<Answer>();
    if (x.over) {
      return Future<Answer>.value(unavailable);
    }
    final HttpClient client = newGoogleClient()..autoUncompress = false;
    late final Timer timer;
    bool over = false;
    void finish(Answer answer) {
      if (over) {
        return;
      }
      over = true;
      timer.cancel();
      x.onDead = null;
      try {
        client.close(force: true);
      } on Object {
        // Nothing to do about it.
      }
      result.complete(answer);
    }

    timer = Timer(googleTimeout, () => finish(unavailable));
    x.onDead = () => finish(unavailable);
    final Stopwatch age = Stopwatch()..start();
    _unfinished.add(age);
    unawaited(
      _send(client, form, () => over || x.over)
          .whenComplete(() => _unfinished.remove(age))
          .then<Answer>(
            (HttpClientResponse? response) =>
                response == null ? unavailable : _read(response),
          )
          .then<void>(finish, onError: (Object _) => finish(unavailable)),
    );
    return result.future;
  }

  static Future<HttpClientResponse?> _send(
    HttpClient client,
    List<int> form,
    bool Function() tooLate,
  ) async {
    final HttpClientRequest request = await client.postUrl(tokenEndpoint);
    request.done.ignore();
    if (tooLate()) {
      request.abort();
      return null;
    }
    request
      ..followRedirects = false
      ..persistentConnection = false
      ..contentLength = form.length;
    request.headers
      ..removeAll('accept-encoding')
      ..removeAll('user-agent')
      ..set('content-type', 'application/x-www-form-urlencoded')
      ..set('accept', 'application/json');
    request.add(form);
    return request.close();
  }

  Future<Answer> _read(HttpClientResponse response) async {
    final int status = response.statusCode;
    if (status != 200 && status != 400 && status != 401 && status != 403) {
      return plain(502);
    }
    final BytesBuilder bytes = BytesBuilder();
    await for (final List<int> chunk in response) {
      if (bytes.length + chunk.length > answerCap) {
        return plain(502);
      }
      bytes.add(chunk);
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes.takeBytes()));
    } on FormatException {
      json = null;
    }
    if (status != 200) {
      final Object? error = json is Map<String, Object?> ? json['error'] : null;
      // Only a 400 of Google ends a session.
      return error is String &&
              knownErrors.contains(error) &&
              (status == 400 || error != 'invalid_grant')
          ? failure(status, error)
          : plain(status);
    }
    return _tokens(json) ?? plain(502);
  }

  Answer? _tokens(Object? json) {
    if (json is! Map<String, Object?>) {
      return null;
    }
    final Object? accessToken = json['access_token'];
    final Object? expiresIn = json['expires_in'];
    if (accessToken is! String ||
        accessToken.isEmpty ||
        expiresIn is! num ||
        !expiresIn.isFinite) {
      return null;
    }
    final Map<String, Object> fields = <String, Object>{
      'access_token': accessToken,
      'expires_in': expiresIn,
    };
    for (final String name in _strings) {
      if (json.containsKey(name)) {
        final Object? value = json[name];
        if (value is! String) {
          return null;
        }
        fields[name] = value;
      }
    }
    if (fields.values.any((Object v) => '$v'.contains(_secret))) {
      return null;
    }
    return (200, utf8.encode(jsonEncode(fields)));
  }
}
