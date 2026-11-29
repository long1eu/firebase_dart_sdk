// SecureFlowException is sealed and published (0.3.0) with exactly four subtypes, so a caller's
// exhaustive switch over it keeps compiling. The failures of the 0.4.0 flows and of provider apps
// sit outside it.

import 'package:secure_flow/secure_flow.dart';
import 'package:test/test.dart';

final class _AppError extends ProviderAppException {
  const _AppError();

  @override
  String get providerId => 'apple.com';

  @override
  String get message => 'the sheet failed';
}

// Fails to compile if a subtype is added.
String _describe(SecureFlowException error) => switch (error) {
  SecureFlowTimeout() => 'timeout',
  SecureFlowCancelled() => 'cancelled',
  SecureFlowRefused() => 'refused',
  SecureFlowNoPresenter() => 'no presenter',
};

void main() {
  test('a switch over the four run failures is exhaustive', () {
    expect(
      <SecureFlowException>[
        const SecureFlowTimeout('late', timeout: Duration(seconds: 1)),
        const SecureFlowCancelled(),
        const SecureFlowRefused('no'),
        const SecureFlowNoPresenter('none'),
      ].map(_describe),
      <String>['timeout', 'cancelled', 'refused', 'no presenter'],
    );
  });

  test('flow and provider app failures are not SecureFlowExceptions', () {
    final List<Object> errors = <Object>[
      const FacebookDeviceFailure(
        FacebookDeviceFailureReason.network,
        'unreachable',
        statusCode: 502,
      ),
      const AppleWebFailure(AppleWebFailureReason.claims, 'wrong audience'),
      const _AppError(),
      const RecaptchaFailure(RecaptchaFailureReason.scriptLoad, 'no'),
      const OidcDiscoveryException(OidcDiscoveryFailureReason.network, 'no'),
    ];
    for (final Object error in errors) {
      expect(error, isA<Exception>());
      expect(error, isNot(isA<SecureFlowException>()));
    }
  });

  test('a provider app error keeps its default kind', () {
    expect(const _AppError().kind, ProviderAppExceptionKind.other);
  });

  test('a Facebook device flow has the deviceCode purpose', () {
    expect(
      FacebookDeviceFlow(clientAccessToken: '1234|client').purpose,
      SecureFlowPurpose.deviceCode,
    );
  });

  test('failures keep their own toString with the reason', () {
    expect(
      const FacebookDeviceFailure(
        FacebookDeviceFailureReason.refused,
        'no',
      ).toString(),
      'FacebookDeviceFailure(refused): no',
    );
    expect(
      const AppleWebFailure(
        AppleWebFailureReason.response,
        'no token',
      ).toString(),
      'AppleWebFailure(response): no token',
    );
  });
}
