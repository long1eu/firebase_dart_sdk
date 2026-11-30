import 'dart:convert';

import 'package:cloud_functions/google_token.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const secret = 'SECRET-VALUE';
const code = {
  'clientId': 'id',
  'code': 'c',
  'codeVerifier': 'v',
  'redirectUrl': 'http://127.0.0.1:1',
};
const good = {
  'access_token': 'a',
  'expires_in': 3599,
  'id_token': 'i',
  'extra': secret,
  'error_description': secret,
};

void main() {
  final List<http.Request> sent = [];
  Future<(int, String)> call(
    Object? body, {
    int status = 200,
    Object? reply = good,
    String method = 'POST',
    bool fail = false,
  }) async {
    sent.clear();
    final handler = googleToken(
      clientId: 'id',
      clientSecret: secret,
      timeout: const Duration(milliseconds: 300),
      client: MockClient((r) async {
        sent.add(r);
        return fail
            ? throw http.ClientException(secret)
            : http.Response(
                reply is String ? reply : jsonEncode(reply),
                status,
              );
      }),
    );
    final Response r = await handler(
      Request(
        method,
        Uri.parse('https://h/'),
        body: body is String || body is Stream<List<int>>
            ? body
            : jsonEncode(body),
      ),
    );
    final String text = await r.readAsString();
    expect('$text${r.headers}', isNot(contains(secret)));
    return (r.statusCode, text);
  }

  test(
    'a code: the secret is added, only the known fields come back',
    () async {
      final (status, text) = await call(code);
      expect(status, 200);
      expect(jsonDecode(text), {
        'access_token': 'a',
        'expires_in': 3599,
        'id_token': 'i',
      });
      expect(sent.single.url.toString(), 'https://oauth2.googleapis.com/token');
      expect(sent.single.followRedirects, isFalse);
      expect(sent.single.bodyFields, {
        'grant_type': 'authorization_code',
        'code': 'c',
        'code_verifier': 'v', //
        'redirect_uri': 'http://127.0.0.1:1',
        'client_id': 'id',
        'client_secret': secret,
      });
    },
  );

  test('a refresh token', () async {
    expect((await call({'clientId': 'id', 'refreshToken': 'r'})).$1, 200);
    expect(sent.single.bodyFields['grant_type'], 'refresh_token');
  });

  for (final (what, body, status) in [
    ('another client', {...code, 'clientId': 'x'}, 401),
    ('a key more', {...code, 'grant_type': 'password'}, 400),
    ('a key less', {'clientId': 'id', 'code': 'c'}, 400),
    ('an empty value', {...code, 'code': ''}, 400),
    ('a number', {...code, 'code': 1}, 400),
    ('a list', [], 400),
    ('no JSON', '{', 400),
    ('too much', {...code, 'code': 'x' * 20000}, 400),
    (
      'no end',
      Stream<List<int>>.fromFuture(
        Future.delayed(const Duration(seconds: 2), () => [123]),
      ),
      400,
    ),
    ('broken off', Stream<List<int>>.error(const FormatException()), 400),
  ]) {
    test('$what: $status, nothing is sent', () async {
      expect((await call(body)).$1, status);
      expect(sent, isEmpty);
    });
  }

  for (final (what, status, reply, want, text) in [
    (
      'invalid_grant',
      400,
      {'error': 'invalid_grant', 'error_description': secret},
      400,
      '{"error":"invalid_grant"}',
    ),
    ('invalid_grant at 401', 401, {'error': 'invalid_grant'}, 401, '{}'),
    ('an unknown error', 400, {'error': secret}, 400, '{}'),
    ('not JSON', 200, 'x', 502, '{}'),
    ('no token', 200, {'expires_in': 1}, 502, '{}'),
    (
      'an endless token',
      200,
      '{"access_token":"a","expires_in":1e400}',
      502,
      '{}',
    ),
    ('a redirect', 302, '', 502, '{}'),
    ('a 500', 500, {'error': 'invalid_grant'}, 502, '{}'),
  ]) {
    test(
      'Google: $what',
      () async =>
          expect(await call(code, status: status, reply: reply), (want, text)),
    );
  }

  test(
    'no connection',
    () async => expect((await call(code, fail: true)).$1, 504),
  );
  test('GET', () async => expect((await call('', method: 'GET')).$1, 405));
  test(
    'no secret',
    () => expect(
      () =>
          googleToken(clientId: 'id', clientSecret: '', client: http.Client()),
      throwsArgumentError,
    ),
  );
}
