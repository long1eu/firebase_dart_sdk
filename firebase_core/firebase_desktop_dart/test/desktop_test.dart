import 'package:firebase_desktop_dart/firebase_desktop_dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'registered.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('useFirebaseDart() on Windows installs every adapter but Analytics', () {
    // Windows, not Linux: the adapters leave the native firebase_core alone
    // there, as they do on macOS.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    for (final FirebaseDartProduct product in FirebaseDartProduct.values) {
      expect(isRegistered(product), isFalse, reason: product.name);
    }

    useFirebaseDart();

    for (final FirebaseDartProduct product
        in FirebaseDartProduct.defaultProducts) {
      expectInstalled(product);
    }
    expect(isRegistered(FirebaseDartProduct.analytics), isFalse);
  });

  test('the default products are every product but Analytics', () {
    expect(
      FirebaseDartProduct.defaultProducts,
      FirebaseDartProduct.values.toSet()..remove(FirebaseDartProduct.analytics),
    );
  });
}
