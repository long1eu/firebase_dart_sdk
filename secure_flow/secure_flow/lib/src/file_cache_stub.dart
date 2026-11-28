import 'package:secure_flow/src/discovery.dart';

Never _unsupported() => throw UnsupportedError(
  'FileOidcConfigurationCache needs dart:io (desktop and command line).',
);

/// An [OidcConfigurationCache] in one file. Needs `dart:io`; on this platform every method throws
/// an [UnsupportedError].
final class FileOidcConfigurationCache implements OidcConfigurationCache {
  /// See the `dart:io` implementation.
  FileOidcConfigurationCache(this.path);

  /// The file.
  final String path;

  @override
  Future<OidcCacheEntry?> read(Uri issuer) async => _unsupported();

  @override
  Future<void> write(OidcCacheEntry entry) async => _unsupported();

  @override
  Future<void> remove(Uri issuer) async => _unsupported();
}
