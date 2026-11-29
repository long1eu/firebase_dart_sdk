/// The timeout of an instance and of a callable (§5.2, §5.3, §5.9): positive values only, clamped
/// to the largest delay a dart2js timer takes. Runs on the VM and in the browser.
library;

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

/// 2^31 - 1 ms.
const Duration _max = Duration(milliseconds: 2147483647);

/// An instance of a fresh app on a fake client, closed when the test ends. [timeout] null keeps
/// the default.
FirebaseFunctions _functions({Duration? timeout}) {
  final FirebaseApp app = testApp();
  final FirebaseFunctions functions = timeout == null
      ? FirebaseFunctions.test(app, httpClient: FakeServer())
      : FirebaseFunctions.test(app, httpClient: FakeServer(), timeout: timeout);
  addTearDown(functions.close);
  return functions;
}

Matcher _argumentNamed(String name) =>
    isA<ArgumentError>().having((ArgumentError e) => e.name, 'name', name);

const List<Duration> _refused = <Duration>[
  Duration.zero,
  Duration(microseconds: -1),
  Duration(milliseconds: -1),
  Duration(seconds: -70),
];

void main() {
  group('timeout bounds', () {
    test('zero and negative refused by the constructor', () {
      for (final Duration timeout in _refused) {
        final FirebaseApp app = testApp();
        expect(
          () => FirebaseFunctions.test(
            app,
            httpClient: FakeServer(),
            timeout: timeout,
          ),
          throwsA(_argumentNamed('timeout')),
          reason: '$timeout',
        );
      }
    });

    test('zero and negative refused in the options of httpsCallable and '
        'httpsCallableFromUrl', () {
      final FirebaseFunctions functions = _functions();
      for (final Duration timeout in _refused) {
        final HttpsCallableOptions options = HttpsCallableOptions(
          timeout: timeout,
        );
        expect(
          () => functions.httpsCallable('f', options: options),
          throwsA(_argumentNamed('options')),
          reason: '$timeout',
        );
        expect(
          () => functions.httpsCallableFromUrl(
            productionUrlOfF,
            options: options,
          ),
          throwsA(_argumentNamed('options')),
          reason: '$timeout',
        );
      }
    });

    test('1 ms and 5 s accepted', () {
      for (final Duration timeout in <Duration>[
        const Duration(milliseconds: 1),
        const Duration(seconds: 5),
      ]) {
        final FirebaseFunctions functions = _functions(timeout: timeout);
        expect(functions.timeout, timeout);
        expect(functions.httpsCallable('f').timeout, timeout);

        final HttpsCallableOptions options = HttpsCallableOptions(
          timeout: timeout,
        );
        final FirebaseFunctions other = _functions();
        expect(other.httpsCallable('f', options: options).timeout, timeout);
        expect(
          other
              .httpsCallableFromUrl(productionUrlOfF, options: options)
              .timeout,
          timeout,
        );
      }
    });

    test('2147483648 ms clamped to 2147483647 ms', () {
      const Duration over = Duration(milliseconds: 2147483648);
      final FirebaseFunctions functions = _functions(timeout: over);
      expect(functions.timeout, _max);
      expect(functions.httpsCallable('f').timeout, _max);

      const HttpsCallableOptions options = HttpsCallableOptions(timeout: over);
      final FirebaseFunctions other = _functions();
      final HttpsCallable byName = other.httpsCallable('f', options: options);
      final HttpsCallable byUrl = other.httpsCallableFromUrl(
        productionUrlOfF,
        options: options,
      );
      expect(byName.timeout, _max);
      expect(byUrl.timeout, _max);
      expect(identical(byName.options, options), isTrue);
      expect(byName.options.timeout, over);
    });

    test('far larger timeouts are clamped and 2147483647 ms is kept', () {
      expect(_functions(timeout: const Duration(days: 365)).timeout, _max);
      expect(_functions(timeout: _max).timeout, _max);
      expect(
        _functions()
            .httpsCallable(
              'f',
              options: const HttpsCallableOptions(timeout: Duration(days: 365)),
            )
            .timeout,
        _max,
      );
      expect(
        _functions()
            .httpsCallable(
              'f',
              options: const HttpsCallableOptions(timeout: _max),
            )
            .timeout,
        _max,
      );
    });
  });

  group('HttpsCallable.timeout', () {
    test('the default instance timeout when the options have none', () {
      final FirebaseFunctions functions = _functions();
      expect(functions.timeout, const Duration(seconds: 70));
      expect(functions.httpsCallable('f').timeout, const Duration(seconds: 70));
      expect(
        functions.httpsCallableFromUrl(productionUrlOfF).timeout,
        const Duration(seconds: 70),
      );
      expect(functions.httpsCallable('f').options.timeout, isNull);
    });

    test('the instance timeout when the options have none', () {
      final FirebaseFunctions functions = _functions(
        timeout: const Duration(seconds: 30),
      );
      expect(functions.httpsCallable('f').timeout, const Duration(seconds: 30));
      expect(
        functions
            .httpsCallable(
              'f',
              options: const HttpsCallableOptions(
                limitedUseAppCheckTokens: true,
              ),
            )
            .timeout,
        const Duration(seconds: 30),
      );
      expect(
        functions.httpsCallableFromUrl(productionUrlOfF).timeout,
        const Duration(seconds: 30),
      );
    });

    test('the options timeout when set, shorter or longer than the '
        'instance timeout', () {
      final FirebaseFunctions functions = _functions(
        timeout: const Duration(seconds: 30),
      );
      for (final Duration own in <Duration>[
        const Duration(seconds: 5),
        const Duration(minutes: 9),
      ]) {
        final HttpsCallableOptions options = HttpsCallableOptions(timeout: own);
        expect(functions.httpsCallable('f', options: options).timeout, own);
        expect(
          functions
              .httpsCallableFromUrl(productionUrlOfF, options: options)
              .timeout,
          own,
        );
      }
      expect(functions.timeout, const Duration(seconds: 30));
    });
  });
}
