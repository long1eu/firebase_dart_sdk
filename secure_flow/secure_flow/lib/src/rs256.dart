/// @docImport 'package:secure_flow/src/secrets.dart';
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:secure_flow/src/jwt_claims.dart';
import 'package:secure_flow/src/pkce.dart' show sha256Bytes;

/// Why [verifyRs256Jwt] refused a token.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum Rs256JwtFailure {
  /// The token is not a JWS in compact form: not three segments, a segment that is not base64url
  /// without padding, a header or a payload that is not a JSON object.
  malformed,

  /// The header does not ask for what this function does: `alg` is not exactly `RS256`, there is
  /// no `kid`, or there is a `crit` member.
  header,

  /// No key of the set has the `kid` of the header. The set may be out of date: fetch the
  /// issuer's keys again (not more often than the issuer allows) and verify once more.
  unknownKey,

  /// The key with the `kid` of the header cannot be used: it is not an RSA signature key, its
  /// modulus or exponent is not accepted, or two keys of the set have that `kid`.
  key,

  /// The signature is not the RS256 signature of this token by that key.
  signature,
}

/// The refusal of [verifyRs256Jwt]. Neither [message] nor [toString] repeats anything of the token
/// or of the keys.
final class Rs256JwtException implements Exception {
  /// A refusal for [failure], described by [message].
  const Rs256JwtException(this.failure, this.message);

  /// Why the token was refused.
  final Rs256JwtFailure failure;

  /// A fixed sentence for a log.
  final String message;

  @override
  String toString() => 'Rs256JwtException(${failure.name}): $message';
}

/// The smallest and the largest modulus accepted, in bits.
const int _minModulusBits = 2048;
const int _maxModulusBits = 8192;

/// The only public exponent accepted: the bytes 01 00 01.
final BigInt _exponent = BigInt.from(65537);

/// The longest token and the longest header segment read, in characters.
const int _maxTokenLength = 32 * 1024;
const int _maxHeaderLength = 4 * 1024;

/// The ASN.1 DigestInfo of a SHA-256 hash, up to the hash itself (RFC 8017, section 9.2, note 1).
const List<int> _sha256DigestInfo = <int>[
  0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
  0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
];

/// Verifies the RS256 signature of the JWT [jwt] against the JWK Set [jwks] and returns its claims
/// (the JSON object of its payload). Throws an [Rs256JwtException] for anything else.
///
/// [jwks] is the `keys` array of the issuer's JWK Set (RFC 7517), as `jsonDecode` gives it. Fetch
/// it yourself, over TLS, from the `jwks_uri` you trust for the issuer, never from a URL the token
/// names:
///
/// ```dart
/// final Object? set = jsonDecode(response.body); // https://www.googleapis.com/oauth2/v3/certs
/// final Map<String, Object?> claims = verifyRs256Jwt(
///   idToken,
///   ((set as Map<String, Object?>)['keys']! as List<Object?>)
///       .whereType<Map<String, Object?>>(),
/// );
/// // Still to do, by you: iss, aud, exp (and nonce, azp, hd ...).
/// ```
///
/// **This checks the header and the signature, and nothing else.** A token that passes was signed
/// by the holder of one of the keys of [jwks]. Whether it comes from the right issuer, is meant for
/// you and is still valid is in the claims, which this function returns and does not read: check
/// `iss`, `aud` and `exp` (and the `nonce` of the sign-in, with [constantTimeEquals]) before you
/// believe anything else in them. An issuer signs tokens for every one of its clients with the
/// same keys.
///
/// What is accepted, and nothing more:
///
/// * **The token**: exactly three segments separated by `.`, each base64url **without padding**
///   and not empty (`=`, `+`, `/`, percent escapes and whitespace are refused). The header and the
///   payload decode to UTF-8 JSON objects, without a byte order mark. At most 32 KiB of text, of
///   which at most 4 KiB for the header segment: the header is the only JSON parsed before the
///   signature holds, and the payload is parsed only after.
/// * **The header**: `alg` is exactly `RS256` (`none`, `HS256`, `RS512`, `PS256` and any other
///   value are refused, whatever the key says); `kid` is a string that is not empty; there is no
///   `crit` member (no extension is understood). Other members (`typ`, `x5t`, `jku`, `jwk` ...) are
///   ignored: a key or a key URL inside the token is never used.
/// * **The key**: the one entry of [jwks] whose `kid` equals the header's. None is
///   [Rs256JwtFailure.unknownKey]; two are refused. Its `kty` is `RSA`; `use`, when present, is
///   `sig`; `alg`, when present, is `RS256`; `key_ops`, when present, has `verify`. Its `n` and `e`
///   are base64url without padding, in their shortest form or with one zero byte in front (some
///   issuers leave it in); more zero bytes are refused. The modulus has 2048 to 8192 bits and is
///   odd. **The exponent is
///   65537**: 1 makes any signature pass, 3 and other small values are the ones that lenient
///   verifiers were broken with, and Google and Apple publish no other value. Other
///   members of the entry are ignored.
/// * **The signature** (RSASSA-PKCS1-v1_5, RFC 8017, section 8.2.2): as many bytes as the modulus,
///   and as a number smaller than it. `signature ^ e mod n`, written with as many bytes as the
///   modulus, must equal, byte for byte, the one block the standard allows:
///   `00 01 FF ... FF 00 || DigestInfo(SHA-256) || SHA-256(header.payload)`. The block is built
///   and compared (without an early exit); what the signature decodes to is never parsed, so there
///   is no padding, no ASN.1 and no trailing byte to be lenient about.
///
/// When a member's name is repeated in the JSON of the header or of the payload, the last one
/// counts, here and in the claims returned.
///
/// Only a public key is used: nothing here is secret, and the time taken does not need to hide
/// anything. The work is bounded by the size of [jwt] and of the entries of [jwks]; limit the size
/// of what you accept from the network before you call this.
Map<String, Object?> verifyRs256Jwt(
  String jwt,
  Iterable<Map<String, Object?>> jwks,
) {
  if (jwt.length > _maxTokenLength) {
    throw const Rs256JwtException(
      Rs256JwtFailure.malformed,
      'The token is longer than 32 KiB.',
    );
  }
  final List<String> segments = jwt.split('.');
  if (segments.length == 3 && segments[0].length > _maxHeaderLength) {
    // Before anything of it is parsed: the header is read while nothing is verified yet.
    throw const Rs256JwtException(
      Rs256JwtFailure.malformed,
      'The header of the token is longer than 4 KiB.',
    );
  }
  if (segments.length != 3) {
    throw const Rs256JwtException(
      Rs256JwtFailure.malformed,
      'The token does not have three segments.',
    );
  }
  final Uint8List? headerBytes = base64UrlBytes(segments[0]);
  final Uint8List? payloadBytes = base64UrlBytes(segments[1]);
  final Uint8List? signature = base64UrlBytes(segments[2]);
  if (headerBytes == null || payloadBytes == null || signature == null) {
    throw const Rs256JwtException(
      Rs256JwtFailure.malformed,
      'A segment of the token is not base64url without padding.',
    );
  }
  final Map<String, Object?>? header = jsonObjectOfBytes(headerBytes);
  if (header == null) {
    throw const Rs256JwtException(
      Rs256JwtFailure.malformed,
      'The header of the token is not a JSON object.',
    );
  }
  if (header['alg'] != 'RS256') {
    throw const Rs256JwtException(
      Rs256JwtFailure.header,
      'The algorithm of the token is not RS256.',
    );
  }
  if (header.containsKey('crit')) {
    throw const Rs256JwtException(
      Rs256JwtFailure.header,
      'The header of the token has critical extensions.',
    );
  }
  final Object? kid = header['kid'];
  if (kid is! String || kid.isEmpty) {
    throw const Rs256JwtException(
      Rs256JwtFailure.header,
      'The header of the token names no key.',
    );
  }

  Map<String, Object?>? jwk;
  for (final Map<String, Object?> candidate in jwks) {
    if (candidate['kid'] == kid) {
      if (jwk != null) {
        throw const Rs256JwtException(
          Rs256JwtFailure.key,
          'Two keys of the set have the key id of the token.',
        );
      }
      jwk = candidate;
    }
  }
  if (jwk == null) {
    throw const Rs256JwtException(
      Rs256JwtFailure.unknownKey,
      'No key of the set has the key id of the token.',
    );
  }
  final BigInt? modulus = _modulusOf(jwk);
  if (modulus == null) {
    throw const Rs256JwtException(
      Rs256JwtFailure.key,
      'The key of the token is not an RSA signature key of 2048 to 8192 bits '
      'with the exponent 65537.',
    );
  }

  // The pattern of base64UrlBytes left only ASCII in the two segments.
  final bool matches = rs256SignatureMatches(
    modulus: modulus,
    exponent: _exponent,
    data: ascii.encode('${segments[0]}.${segments[1]}'),
    signature: signature,
  );
  if (!matches) {
    throw const Rs256JwtException(
      Rs256JwtFailure.signature,
      'The signature of the token is not valid.',
    );
  }
  // Read only now: nothing of the payload is parsed before its signature holds.
  final Map<String, Object?>? claims = jsonObjectOfBytes(payloadBytes);
  if (claims == null) {
    throw const Rs256JwtException(
      Rs256JwtFailure.malformed,
      'The payload of the token is not a JSON object.',
    );
  }
  return claims;
}

/// The modulus of [jwk] when it is a key that [verifyRs256Jwt] accepts, or null.
BigInt? _modulusOf(Map<String, Object?> jwk) {
  if (jwk['kty'] != 'RSA' ||
      (jwk.containsKey('use') && jwk['use'] != 'sig') ||
      (jwk.containsKey('alg') && jwk['alg'] != 'RS256')) {
    return null;
  }
  if (jwk.containsKey('key_ops')) {
    final Object? operations = jwk['key_ops'];
    if (operations is! List<Object?> || !operations.contains('verify')) {
      return null;
    }
  }
  final Object? n = jwk['n'];
  final Object? e = jwk['e'];
  if (n is! String || e is! String) {
    return null;
  }
  final List<int>? nBytes = _minimal(n);
  final List<int>? eBytes = _minimal(e);
  // The length first: a number is not built from more bytes than the largest key has.
  if (nBytes == null ||
      eBytes == null ||
      nBytes.length > _maxModulusBits ~/ 8 ||
      eBytes.length != 3 ||
      eBytes[0] != 0x01 ||
      eBytes[1] != 0x00 ||
      eBytes[2] != 0x01) {
    return null;
  }
  final BigInt modulus = _unsigned(nBytes);
  if (modulus.bitLength < _minModulusBits || modulus.isEven) {
    return null;
  }
  return modulus;
}

/// The bytes of the number that [value] encodes (base64url without padding, big-endian), without
/// the one zero byte that some issuers put in front of it, or null. RFC 7518, section 6.3.1 asks
/// for the shortest form; a single zero byte in front (the sign byte of a DER integer, left in) is
/// taken, more than one is refused.
List<int>? _minimal(String value) {
  final Uint8List? bytes = base64UrlBytes(value);
  if (bytes == null) {
    return null;
  }
  final List<int> number = bytes[0] == 0 ? bytes.sublist(1) : bytes;
  return number.isEmpty || number[0] == 0 ? null : number;
}

/// Whether [signature] is the RSASSA-PKCS1-v1_5 signature with SHA-256 of [data] by the key
/// ([modulus], [exponent]): [signature] has the length of [modulus] and is smaller than it, and
/// `signature ^ exponent mod modulus`, written with that many bytes, equals
/// [rs256EncodedMessage] byte for byte.
///
/// **Internal**, public only for the tests of this package: no library of the package exports it,
/// and it may change in any release. The key is not judged here: [verifyRs256Jwt] refuses a small
/// modulus and any exponent but 65537 before it calls this. Never call it with a key that was not
/// checked that way.
bool rs256SignatureMatches({
  required BigInt modulus,
  required BigInt exponent,
  required List<int> data,
  required List<int> signature,
}) {
  final int length = (modulus.bitLength + 7) ~/ 8;
  if (signature.length != length) {
    return false;
  }
  final BigInt s = _unsigned(signature);
  if (s >= modulus) {
    return false;
  }
  final Uint8List? expected = rs256EncodedMessage(sha256Bytes(data), length);
  if (expected == null) {
    return false;
  }
  BigInt m = s.modPow(exponent, modulus);
  final Uint8List actual = Uint8List(length);
  final BigInt mask = BigInt.from(0xff);
  for (int i = length - 1; i >= 0; i--) {
    actual[i] = (m & mask).toInt();
    m >>= 8;
  }
  // m is below the modulus, so nothing is left of it; the whole block is compared, every byte.
  int difference = m == BigInt.zero ? 0 : 1;
  for (int i = 0; i < length; i++) {
    difference |= actual[i] ^ expected[i];
  }
  return difference == 0;
}

/// EMSA-PKCS1-v1_5 (RFC 8017, section 9.2) of the SHA-256 hash [digest] in [length] bytes:
/// `00 01 FF ... FF 00 || DigestInfo || digest`, or null when [digest] is not 32 bytes or [length]
/// leaves no room for the 8 `FF` bytes the standard requires (fewer than 62 bytes).
///
/// **Internal**, public only for the tests of this package: no library of the package exports it,
/// and it may change in any release.
Uint8List? rs256EncodedMessage(List<int> digest, int length) {
  final int padding = length - 3 - _sha256DigestInfo.length - digest.length;
  if (digest.length != 32 || padding < 8) {
    return null;
  }
  return Uint8List(length)
    ..[1] = 0x01
    ..fillRange(2, 2 + padding, 0xff)
    ..setRange(
      3 + padding,
      3 + padding + _sha256DigestInfo.length,
      _sha256DigestInfo,
    )
    ..setRange(length - digest.length, length, digest);
}

/// The big-endian number of [bytes].
BigInt _unsigned(List<int> bytes) {
  BigInt value = BigInt.zero;
  for (final int byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}
