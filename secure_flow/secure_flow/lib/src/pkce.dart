/// @docImport 'package:secure_flow/src/flows/oauth_flow.dart';
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// A Proof Key for Code Exchange (RFC 7636) with the `S256` method: a secret [verifier] the app
/// keeps and the [challenge] it sends in the authorization request. The code exchange then sends
/// [verifier] (`code_verifier`), so that a code intercepted on its way back is useless to anyone
/// else.
///
/// [OAuthFlow] makes one itself with `pkce: true`; [Pkce.generate] is for an app that builds its
/// own authorization request.
final class Pkce {
  Pkce._(this.verifier) : challenge = challengeOf(verifier);

  /// A new pair: a [verifier] of 32 bytes from a cryptographically secure source, base64url
  /// without padding (43 characters, 256 bits), and its [challenge].
  factory Pkce.generate() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return Pkce._(_base64UrlNoPadding(bytes));
  }

  /// The value of `code_challenge_method`.
  static const String method = 'S256';

  /// The secret of the code exchange (`code_verifier`). Never put it in a URL or a log.
  final String verifier;

  /// The `code_challenge` of the authorization request: BASE64URL(SHA-256(ASCII([verifier]))),
  /// without padding.
  final String challenge;

  /// The `S256` challenge of [verifier].
  ///
  /// Throws an [ArgumentError] unless [verifier] has 43 to 128 characters of the unreserved set
  /// (`A-Z a-z 0-9 - . _ ~`), as RFC 7636 requires. The error does not repeat [verifier].
  static String challengeOf(String verifier) {
    if (!_verifierPattern.hasMatch(verifier)) {
      throw ArgumentError(
        'A PKCE code verifier has 43 to 128 characters of A-Z, a-z, 0-9, "-", ".", "_" and "~".',
        'verifier',
      );
    }
    return _base64UrlNoPadding(sha256Bytes(ascii.encode(verifier)));
  }

  /// Leaves out [verifier].
  @override
  String toString() => 'Pkce($method, challenge: $challenge)';
}

final RegExp _verifierPattern = RegExp(r'^[A-Za-z0-9\-._~]{43,128}$');

String _base64UrlNoPadding(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

const List<int> _k = <int>[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, //
  0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
  0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

const int _mask = 0xffffffff;

int _rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & _mask;

/// SHA-256 (FIPS 180-4) of [message]. secure_flow has no dependencies, so it carries its own; it
/// runs on the VM and on the web (every intermediate is masked to 32 bits).
Uint8List sha256Bytes(List<int> message) {
  assert(
    message.every((int byte) => byte >= 0 && byte <= 0xff),
    'sha256Bytes takes bytes',
  );
  final int bitLength = message.length * 8;
  final int padded = ((message.length + 9 + 63) ~/ 64) * 64;
  final Uint8List data = Uint8List(padded)
    ..setRange(0, message.length, message);
  data[message.length] = 0x80;
  final int high = bitLength ~/ 0x100000000;
  final int low = bitLength & _mask;
  for (int i = 0; i < 4; i++) {
    data[padded - 8 + i] = (high >> (24 - 8 * i)) & 0xff;
    data[padded - 4 + i] = (low >> (24 - 8 * i)) & 0xff;
  }
  final List<int> h = <int>[
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, //
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ];
  final List<int> w = List<int>.filled(64, 0);
  for (int block = 0; block < padded; block += 64) {
    _compress(data, block, w, h);
  }
  final Uint8List digest = Uint8List(32);
  for (int i = 0; i < 8; i++) {
    for (int j = 0; j < 4; j++) {
      digest[i * 4 + j] = (h[i] >> (24 - 8 * j)) & 0xff;
    }
  }
  return digest;
}

void _compress(Uint8List data, int block, List<int> w, List<int> h) {
  for (int t = 0; t < 16; t++) {
    final int o = block + t * 4;
    w[t] =
        ((data[o] << 24) |
            (data[o + 1] << 16) |
            (data[o + 2] << 8) |
            data[o + 3]) &
        _mask;
  }
  for (int t = 16; t < 64; t++) {
    final int s0 =
        _rotr(w[t - 15], 7) ^ _rotr(w[t - 15], 18) ^ (w[t - 15] >> 3);
    final int s1 = _rotr(w[t - 2], 17) ^ _rotr(w[t - 2], 19) ^ (w[t - 2] >> 10);
    w[t] = (w[t - 16] + s0 + w[t - 7] + s1) & _mask;
  }
  int a = h[0], b = h[1], c = h[2], d = h[3];
  int e = h[4], f = h[5], g = h[6], hh = h[7];
  for (int t = 0; t < 64; t++) {
    final int s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
    final int ch = (e & f) ^ ((~e & _mask) & g);
    final int t1 = (hh + s1 + ch + _k[t] + w[t]) & _mask;
    final int s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
    final int maj = (a & b) ^ (a & c) ^ (b & c);
    final int t2 = (s0 + maj) & _mask;
    hh = g;
    g = f;
    f = e;
    e = (d + t1) & _mask;
    d = c;
    c = b;
    b = a;
    a = (t1 + t2) & _mask;
  }
  h[0] = (h[0] + a) & _mask;
  h[1] = (h[1] + b) & _mask;
  h[2] = (h[2] + c) & _mask;
  h[3] = (h[3] + d) & _mask;
  h[4] = (h[4] + e) & _mask;
  h[5] = (h[5] + f) & _mask;
  h[6] = (h[6] + g) & _mask;
  h[7] = (h[7] + hh) & _mask;
}
