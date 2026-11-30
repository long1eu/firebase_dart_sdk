import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

/// Adds the client secret to a Google token request of one client: an authorization code with its PKCE verifier,
/// or a refresh token. It keeps nothing and logs nothing.
Handler googleToken({
  required String clientId,
  required String clientSecret,
  required http.Client client,
  Duration timeout = const Duration(seconds: 8),
}) {
  if (clientId.isEmpty || clientSecret.isEmpty) {
    throw ArgumentError('not configured');
  }
  return (Request request) async {
    if (request.method != 'POST') {
      return _answer(405);
    }
    final Map<String, String>? form = _form(await _body(request, timeout));
    if (form == null) {
      return _answer(400, {'error': 'invalid_request'});
    }
    if (form.remove('clientId') != clientId) {
      return _answer(401, {'error': 'invalid_client'});
    }
    final http.Request out =
        http.Request('POST', Uri.https('oauth2.googleapis.com', '/token'))
          ..followRedirects = false
          ..bodyFields = {
            ...form,
            'client_id': clientId,
            'client_secret': clientSecret,
          };
    final http.Response reply;
    try {
      reply = await client
          .send(out)
          .then(http.Response.fromStream)
          .timeout(timeout);
    } on Exception {
      return _answer(504);
    }
    Object? json;
    try {
      json = jsonDecode(reply.body);
    } on FormatException {
      json = null;
    }
    final Map<String, Object?> google = json is Map<String, Object?>
        ? json
        : const {};
    if (reply.statusCode == 200) {
      final Object? token = google['access_token'],
          expires = google['expires_in'];
      return token is String &&
              token.isNotEmpty &&
              expires is num &&
              expires.isFinite
          ? _answer(200, {for (final k in _fields) k: ?google[k]})
          : _answer(502);
    }
    if (const {400, 401, 403}.contains(reply.statusCode)) {
      final Object? error = google['error'];
      final bool known =
          _errors.contains(error) &&
          (error != 'invalid_grant' || reply.statusCode == 400);
      return _answer(reply.statusCode, {if (known) 'error': error});
    }
    return _answer(502);
  };
}

const List<String> _fields = [
  'access_token',
  'expires_in',
  'refresh_token',
  'id_token',
  'token_type',
  'scope',
];
const Set<String> _errors = {
  'invalid_grant',
  'invalid_request',
  'invalid_client',
  'unauthorized_client',
  'unsupported_grant_type',
  'invalid_scope', //
};

Response _answer(int status, [Map<String, Object?> body = const {}]) =>
    Response(
      status,
      body: jsonEncode(body),
      headers: const {
        'content-type': 'application/json; charset=utf-8',
        'cache-control': 'no-store',
      },
    );

/// The body, or null when it is over 16 KiB, late or broken off.
Future<String?> _body(Request request, Duration timeout) async {
  final List<int> bytes = [];
  try {
    await for (final List<int> chunk in request.read().timeout(timeout)) {
      if (bytes.length + chunk.length > 16 * 1024) {
        return null;
      }
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes);
  } on Exception {
    return null;
  }
}

/// Exactly one of the two shapes; the grant type comes from which one it is.
Map<String, String>? _form(String? body) {
  final Object? json;
  try {
    json = body == null ? null : jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (json is! Map<String, Object?> ||
      json.values.any((v) => v is! String || v.isEmpty)) {
    return null;
  }
  final String keys = (json.keys.toList()..sort()).join(',');
  final Map<String, String> s = json.cast<String, String>();
  return switch (keys) {
    'clientId,code,codeVerifier,redirectUrl' => {
      'clientId': s['clientId']!,
      'grant_type': 'authorization_code',
      'code': s['code']!,
      'code_verifier': s['codeVerifier']!,
      'redirect_uri': s['redirectUrl']!,
    },
    'clientId,refreshToken' => {
      'clientId': s['clientId']!,
      'grant_type': 'refresh_token',
      'refresh_token': s['refreshToken']!,
    },
    _ => null,
  };
}
