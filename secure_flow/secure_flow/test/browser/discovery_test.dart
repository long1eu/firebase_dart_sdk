// OidcDiscovery in a browser: with an injected HTTP layer it checks and caches as on the VM; without
// one it has no HTTP layer, and the file cache is not available.
//
// dart test -p chrome test/browser/discovery_test.dart
// dart test -p chrome --compiler dart2wasm test/browser/discovery_test.dart

@TestOn('browser')
library;

import 'dart:convert';

import 'package:secure_flow/secure_flow.dart';
import 'package:test/test.dart';

final Uri _issuer = Uri.parse('https://accounts.example.com');

OidcHttpGet _answering(String issuer, List<Uri> requests) =>
    (Uri url, Map<String, String> headers, Future<void> abort) async {
      requests.add(url);
      return OidcHttpResponse(
        statusCode: 200,
        headers: const <String, String>{
          'Cache-Control': 'public, max-age=3600',
        },
        body: Stream<List<int>>.value(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'issuer': issuer,
              'authorization_endpoint': 'https://accounts.example.com/auth',
              'token_endpoint': 'https://accounts.example.com/token',
            }),
          ),
        ),
      );
    };

void main() {
  test('with an injected HTTP layer: checked, then cached', () async {
    final List<Uri> requests = <Uri>[];
    final OidcDiscovery discovery = OidcDiscovery(
      httpGet: _answering(_issuer.toString(), requests),
    );
    final OidcConfiguration configuration = await discovery.fetch(_issuer);
    expect(
      configuration.tokenEndpoint,
      Uri.parse('https://accounts.example.com/token'),
    );
    await discovery.fetch(_issuer);
    expect(requests, hasLength(1));
  });

  test('a document of another issuer is refused', () async {
    await expectLater(
      OidcDiscovery(
        httpGet: _answering('https://evil.example.com', <Uri>[]),
      ).fetch(_issuer),
      throwsA(
        isA<OidcDiscoveryException>().having(
          (OidcDiscoveryException e) => e.reason,
          'reason',
          OidcDiscoveryFailureReason.issuerMismatch,
        ),
      ),
    );
  });

  test('without an injected HTTP layer the fetch is unsupported', () async {
    await expectLater(OidcDiscovery().fetch(_issuer), throwsUnsupportedError);
  });

  test('the file cache is not available', () async {
    await expectLater(
      FileOidcConfigurationCache('oidc.json').read(_issuer),
      throwsUnsupportedError,
    );
  });
}
