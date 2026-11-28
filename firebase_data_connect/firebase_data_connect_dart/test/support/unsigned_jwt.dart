/// Unsigned JWTs (`alg: none`) for Auth fakes and the emulator, which checks no signature and
/// accepts a token whose payload has `sub` or `user_id` (the emulator probe, line 46).
library;

import 'dart:convert';

/// An unsigned JWT: `<header>.<payload>.` with header `{"alg":"none","typ":"JWT"}`.
///
/// The payload holds `sub` and `user_id` when given, then [claims]. With neither id the emulator
/// refuses the token (`unauthenticated`). Not a real token.
String unsignedJwt({
  String? sub,
  String? userId,
  Map<String, Object?> claims = const <String, Object?>{},
}) {
  final Map<String, Object?> payload = <String, Object?>{
    'sub': ?sub,
    'user_id': ?userId,
    ...claims,
  };
  return '${_segment(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}'
      '.${_segment(payload)}.';
}

/// An unsigned JWT whose `sub` and `user_id` are both [uid]: a signed-in user to the emulator.
String unsignedJwtFor(String uid) => unsignedJwt(sub: uid, userId: uid);

String _segment(Map<String, Object?> json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
