/// @docImport 'package:secure_flow/src/rs256.dart';
/// @docImport 'package:secure_flow/src/secrets.dart';
library;

import 'dart:convert';
import 'dart:typed_data';

/// One segment of a JWS compact serialization: base64url without padding (RFC 7515, section 2).
final RegExp _base64UrlSegment = RegExp(r'^[A-Za-z0-9_-]+$');

/// A signature segment: the same alphabet; empty in an unsecured JWT (`alg: none`).
final RegExp _signatureSegment = RegExp(r'^[A-Za-z0-9_-]*$');

/// The claims of the JWT [jwt] (the JSON object of its second segment) **without any
/// verification**, or null when [jwt] is not a JWT.
///
/// **This function does not verify anything.** The signature is not checked, and neither are the
/// issuer, the audience or the expiry. Anyone can write a token that this function reads, with any
/// claims they like. What it returns says what the token *claims*, never who made it:
///
/// * **Never** use the result to decide who someone is, whether they are signed in, or what they
///   may do. A token that reaches a server from a client, or an app from a deep link, a file, a
///   clipboard or another app, must be verified (signature against the issuer's keys, then `iss`,
///   `aud`, `exp`) before any claim of it is believed. [verifyRs256Jwt] checks the signature of an
///   RS256 token; the claims stay yours to check.
/// * It is safe to read the claims of a token that this program **received itself, directly from
///   the issuer's token endpoint over TLS**: OpenID Connect Core 3.1.3.7 then lets the TLS server
///   check stand in for the check of the signature, for a public client (a desktop app, a command
///   line tool) as for a confidential one. `iss`, `aud`, `exp` and the `nonce` are still to be
///   checked. A token that arrived any other way (through a relay or another server, in a
///   redirect, from storage) has no such standing: verify its signature with [verifyRs256Jwt]
///   first.
/// * It is also fine for checks that only ever *refuse*, while a party that does verify the token
///   makes the decision: comparing the `nonce` claim with the nonce of this sign-in (with
///   [constantTimeEquals]) before the token is handed to a backend that checks its signature, or
///   showing an email address or an expiry time in a log or a diagnostic.
///
/// Returns null unless [jwt] is a JWS in compact form whose claims are a JSON object: exactly
/// three segments separated by `.`; a header and a payload that are base64url **without padding**
/// (`=`, `+`, `/`, percent escapes and whitespace are refused) and decode to UTF-8 JSON objects
/// (without a byte order mark); a
/// signature segment of base64url characters (it may be empty, and its bytes are not looked at).
/// An encrypted token (a JWE, five segments) is not read. When a claim's name is repeated in the
/// JSON, the last one is returned; a verifier may read the first, one more reason not to trust
/// the result.
///
/// ```dart
/// final Object? nonce = unverifiedJwtClaims(idToken)?['nonce'];
/// if (nonce is! String || !constantTimeEquals(nonce, hashedNonce)) {
///   throw StateError('The ID token is not the answer to this sign-in.');
/// }
/// // The backend verifies idToken; nothing here trusted it.
/// ```
Map<String, Object?>? unverifiedJwtClaims(String jwt) {
  final List<String> segments = jwt.split('.');
  if (segments.length != 3 || !_signatureSegment.hasMatch(segments[2])) {
    return null;
  }
  // The header is read only to know that this is a JWT; `alg` is not acted on.
  if (_jsonObjectOf(segments[0]) == null) {
    return null;
  }
  return _jsonObjectOf(segments[1]);
}

/// The JSON object that [segment] encodes, or null.
Map<String, Object?>? _jsonObjectOf(String segment) {
  final Uint8List? bytes = base64UrlBytes(segment);
  return bytes == null ? null : jsonObjectOfBytes(bytes);
}

/// The bytes of [segment], which must be base64url **without padding** and not empty (RFC 7515,
/// section 2), or null: `=`, `+`, `/`, percent escapes and whitespace are refused, and so are a
/// length that no base64 text has and a last character with bits that belong to no byte (a second
/// spelling of the same bytes).
Uint8List? base64UrlBytes(String segment) {
  if (!_base64UrlSegment.hasMatch(segment)) {
    return null;
  }
  try {
    // normalize only adds the padding here: the pattern left nothing else for it to change, and
    // it throws for a length that no padding completes.
    return base64Url.decode(base64Url.normalize(segment));
  } on FormatException {
    return null;
  }
}

/// The JSON object that [bytes] are the UTF-8 text of, or null. A byte order mark in front is
/// refused: `utf8.decode` would drop it, and a verifier that keeps it reads another text.
Map<String, Object?>? jsonObjectOfBytes(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    return null;
  }
  try {
    final Object? json = jsonDecode(utf8.decode(bytes));
    return json is Map<String, Object?> ? json : null;
  } on FormatException {
    return null;
  }
}
