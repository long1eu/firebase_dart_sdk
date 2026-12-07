import 'package:firebase_desktop_dart/firebase_desktop_dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'registered.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('only: installs those adapters and no other, Analytics included', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const Set<FirebaseDartProduct> only = <FirebaseDartProduct>{
      FirebaseDartProduct.firestore,
      FirebaseDartProduct.analytics,
    };

    useFirebaseDart(only: only);

    for (final FirebaseDartProduct product in FirebaseDartProduct.values) {
      if (only.contains(product)) {
        expectInstalled(product);
      } else {
        expect(isRegistered(product), isFalse, reason: product.name);
      }
    }
  });
}
