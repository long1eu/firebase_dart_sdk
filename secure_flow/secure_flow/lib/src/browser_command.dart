/// The command that opens [url] in the default browser of [operatingSystem] (a value of
/// `Platform.operatingSystem`), with the opener named by its absolute path so that no file of the
/// same name in the current folder or earlier on the search path runs instead:
///
/// * macOS: `/usr/bin/open`.
/// * Windows: `rundll32.exe url.dll,FileProtocolHandler` from `System32` of the Windows folder,
///   which is the `SystemRoot` variable of [environment] when that is an absolute path on a drive
///   and `C:\Windows` otherwise. (Started by its bare name, Windows would look for `rundll32.exe`
///   in the folder of the program and in the current folder first.)
/// * Linux: `xdg-open` from the first of `/usr/bin`, `/bin`, `/usr/local/bin` and then the absolute
///   folders of the `PATH` variable of [environment] in which [exists] finds it. When none has
///   it, a [StateError] is thrown: the bare name is never started, as the system would then
///   search `PATH` with its relative folders and the current one.
///
/// The URL is one argument, for a process started without a shell. Null on other systems. No
/// message contains the URL.
({String executable, List<String> arguments})? browserCommand(
  String operatingSystem,
  Uri url, {
  Map<String, String> environment = const <String, String>{},
  bool Function(String path)? exists,
}) => switch (operatingSystem) {
  'macos' => (executable: '/usr/bin/open', arguments: <String>[url.toString()]),
  'windows' => (
    executable: '${_windowsFolder(environment)}\\System32\\rundll32.exe',
    arguments: <String>['url.dll,FileProtocolHandler', url.toString()],
  ),
  'linux' => (
    executable: _xdgOpen(environment, exists ?? (String _) => false),
    arguments: <String>[url.toString()],
  ),
  _ => null,
};

/// The Windows folder: `SystemRoot` (in any case of its name) when it is an absolute path on a
/// drive, `C:\Windows` otherwise.
String _windowsFolder(Map<String, String> environment) {
  for (final MapEntry<String, String> variable in environment.entries) {
    if (variable.key.toLowerCase() == 'systemroot') {
      String folder = variable.value;
      while (folder.endsWith('\\') || folder.endsWith('/')) {
        folder = folder.substring(0, folder.length - 1);
      }
      if (RegExp(r'^[A-Za-z]:[\\/][^"<>|?*]*$').hasMatch('$folder\\') &&
          !folder.contains('..')) {
        return folder;
      }
    }
  }
  return r'C:\Windows';
}

String _xdgOpen(
  Map<String, String> environment,
  bool Function(String path) exists,
) {
  final List<String> folders = <String>[
    '/usr/bin',
    '/bin',
    '/usr/local/bin',
    for (final String folder in (environment['PATH'] ?? '').split(':'))
      if (folder.startsWith('/')) folder,
  ];
  for (final String folder in folders) {
    final String path = folder.endsWith('/')
        ? '${folder}xdg-open'
        : '$folder/xdg-open';
    if (exists(path)) {
      return path;
    }
  }
  throw StateError(
    'Could not open the browser: there is no xdg-open in /usr/bin, /bin, /usr/local/bin or an '
    'absolute folder of PATH. Install xdg-utils, or pass a presenter that shows the URL another '
    'way (a ConsolePresenter prints it).',
  );
}
