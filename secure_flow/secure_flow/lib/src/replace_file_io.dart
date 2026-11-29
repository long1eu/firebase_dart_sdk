import 'dart:async';
import 'dart:io';

/// The waits between attempts to rename over a file that Windows holds: 250 ms in all, so that a
/// file another program keeps open cannot hold up a sign-in for longer.
const List<Duration> windowsRenameRetryDelays = <Duration>[
  Duration(milliseconds: 10),
  Duration(milliseconds: 20),
  Duration(milliseconds: 40),
  Duration(milliseconds: 80),
  Duration(milliseconds: 100),
];

/// `ERROR_ACCESS_DENIED` and `ERROR_SHARING_VIOLATION`: what Windows answers when a rename would
/// replace a file that another handle has open.
const Set<int> _windowsFileInUseCodes = <int>{5, 32};

/// Renames [source] to [target], replacing [target] in one step: a reader sees the old file or the
/// new one, never a part.
///
/// Windows refuses to replace a file that is open (a reader of it, a virus scanner); there the
/// rename is tried again after each of [windowsRenameRetryDelays] while it fails for that reason.
/// Any other failure, and the last one, is thrown; [source] is left in place for the caller to
/// remove. Elsewhere the rename is tried once.
///
/// [rename], [delay] and [windows] are for tests.
Future<void> replaceFile(
  File source,
  String target, {
  Future<File> Function(File source, String target)? rename,
  Future<void> Function(Duration duration)? delay,
  bool? windows,
}) async {
  final Future<File> Function(File, String) attempt =
      rename ?? (File file, String to) => file.rename(to);
  final Future<void> Function(Duration) wait =
      delay ?? (Duration d) => Future<void>.delayed(d);
  final List<Duration> delays = (windows ?? Platform.isWindows)
      ? windowsRenameRetryDelays
      : const <Duration>[];
  for (int i = 0; ; i++) {
    try {
      await attempt(source, target);
      return;
    } on FileSystemException catch (e) {
      if (i == delays.length ||
          !_windowsFileInUseCodes.contains(e.osError?.errorCode)) {
        rethrow;
      }
    }
    await wait(delays[i]);
  }
}
