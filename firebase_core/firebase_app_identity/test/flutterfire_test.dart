import 'package:firebase_app_identity/flutterfire.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the wrapper is still firebase_core\'s default implementation, so an '
    'adapter\'s useDartCore: true replaces it',
    () {
      final MethodChannelFirebase native = MethodChannelFirebase();
      final FirebasePlatform wrapped = wrapWithAppIdentityRead(native);
      expect(wrapped, isA<MethodChannelFirebase>());
      expect(wrapped.apps, native.apps);
    },
  );
}
