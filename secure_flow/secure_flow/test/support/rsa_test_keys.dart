// TEST KEYS ONLY. RSA key pairs made with `openssl genpkey` for the tests of verifyRs256Jwt, private
// exponents included so that the tests can sign (and forge) tokens. They protect nothing and must
// never be used for anything else.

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

/// TEST KEY, not a secret. 2048 bits, e = 3: a key the verifier refuses.
final TestRsaKey testKeyE3 = TestRsaKey(
  'dc9d98d6ae55972c1edee6c44d0f71949a02fbde228a8854eb2aa10a0ed1095c'
      '41ff45d342d2fb2182ff13b4cc46bea6584b4458e06fa208c0dd2cec8a4470d9'
      'c4106dd7bd4ae7d6ab802ebbd16a70c1809383827f80d5c7bff5b3a0e19dfa2f'
      'a14a8958d747ba0303b6885b9fcbb32f8e2eefbfffcbc4c0356235d05879d08f'
      '93b57915dda3890dfe95ca1ad04c6a5af472897f2e543f366c8bdbb0c88a68ba'
      '9de433b3af30bf276b5521f2c4ceac4c584681893995f4c328a690b816ff08f6'
      '532bde851788537aadf14c5154ef33ccbd69e1633769427c65698c10490e90b6'
      '82845414b71f0062aca7ba39a18ad2d11a90d9b996c60643a1b299b0dbc16581',
  3,
  '9313bb39c98e64c8149499d8335fa10dbc01fd3ec1b1b0389cc71606b48b5b92'
      'd6aa2e8cd73752165754b7cddd847f1990322d90959fc15b2b3e1df306d84b3b'
      'd80af3e528dc9a8f1d001f27e0f1a081006257ac55008e852aa3cd15ebbea6ca'
      '6b87063b3a2fd15757cf05926a87ccca5ec9f52aaa87d8802396ce8ae5a68b09'
      '24cbaf58349e80695d0312372d3233236c91ced2437bb3c595a728f6cef1197c'
      '2949befca8d138513d34fb2b8f3b4f25e62a9e7d3b13e225fd3d90eb9ad73265'
      'bd65c866c7e0a75d03c85f8f913abaafdf0ab5d9cba35fc2e11ed7161c49b3fc'
      '65e0064bc4cd6fc52628b8d5ea1c868c4e60a8ec17bf09de93af19e620a514cb',
);

/// TEST KEY, not a secret. 1024 bits, e = 65537: a key the verifier refuses.
final TestRsaKey testKeySmall = TestRsaKey(
  'db081168177eade1011abbdd88116fcd849f7be36dc9ef81a6ddc07726699ad3'
      '42b7e301536a0e28a2c0e03109b1e96e92cba510fcb2a30f85d41451daed4d18'
      '1f1ec6d9ec36fdd0f51fb37af424c59739ec82e5eba6123f2856e779a95b2b0e'
      '2047b087982c9237950f5c8a7bca0909e4089daec794382676b1efa3ba061dd1',
  65537,
  '9415d756ee139ad1b66271c3ac5c459fc8dbdef1fbe77c83c6e2c45e8a5cf9ed'
      '7d7d4000447a3eca608750cc36c6cf910fb4998c6b9d073bd67a75a68602cc8c'
      '933861672aafad2d954eea09cecd3d43d979ce3bc838ef3363ebc1246abab513'
      'b83d24011db16daed329d2a2af33489f4d9a88f5a2e82112d201d3a35fd1c141',
);
