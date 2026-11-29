/// @docImport 'package:secure_flow/src/errors.dart';
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:secure_flow/src/browser_open_io.dart';
import 'package:secure_flow/src/device_code.dart';
import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/presenter.dart';

/// Opens [url] in the default browser of the desktop: `/usr/bin/open` on macOS, `xdg-open` on
/// Linux, `rundll32.exe url.dll,FileProtocolHandler` of the Windows system folder on Windows. The
/// opener is started by its absolute path (on Linux where `xdg-open` is found in `/usr/bin`,
/// `/bin`, `/usr/local/bin` or an absolute folder of `PATH`), never by its bare name and never
/// from the current folder. The URL is passed as one argument, without a shell. It only opens
/// the URL; `SystemBrowserPresenter` runs a whole flow.
///
/// [url] must be an `http` or `https` URL with a host; anything else (`file:`, an app's scheme)
/// throws an [ArgumentError], as the opener would hand it to whatever program is registered for it.
///
/// The URL is in the arguments of the opener, and of a browser that was not running yet. Other
/// accounts of the machine can read them on Linux (`/proc/<pid>/cmdline`) and on macOS (`ps`).
/// A flow of this package therefore never passes its real URL here, only its launch address
/// ([SecureFlow.run]); do not pass a URL that holds a secret yourself.
///
/// Throws an [UnsupportedError] on other systems (Android, iOS, Fuchsia) and on the web, and a
/// [StateError] when the command fails or, on Linux, when no `xdg-open` is found in those
/// folders. No message contains the URL.
Future<void> openInSystemBrowser(Uri url) => openWithBrowserCommand(
  url,
  operatingSystem: Platform.operatingSystem,
  environment: Platform.environment,
  exists: (String path) => File(path).existsSync(),
);

/// Shows a flow in the system browser: opens its launch address with [open]
/// ([openInSystemBrowser] by default); the answer comes back over the loopback server. Kind
/// [SecurePresenterKind.systemBrowser]; in the environment when there is a display.
///
/// What it protects against: the answer is taken only from the loopback interface, on the flow's
/// path, with the flow's `Host` (no DNS rebinding), with the state of this run (compared in
/// constant time, good once), before the timeout; nothing of the flow is logged.
///
/// Other accounts of the machine: the arguments of the opener (`xdg-open`, `open`, `rundll32`)
/// and, when the browser was not running yet, of the browser for as long as it runs, are readable
/// by every local account on Linux (`/proc/<pid>/cmdline`) and macOS (`ps`). They hold only the
/// launch address of the run, which is good for one request; the URL of the flow (its state, and
/// the PKCE challenge and nonce of an OAuth request) goes to the browser in the answer to that
/// request ([SecureFlow.run] describes the launch). On Linux and macOS the launch address and the
/// answer are taken only from a connection of this program's own account (or of root), so
/// another account that reads the launch address can end the run but not answer it. An answer
/// waits until 3 seconds have passed since the launch address was fetched, and 15 seconds where
/// the system cannot tell the account, for a second request to the launch address, which ends
/// the run.
///
/// What it does not protect against: programs of the same account, which can read the browser's
/// memory, drive the browser, or read this program's; an administrator; and a browser that is
/// not the person's.
final class SystemBrowserPresenter extends LoopbackPresenter {
  /// A presenter that opens URLs with [open]; replace it only in tests.
  const SystemBrowserPresenter({this.open = openInSystemBrowser});

  /// Opens the URL of the flow.
  final ShowUrl open;

  @override
  SecurePresenterKind get kind => SecurePresenterKind.systemBrowser;

  @override
  FutureOr<void> show(Uri url) => open(url);
}

/// A terminal. Kind [SecurePresenterKind.console]; in the environment when stdin and stderr are
/// terminals.
///
/// * As a [LoopbackPresenter] it writes the launch address of a flow, and nothing else, as one
///   line to the sink (stderr by default), for the person to open in a browser on the same
///   machine. It is only a URL on a terminal: anyone who sees the terminal sees it. It is good
///   for one request (opening it twice ends the run), and the answer can only come from a browser
///   that reaches this machine's loopback interface, as the same account on Linux and macOS. Over SSH that needs a port forward (`ssh -L <port>:<host>:<port>`, while the flow
///   waits); without it the run ends with a [SecureFlowTimeout] whose message says so.
/// * As a [PromptPresenter] (a `CodeEntryFlow`) it writes the prompt to the sink and reads one line
///   from the input (stdin by default): no browser at all. What is typed is visible on the
///   terminal.
/// * As a [DeviceCodePresenter] (a `FacebookDeviceFlow`) it writes one line to the sink: the page
///   to open on another device and the code to type there ([DeviceCode.toString]). Nothing else
///   of the flow is written.
final class ConsolePresenter extends LoopbackPresenter
    implements PromptPresenter, DeviceCodePresenter {
  /// A presenter that writes to [sink] (stderr when null) and reads lines from [input] (the lines
  /// of stdin when null). Each prompt takes the next line of [input]; [input] is listened to once per
  /// prompt, so pass a broadcast stream to prompt more than once (it does not replay lines that were
  /// sent while nobody listened).
  ConsolePresenter({StringSink? sink, Stream<String>? input})
    : _sink = sink,
      _input = input;

  final StringSink? _sink;
  final Stream<String>? _input;

  /// The lines of stdin, read once for the whole program.
  static final Stream<String> _stdinLines = stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .asBroadcastStream();

  @override
  SecurePresenterKind get kind => SecurePresenterKind.console;

  @override
  void show(Uri url) => (_sink ?? stderr).writeln(url);

  @override
  String timeoutHint(SecureFlowSession session) =>
      'If the browser runs on another machine (an SSH session), run the flow again and, while '
      'it waits, forward the port of the URL it shows: '
      'ssh -L <port>:${session.host.hostName}:<port> <this machine>. This run is over and its '
      'port is closed; the next run listens on a new port unless the app fixes one.';

  @override
  void showDeviceCode(DeviceCode code) => (_sink ?? stderr).writeln(code);

  @override
  Future<String> prompt(String prompt) async {
    (_sink ?? stderr).write('$prompt: ');
    final String? line = await (_input ?? _stdinLines)
        .cast<String?>()
        .firstWhere((String? _) => true, orElse: () => null);
    if (line == null) {
      throw StateError('The input ended before a line was typed.');
    }
    return line;
  }
}

/// Shows a flow with a function the app supplies ([show]: `url_launcher`, a browser tab of a
/// plugin, a window or a web view of the app); the answer comes back over the loopback server.
///
/// [kind] says what [show] displays: [SecurePresenterKind.systemBrowser] by default (an external
/// browser, as `url_launcher` opens it on a desktop), [SecurePresenterKind.inAppBrowser],
/// [SecurePresenterKind.embeddedWebView] (an OAuth flow refuses it), [SecurePresenterKind.console] or
/// [SecurePresenterKind.other]. A wrong kind defeats the ranking: a web view declared as a system
/// browser would be used for OAuth.
final class CallbackPresenter extends LoopbackPresenter {
  /// A presenter that shows URLs with [show]. [kind] cannot be
  /// [SecurePresenterKind.providerApp] or [SecurePresenterKind.inPage], which return results
  /// without the loopback server.
  CallbackPresenter(
    ShowUrl show, {
    this.kind = SecurePresenterKind.systemBrowser,
  }) : _show = show {
    if (kind == SecurePresenterKind.providerApp ||
        kind == SecurePresenterKind.inPage) {
      throw ArgumentError.value(
        kind,
        'kind',
        'a provider app or an in-page presenter does not show a URL',
      );
    }
  }

  final ShowUrl _show;

  @override
  final SecurePresenterKind kind;

  @override
  FutureOr<void> show(Uri url) => _show(url);
}
