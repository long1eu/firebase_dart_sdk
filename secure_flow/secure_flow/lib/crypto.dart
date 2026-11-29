/// The small helpers the flows of this package use for their secrets, for packages that build a
/// sign-in on top of them (a presenter, a token exchange) and would otherwise copy them:
///
/// * [randomUnreservedString]: an unguessable value (a state, a PKCE code verifier, a raw nonce)
///   from [Random.secure], every character equally likely.
/// * [constantTimeEquals]: compares a received value with a secret without an early exit.
/// * [unverifiedJwtClaims]: reads the claims of a JWT **without verifying it**. Read its
///   documentation before use: it must never be the reason to trust a token.
///
/// Nothing here signs, verifies, encrypts or hashes; the library has no dependency and compiles on
/// the web.
///
/// ```dart
/// import 'package:secure_flow/crypto.dart';
///
/// void main() {
///   final String state = randomUnreservedString();
///   print(constantTimeEquals('what the redirect carried', state)); // false
/// }
/// ```
///
/// @docImport 'dart:math';
/// @docImport 'package:secure_flow/src/jwt_claims.dart';
/// @docImport 'package:secure_flow/src/secrets.dart';
library;

export 'package:secure_flow/src/jwt_claims.dart' show unverifiedJwtClaims;
export 'package:secure_flow/src/secrets.dart'
    show constantTimeEquals, randomUnreservedString;
