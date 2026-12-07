import 'package:firebase_desktop_dart/firebase_desktop_dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'registered.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  for (final TargetPlatform platform in <TargetPlatform>[
    TargetPlatform.android,
    TargetPlatform.iOS,
  ]) {
    test('useFirebaseDart() on ${platform.name} installs nothing', () {
      debugDefaultTargetPlatformOverride = platform;

      useFirebaseDart(only: FirebaseDartProduct.values.toSet());

      for (final FirebaseDartProduct product in FirebaseDartProduct.values) {
        expect(isRegistered(product), isFalse, reason: product.name);
      }
    });
  }
}
