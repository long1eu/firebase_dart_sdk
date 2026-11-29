// Every failure of a flow is a SecureFlowException, so that one `on` clause or one exhaustive
// switch covers them all, and a provider app's error can still come from another package.

import 'package:secure_flow/secure_flow.dart';
import 'package:test/test.dart';

final class _AppError extends ProviderAppException {
  const _AppError() : super('the sheet failed');

  @override
  String get providerId => 'apple.com';
}

String _describe(SecureFlowException error) => switch (error) {
  SecureFlowTimeout() => 'timeout',
  SecureFlowCancelled() => 'cancelled',
  SecureFlowRefused() => 'refused',
  SecureFlowNoPresenter() => 'no presenter',
  FacebookDeviceFailure() => 'facebook',
  AppleWebFailure() => 'apple',
  ProviderAppException() => 'provider app',
};

void main() {
  test('flow and provider failures are SecureFlowExceptions', () {
    final List<SecureFlowException> errors = <SecureFlowException>[
      const FacebookDeviceFailure(
        FacebookDeviceFailureReason.network,
        'unreachable',
        statusCode: 502,
      ),
      const AppleWebFailure(AppleWebFailureReason.claims, 'wrong audience'),
      const _AppError(),
    ];
    expect(errors.map(_describe), <String>[
      'facebook',
      'apple',
      'provider app',
    ]);
    expect(errors.map((SecureFlowException e) => e.message), <String>[
      'unreachable',
      'wrong audience',
      'the sheet failed',
    ]);
  });

  test('a provider app error keeps its default kind and its text', () {
    const _AppError error = _AppError();
    expect(error.kind, ProviderAppExceptionKind.other);
    expect(error.toString(), contains('the sheet failed'));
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
