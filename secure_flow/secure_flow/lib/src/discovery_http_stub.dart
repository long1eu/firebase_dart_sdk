// Without dart:io there is no default HTTP layer for OidcDiscovery. Not exported.

import 'package:secure_flow/src/discovery.dart';

/// Throws an [UnsupportedError]: pass an `httpGet` to `OidcDiscovery` on this platform.
Future<OidcHttpResponse> defaultHttpGet(
  Uri url,
  Map<String, String> headers,
  Future<void> abort,
) async => throw UnsupportedError(
  'OidcDiscovery has no HTTP layer of its own on this platform: pass httpGet.',
);
