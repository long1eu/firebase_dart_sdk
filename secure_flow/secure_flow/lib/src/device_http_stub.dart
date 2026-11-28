// Without dart:io there is no default HTTP layer for FacebookDeviceFlow. Not exported.

import 'package:secure_flow/src/flows/facebook_device_flow.dart';

/// Throws an [UnsupportedError]: pass a `post` to `FacebookDeviceFlow` on this platform.
Future<DeviceHttpResponse> defaultDevicePost(
  Uri url,
  Map<String, String> form,
  Future<void> abort,
) async => throw UnsupportedError(
  'FacebookDeviceFlow has no HTTP layer of its own on this platform: pass post.',
);
