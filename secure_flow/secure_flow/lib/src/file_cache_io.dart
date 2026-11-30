import 'package:secure_flow/src/discovery.dart';
import 'package:secure_flow/src/oidc_file_store_io.dart';

/// An [OidcConfigurationCache] in one JSON file at [path], which the app chooses (the library
/// never picks a location on disk). Entries are keyed by issuer.
///
/// * A file that is missing, larger than 1 MiB, nested more than 32 levels deep or not in this
///   format is a miss, and the next write replaces it. A file that exists but cannot be read is a
///   miss too; a write then throws and leaves it (on Windows the read is first tried again for up
///   to 250 ms while the file is in use), so that a refused read does not drop the other issuers'
///   entries. A missing directory is created by the first write (its parent must exist).
/// * Writes go to a new file next to [path] that is then renamed over it, so a reader sees the old
///   file or the new one, never a part. On Windows, which refuses to replace a file while it is
///   open, the rename is tried again for up to 250 ms; a write that still fails throws, as every
///   failed write does, and leaves the old file. Writes of one object run one after the other; with
///   several processes, the last write wins.
/// * Whoever can write the file chooses the endpoints (see [OidcConfigurationCache]): put it in a
///   directory only this user can write. On Linux and macOS this is checked: a file that the group
///   or other users can open in any way (read, write or execute: any bit of `0077`, where the store
///   writes `0600`) is a miss (and the next write replaces it), and while they can write the
///   directory every read is a miss and every write throws (nothing is logged: the write's
///   `FileSystemException` says to `chmod 700` it). An app whose umask is `002` (user-private
///   groups, as several Linux distributions set it) makes `0775` directories: let the first write
///   create the directory, which it makes `0700` whatever the umask, or `chmod 700` it. Only the
///   mode of the directory is checked, not its owner (`dart:io` does not tell it) nor its parents,
///   and symbolic links are followed: every directory above the file must belong to this user (or
///   root). A program run as root that caches inside a directory an ordinary user owns follows a
///   link that user plants there. Each new file is written in a new directory that only this user
///   can open and is made owner-only (`chmod 600`, so `chmod` must be on the `PATH`) before
///   anything is written to it, whatever the umask; the rename keeps that mode. A new directory
///   (the cache directory, or one for a new file) that is not empty once it is owner-only (another
///   user wrote into it before the `chmod`) is not used: the write throws and the directory is
///   left as it is. On Windows nothing is checked: the file inherits the ACL of its folder, so use
///   a folder in the user's profile (`%LOCALAPPDATA%\<app>`).
final class FileOidcConfigurationCache implements OidcConfigurationCache {
  /// A cache in the file at [path].
  FileOidcConfigurationCache(this.path) : _store = OidcFileStore(path) {
    if (path.isEmpty) {
      throw ArgumentError.value(path, 'path', 'must not be empty');
    }
  }

  /// The file.
  final String path;

  final OidcFileStore _store;

  @override
  Future<OidcCacheEntry?> read(Uri issuer) => _store.read(issuer);

  @override
  Future<void> write(OidcCacheEntry entry) => _store.write(entry);

  @override
  Future<void> remove(Uri issuer) => _store.remove(issuer);
}
