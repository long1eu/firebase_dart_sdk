import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

typedef _ChmodNative32 = Int32 Function(Pointer<Utf8> path, Uint32 mode);
typedef _ChmodNative16 = Int32 Function(Pointer<Utf8> path, Uint16 mode);
typedef _ChmodDart = int Function(Pointer<Utf8> path, int mode);

/// File modes on macOS and Linux, where `dart:io` can read a mode ([FileStat.mode]) but not set
/// one: `chmod(2)` of the C library through `dart:ffi`.
///
/// SQLite gives its `-wal` and `-shm` files the mode of the database file, so a database file
/// with [privateFile] keeps the whole cache private to the user. Windows has no POSIX modes, and
/// on Android and iOS the sandbox of the app is what keeps its files private; there
/// [forCurrentPlatform] returns null.
///
/// The same code as `lib/src/posix_file_mode.dart` of `firebase_database_dart_sqlite`; the two
/// packages have no dependency in common that could hold it.
final class PosixFileMode {
  PosixFileMode._(this._setMode);

  /// A mode setter that calls [setMode] instead of `chmod`, for tests.
  @visibleForTesting
  PosixFileMode.fake(bool Function(String path, int mode) setMode)
    : _setMode = setMode;

  /// Owner read, write and search: the mode of a cache directory this package creates.
  static const int privateDirectory = 0x1C0; // 0700

  /// Owner read and write: the mode of a cache file.
  static const int privateFile = 0x180; // 0600

  /// The permission bits of group and others.
  static const int groupAndOtherBits = 0x3F; // 0077

  /// The write bits of group and others.
  static const int groupAndOtherWriteBits = 0x12; // 0022

  final bool Function(String path, int mode) _setMode;

  /// Whether this package sets and checks file modes on this platform: macOS and Linux.
  static bool get platformHasModes => Platform.isMacOS || Platform.isLinux;

  /// `chmod` of the C library of this process, or null on another platform or where it cannot
  /// be found.
  static PosixFileMode? forCurrentPlatform() {
    if (!platformHasModes) {
      return null;
    }
    try {
      final DynamicLibrary libc = DynamicLibrary.process();
      // mode_t is 16 bits on macOS and 32 bits on Linux.
      final _ChmodDart chmod = Platform.isMacOS
          ? libc.lookupFunction<_ChmodNative16, _ChmodDart>('chmod')
          : libc.lookupFunction<_ChmodNative32, _ChmodDart>('chmod');
      return PosixFileMode._((String path, int mode) {
        final Pointer<Utf8> nativePath = path.toNativeUtf8();
        try {
          return chmod(nativePath, mode) == 0;
        } finally {
          malloc.free(nativePath);
        }
      });
    } on ArgumentError {
      return null;
    }
  }

  /// The permission bits (the low nine bits) of the file or directory at [path].
  static int permissionBits(String path) =>
      FileStat.statSync(path).mode & 0x1FF;

  /// Sets the permission bits of [path] to [mode]. Returns false when `chmod` failed, as it
  /// does for a file another account owns.
  bool setMode(String path, int mode) => _setMode(path, mode);
}
