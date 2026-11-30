// Compiled by web_compile_test.dart: the library must build for the web.

import 'package:secure_flow/crypto.dart';
import 'package:secure_flow/secure_flow.dart';

void main() {
  print(constantTimeEquals(randomUnreservedString(), 'state'));
  print(unverifiedJwtClaims('a.b.c'));
  try {
    verifyRs256Jwt('a.b.c', const <Map<String, Object?>>[]);
  } on Rs256JwtException catch (e) {
    print(e.failure);
  }
  final SecureFlow<String> flow = RecaptchaFlow(siteKey: 'key');
  print(flow.purpose.name);
  print(RecaptchaFlow.enterprise(siteKey: 'key', action: 'verify').request);
  print(InPageRecaptchaPresenter(containerId: 'recaptcha').kind.name);
  print(SecureEnvironment.current().operatingSystem);
  print(
    OAuthFlow.discovery(
      providerId: 'oidc.example',
      issuer: Uri.parse('https://accounts.example.com'),
      discovery: OidcDiscovery(cache: FileOidcConfigurationCache('oidc.json')),
      authorizationUrl: (OidcConfiguration configuration, String redirectUri) =>
          configuration.authorizationEndpoint,
      state: 'state',
    ),
  );
}
