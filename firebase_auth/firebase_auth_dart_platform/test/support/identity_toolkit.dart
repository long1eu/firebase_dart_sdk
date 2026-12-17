// A fake Identity Toolkit and Secure Token backend: email sign-up and sign-in, the account lookup and the token
// refresh, with unsigned ID tokens in the shape of the Auth emulator's. Never contacts a real project. Pure Dart
// and inside this package, so that the tests that run in Chrome can use it (fake_backend.dart imports files of
// firebase_auth_providers_dart by path). The same file as in cloud_firestore_dart_flutterfire.

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

String _part(Object json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// The uid the backend gives the account of [email].
String uidOf(String email) => 'uid-of-$email';

/// The `sub` claim of an ID token.
String subOf(String token) =>
    (jsonDecode(
              utf8.decode(
                base64Url.decode(base64Url.normalize(token.split('.')[1])),
              ),
            )
            as Map<String, Object?>)['sub']!
        as String;

class FakeIdentityToolkit {
  int _serial = 0;

  /// The requests that had no answer. A test can expect it to stay empty.
  final List<String> unhandled = <String>[];

  /// How many requests arrived.
  int requests = 0;

  late final http.Client client = MockClient((http.Request request) async {
    requests++;
    final String path = request.url.path;
    if (request.url.host == 'securetoken.googleapis.com' ||
        path.endsWith('/v1/token')) {
      final String refresh = request.bodyFields['refresh_token']!;
      final String uid = refresh.substring('refresh:'.length);
      final String token = _idToken(uid);
      return _json(<String, Object?>{
        'id_token': token,
        'access_token': token,
        'refresh_token': refresh,
        'expires_in': '3600',
        'user_id': uid,
        'token_type': 'Bearer',
      });
    }
    final Map<String, Object?> body = request.body.isEmpty
        ? <String, Object?>{}
        : jsonDecode(request.body) as Map<String, Object?>;
    final String method = request.url.pathSegments.last;
    switch (method) {
      case 'accounts:signUp':
      case 'accounts:signInWithPassword':
        final String email = body['email']! as String;
        final String uid = uidOf(email);
        return _json(<String, Object?>{
          'localId': uid,
          'email': email,
          'idToken': _idToken(uid, email: email),
          'refreshToken': 'refresh:$uid',
          'expiresIn': '3600',
        });
      case 'accounts:lookup':
        final String uid = subOf(body['idToken']! as String);
        final String email = uid.substring('uid-of-'.length);
        return _json(<String, Object?>{
          'users': <Object?>[
            <String, Object?>{
              'localId': uid,
              'email': email,
              'passwordHash': 'hash',
              'createdAt': '1700000000000',
              'lastLoginAt': '1700000001000',
              'providerUserInfo': <Object?>[
                <String, Object?>{
                  'providerId': 'password',
                  'rawId': email,
                  'email': email,
                },
              ],
            },
          ],
        });
    }
    unhandled.add('${request.method} ${request.url}');
    return _json(<String, Object?>{
      'error': <String, Object?>{'code': 400, 'message': 'UNHANDLED'},
    }, 400);
  });

  String _idToken(String uid, {String? email}) {
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return '${_part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.'
        '${_part(<String, Object?>{
          'sub': uid,
          'user_id': uid,
          'email': email ?? uid.substring('uid-of-'.length),
          'iat': now,
          'auth_time': now,
          'exp': now + 3600,
          'serial': ++_serial,
          'firebase': <String, Object?>{'sign_in_provider': 'password', 'identities': <String, Object?>{}},
        })}.sig';
  }

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: <String, String>{'content-type': 'application/json'},
  );
}
