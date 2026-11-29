// The typed view of the exception codes and the test constructor.
@TestOn('vm')
library;

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

FirebaseFunctionsException _with(String code) =>
    FirebaseFunctionsException(code: code, message: 'm');

void main() {
  group('FunctionsErrorCode', () {
    test('maps each canonical code and round-trips its string', () {
      // ignore: deprecated_member_use_from_same_package
      for (final String code in firebaseFunctionsExceptionCodes) {
        final FunctionsErrorCode value = _with(code).errorCode;
        expect(value.code, code);
        expect(FunctionsErrorCode.fromCode(code), value);
      }
      expect(FunctionsErrorCode.values, hasLength(16));
    });

    test('maps kebab case to camel case names', () {
      expect(
        _with('deadline-exceeded').errorCode,
        FunctionsErrorCode.deadlineExceeded,
      );
      expect(_with('not-found').errorCode, FunctionsErrorCode.notFound);
      expect(
        _with('unauthenticated').errorCode,
        FunctionsErrorCode.unauthenticated,
      );
    });

    test('an unrecognised code is unknown', () {
      expect(_with('something-new').errorCode, FunctionsErrorCode.unknown);
      expect(_with('').errorCode, FunctionsErrorCode.unknown);
      expect(_with('unknown').errorCode, FunctionsErrorCode.unknown);
    });
  });

  test('FirebaseFunctions.test takes the clock', () async {
    final FirebaseFunctions functions = FirebaseFunctions.test(
      testApp(),
      httpClient: FakeServer(),
      elapsed: () => Duration.zero,
    );
    addTearDown(functions.close);
    expect(functions.region, 'us-central1');
  });
}
