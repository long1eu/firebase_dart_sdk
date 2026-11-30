import 'dart:io';

import 'package:function_server/function_server.dart';

import 'answers.dart';
import 'config.dart';
import 'google.dart';
import 'limits.dart';
import 'shapes.dart';

/// The relay: every check, in order, the cheapest first, and Google last.
final class Relay {
  /// For one client, whose secret it adds.
  Relay(this._config, this._limits, {this.checkKey = ''})
    : _google = Google(_config.clientSecret);

  /// Who knows it is told which caller the limits see. Empty: nobody.
  final String checkKey;

  final RelayConfig _config;
  final Limits _limits;
  final Google _google;

  /// The answer to [x].
  Future<Answer> handle(Exchange x) async {
    final int? refusal = _refusal(x);
    if (refusal != null) {
      return plain(refusal);
    }
    final String? forwarded = x.headers['x-forwarded-for']?.join(',');
    if (checkKey.isNotEmpty && x.header('x-relay-check') == checkKey) {
      final (:int entries, :String used) = callerEntry(forwarded);
      return Answer.json(200, <String, Object>{
        'entries': entries,
        'used': used,
      });
    }
    final Caller caller = Caller(forwarded);
    if (!_limits.admit(caller) || !_limits.startRead(caller.key)) {
      return plain(429);
    }
    x.whenBodyOver(() => _limits.endRead(caller.key));
    final Body body = await x.read();
    switch (body.refusal) {
      case null:
        break;
      case 400:
        return failure(400, 'invalid_request');
      case final int status:
        return plain(status);
    }
    final TokenRequest? request = TokenRequest.parse(body.bytes);
    if (request == null) {
      return failure(400, 'invalid_request');
    }
    if (request.clientId != _config.clientId) {
      return failure(401, 'invalid_client');
    }
    if (!_google.free) {
      return unavailable;
    }
    if (!_limits.admitCall()) {
      return plain(429);
    }
    final List<int> form = request.form(
      clientId: _config.clientId,
      clientSecret: _config.clientSecret,
    );
    final Answer answer = await _google.call(x, form);
    return answer;
  }

  /// Whether only a new process can call Google again.
  bool get stuck => _google.stuck;

  /// What the head alone is refused for.
  static int? _refusal(Exchange x) {
    final Uri uri = x.uri;
    final String path = uri.path;
    // The second form is the emulator's.
    if (uri.hasAuthority || (path != '/' && path != '/googlesigninrelay')) {
      return 404;
    }
    if (x.method != 'POST') {
      return 405;
    }
    final HttpHeaders headers = x.headers;
    // Only a browser sends these, and no browser has business here. Present is enough.
    if (headers['origin'] != null || headers['sec-fetch-site'] != null) {
      return 403;
    }
    final List<String> types = headers['content-type'] ?? const <String>[];
    final String type = types.length == 1
        ? types.single.split(';').first.trim().toLowerCase()
        : '';
    if (type != 'text/plain' && type != 'application/json') {
      return 415;
    }
    return x.declaresTooMuch ? 413 : null;
  }
}
