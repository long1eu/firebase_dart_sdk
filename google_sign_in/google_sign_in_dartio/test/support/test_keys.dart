// TEST KEYS ONLY, copied from secure_flow's test/support/rsa_test_keys.dart (made with
// `openssl genpkey`), private exponents included so that the tests can sign ID tokens. They
// protect nothing and must never be used for anything else.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// An RSA key pair of the tests: modulus [n], public exponent [e], private exponent [d].
final class TestRsaKey {
  TestRsaKey(String n, this.e, String d)
    : n = BigInt.parse(n, radix: 16),
      d = BigInt.parse(d, radix: 16);

  final BigInt n;
  final int e;
  final BigInt d;

  /// The length of the modulus in bytes.
  int get length => (n.bitLength + 7) ~/ 8;

  /// The public JWK of this key, with [kid].
  Map<String, Object?> jwk(String kid) => <String, Object?>{
    'kty': 'RSA',
    'alg': 'RS256',
    'use': 'sig',
    'kid': kid,
    'n': b64(_bytes(n, length)),
    'e': b64(_bytes(BigInt.from(e), 3)),
  };

  /// A correct RS256 signature of [input] (RSASSA-PKCS1-v1_5 with SHA-256).
  Uint8List sign(String input) {
    final List<int> hash = crypto.sha256.convert(utf8.encode(input)).bytes;
    final List<int> tail = <int>[..._sha256DigestInfo, ...hash];
    final List<int> block = <int>[
      0x00,
      0x01,
      for (int i = 0; i < length - tail.length - 3; i++) 0xff,
      0x00,
      ...tail,
    ];
    final BigInt m = BigInt.parse(
      block.map((int b) => b.toRadixString(16).padLeft(2, '0')).join(),
      radix: 16,
    );
    return _bytes(m.modPow(d, n), length);
  }
}

const List<int> _sha256DigestInfo = <int>[
  0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
  0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
];

Uint8List _bytes(BigInt value, int length) {
  final Uint8List out = Uint8List(length);
  BigInt v = value;
  for (int i = length - 1; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  return out;
}

/// base64url without padding.
String b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// A JWT of [header] and [payload] signed with [key], or with a fixed fake signature when [key]
/// is null.
String signedJwt(
  Map<String, Object?> header,
  Map<String, Object?> payload, {
  TestRsaKey? key,
}) => signedJwtOfJson(header, jsonEncode(payload), key: key);

/// [signedJwt] with the payload as JSON text.
String signedJwtOfJson(
  Map<String, Object?> header,
  String payloadJson, {
  TestRsaKey? key,
}) {
  final String input =
      '${b64(utf8.encode(jsonEncode(header)))}.${b64(utf8.encode(payloadJson))}';
  return key == null ? '$input.c2lnbmF0dXJl' : '$input.${b64(key.sign(input))}';
}

/// TEST KEY, not a secret. 2048 bits, e = 65537.
final TestRsaKey testKeyA = TestRsaKey(
  'd0f2216d25a6cdb6dc2530941ca72f9ac20bc4cb1da13fcc8b4fe2198900b18d'
      '9808f2426b9c12a88e8845e8e3dcfdb6899b78133f15aecb0a978ea62e4c25e0'
      'fdacf64db6bbbb53ed83a340165a849bee88de6c05e996c2ce677b28a7c6065a'
      '14b444f520ec2589ff7fda3e2dfe48add186849caccfa850a4f051c3a69ce475'
      'ca8d352687094744be547c96bf52359987bf525cafb716723399c2496ddbb5c0'
      '69a46f9157600f02621794360c3a96435a25c94c30aeb9cb6bf59bab3b322a3c'
      '19e742108324822c7ed2d10e81bc8c5d3b46154eec6a8e5673251270d373afd8'
      '06bcbd724b6a93a04a0ef2d28bd08959dbe74f1563c5ef5d03931d919694d1f3',
  65537,
  '820175ccdcb5799fc2401d86ba8147bc69ea3aab0aa78ef3ace6aa4eab10d468'
      'be652a9f2b2773f08ea6b9a0db4e604a583a74aebcfcb7c23bb7eb18f90b8632'
      '0484bec7c1dff3019871e47c76ac2180881d7f0f056abed43ceae4157ab65ab3'
      '67d8766372f59bb1ce5875a964a2a80406af4509daf865c8afa79ba8399dbb03'
      '7314a4b8942f0620e4944c0f4e89f0024ecf24a9fb5391d227826e7db677f339'
      'baaa21ca45ac9ff726e990c7a18ea5d4c06894c3f1e3d3a7397eaabfb6475540'
      'b0f26043cbd827cdb5c9bdc0e1a7b9fd81865e96e4876098b0d35e6d75306389'
      '46da701aa1ec4cb65cc11be49ffc62b9653118052f672a0f9104d9370ba14221',
);

/// TEST KEY, not a secret. 2048 bits, e = 65537: the second key of a set.
final TestRsaKey testKeyB = TestRsaKey(
  'b043b9580cef917e882b3a1bb98029594853b724da6c2ab332aa8f9f5ed304d5'
      '29f326d7fdfa85e90a8eedcea7d3784f7eed988419d93a10ac56af714c3a0284'
      '16d5f6c2b2d9b43ee91cd21c399ea6c9bcf40978abe7370912297b691ddc968b'
      '3b07fdf65ab85790252bf19f201a230bd434863f93ac06d05f23e212a1bbe3b7'
      'c0235b72518bb9494c23b8674e32d912fdd0469cfa23eb0eb27ef68ad0cfccab'
      '1b11feb6ff9d740c587b4ebb2164337f50aa251a9644d253ae369e5ab75fa8f2'
      '6bfc077d8a280b813f4092ceb553f45c36aa4b57cd53e0a49375ff17423f5435'
      '7eb301151e284d1c8e71ca00c2ac521dd9bc4965a86bc371567bf1bf63971775',
  65537,
  '86e21c6833e5f419b6cc157877d88a4bc75c40af13f2682e9f1c0431f9d75340'
      '680ca8f1ea6a16a541ae246edae0a99573d50fbc2f279b167d3b0ca08fab6897'
      '79fe1c09dbe15adc35791793ffc7d76c538b0fe066f3d59abc6a40052d93cb24'
      '1a7540339032b6d7188aeb2850e18f6612ea6abd261d234dbb307364bc9d5260'
      'daa30fde1afb66913fb6b14e834e7cd66462dafff67636dbcf1d7b31301df54f'
      '7fe2e0a55cf6655164869e331e99b8b2fce196f57c941fd20ad193a751f2295b'
      'a6b4dbd44c7f3950b29e19c26f5a050949bb95dda6ae3eb4c2f7ab346fc09d29'
      'a4963b3d23496072608f9be60bb5594887f4935bd33ae03618e064a840ecc3b5',
);
