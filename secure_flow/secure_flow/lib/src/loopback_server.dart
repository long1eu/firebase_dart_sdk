// The one-shot HTTP server on the loopback interface that every presenter of this package runs a
// flow on. Needs dart:io; not exported.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:secure_flow/src/deadline.dart';
import 'package:secure_flow/src/errors.dart';
import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/origins.dart';
import 'package:secure_flow/src/loopback_settings.dart';
import 'package:secure_flow/src/pages.dart';
import 'package:secure_flow/src/peer_owner.dart';
import 'package:secure_flow/src/presenter.dart';
import 'package:secure_flow/src/secrets.dart';
import 'package:secure_flow/src/run_once.dart';

/// The largest form body taken: a reCAPTCHA token is a few kilobytes.
const int maxFormBytes = 64 * 1024;

/// How long an answer is held after the launch address was fetched, when the system cannot tell
/// which account a connection belongs to ([PeerOwner.unknown]): a second fetch of the launch
/// address within that time ends the run.
///
/// It has to outlast the start of a browser that was not running: a program of another account
/// that read the launch address from the opener's arguments fetches it at once, and the person's
/// browser is the second fetch only once it is up. Measured on an Apple-silicon laptop, from the
/// start of the browser's process to its first request: Firefox that was not running, with a new
/// profile, 2.1 seconds the first time and 1.0 the second; Chrome, whose program was already in
/// memory, 0.4 to 0.5 seconds. 15 seconds is seven times the slowest of these, for a slow disk, a
/// machine under load or a session restore. The cost is small: a person seldom completes a
/// provider's page in less, and an answer that does come sooner only waits out the rest.
const Duration defaultLaunchGrace = Duration(seconds: 15);

/// How long an answer is held after the launch address was fetched in every run, also when every
/// connection reads as this program's own account: a second fetch of the launch address within
/// that time ends the run.
///
/// The check of the account tells accounts apart, not programs. A program of the person's own
/// account that relays connections (`ssh -D`, a debugging proxy, a port forward of an editor)
/// makes a connection of another account read as the person's. Whoever fetched the launch
/// address through such a relay before a browser that was still starting then has no answer
/// taken until the browser's own fetch has had this long to come and end the run. 3 seconds is
/// above the slowest measured start ([defaultLaunchGrace]: 0.4 to 2.1 seconds, the 2.1 a cold
/// start of Firefox) and costs nothing a person notices: a provider's page is seldom completed
/// sooner. It narrows that race; it does not close it (a browser can start slower than that),
/// and the relay belongs to the same account, which this package does not protect against.
const Duration defaultLaunchHold = Duration(seconds: 3);

/// Runs [flow] on a new loopback server: [presenter] shows the launch address, and the server is
/// closed when this returns or throws, whatever the reason. See [SecureFlow.run].
///
/// The [LoopbackSettings] of the zone can replace what tells which account a connection belongs
/// to ([systemPeerOwner]) and how long an answer is held ([defaultLaunchHold], and
/// [defaultLaunchGrace] when nothing can tell), for tests. In a zone that requires the check of
/// the account ([requiringAccountCheck]) a connection whose account cannot be told ends the run;
/// [SecureFlow.run] has called [ensureAccountCheck] before.
///
/// A run that ends after an answer was taken closes its port, and so does one whose launch
/// address nobody was given: the URL could not be built, or the presenter threw and nothing
/// fetched the address. A run that showed its launch address and ends without a taken answer (the
/// timeout, the cancel, a request that ended the run, a presenter that threw after the address
/// was fetched) keeps its port bound for [hold] ([SecureFlow.abandonedPortHold] when null) and
/// answers every request there with the flow's failed page, so that no other program can bind the
/// port and receive an answer that comes late. Nothing of the ended run is taken there: not its
/// launch address, not its answer. A new run on the same port has a launch address and a state of
/// its own, and the checks above are those of the new run. An error of the hold itself (a
/// [SecureFlow.failedPage] that throws) is dropped: the run ends with its own error, and the
/// server is closed in every case.
///
/// A second run on a fixed port ([SecureFlow.port]) whose run still goes on throws the
/// [SocketException] of a second bind and leaves the first run alone ([LoopbackServer.bind]).
///
/// A flow that runs once learns here whether its URL was given to a browser ([giveUrl],
/// [urlNeverGiven]).
Future<T> runOnLoopback<T>(
  SecureFlow<T> flow,
  LoopbackPresenter presenter, {
  required Duration timeout,
  Duration? reportedTimeout,
  Future<void>? cancel,
  Duration? hold,
}) async {
  final LoopbackSettings settings = LoopbackSettings.current;
  final PeerOwnerLookup peerOwner = settings.peerOwner ?? systemPeerOwner;
  final bool requireAccountCheck = accountCheckRequired;
  final LoopbackServer server = await LoopbackServer.bind(
    port: flow.port,
    alsoIPv6: flow.host == SecureFlowHost.localhost,
  );
  _Round<T>? round;
  try {
    final SecureFlowSession session = SecureFlowSession(
      host: flow.host,
      port: server.port,
      path: flow.answer.path ?? '/${randomUnreservedString()}',
      state: flow.state ?? randomUnreservedString(),
    );
    String launchPath;
    do {
      launchPath = '/${randomNonce()}';
    } while (launchPath == session.path);
    final _Round<T> started = round = _Round<T>(
      flow,
      session,
      launchPath: launchPath,
      peerOwner: peerOwner,
      launchGrace: settings.launchGrace ?? defaultLaunchGrace,
      launchHold: settings.launchHold ?? defaultLaunchHold,
      requireAccountCheck: requireAccountCheck,
    );
    server.listen(started.handle);
    return await started.run(
      show: presenter.show,
      timeout: timeout,
      reportedTimeout: reportedTimeout ?? timeout,
      cancel: cancel,
      hint: presenter.timeoutHint(session),
    );
  } finally {
    round?.releaseUnusedUrl();
    try {
      if (round != null && round.abandoned) {
        await _holdPort(
          server,
          flow.failedPage,
          hold ?? SecureFlow.abandonedPortHold,
        );
      }
    } on Object {
      // The run already ends with an error of its own (it was abandoned), which the caller must
      // get; without a hold the port is released with the server, as before 0.4.1.
    } finally {
      await server.close();
    }
  }
}

/// Throws the [SecureFlowRefused] with [SecureFlowRefused.accountCheckUnavailable] unless the
/// lookup in force (the one of the [LoopbackSettings] of the zone, else [systemPeerOwner])
/// recognises a connection of this program itself as its own. [SecureFlow.run] calls it for a
/// run that requires the check of the account, before it prepares the flow, binds the server or
/// shows anything.
Future<void> ensureAccountCheck() async {
  final PeerOwnerLookup peerOwner =
      LoopbackSettings.current.peerOwner ?? systemPeerOwner;
  if (!await _recognisesOwn(peerOwner)) {
    throw const SecureFlowRefused(
      peerCheckUnavailableMessage,
      accountCheckUnavailable: true,
    );
  }
}

/// Whether [peerOwner] recognises a connection of this program as its own: the check of the
/// account works here. Asked about a connection to a listener of its own, opened and accepted
/// here, so both ends exist and nothing of it reaches the server of the run.
Future<bool> _recognisesOwn(PeerOwnerLookup peerOwner) async {
  ServerSocket? listener;
  Socket? probe;
  Socket? accepted;
  try {
    listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final Future<Socket> accepting = listener.first;
    probe = await Socket.connect(
      InternetAddress.loopbackIPv4,
      listener.port,
      timeout: const Duration(seconds: 5),
    );
    accepted = await accepting.timeout(const Duration(seconds: 5));
    return await peerOwner(probe.address.address, probe.port, listener.port) ==
        PeerOwner.own;
  } on Object {
    return false;
  } finally {
    probe?.destroy();
    accepted?.destroy();
    await listener?.close();
  }
}

/// What the isolate that holds an abandoned port is started with.
typedef _HoldRequest = ({
  int port,
  bool alsoIPv6,
  Duration hold,

  /// The failed page of the run. A [SecurePage] is a final class of strings, so it can be sent
  /// to the isolate, which renders it for each response.
  SecurePage page,
  SendPort ready,
});

/// The most abandoned ports an isolate keeps bound at a time: a fifth hold releases the oldest.
///
/// Every hold costs an isolate and a port for up to [SecureFlow.abandonedPortHold]. Without a
/// limit, an app whose sign-in is given up again and again (a button pressed, the browser
/// closed) would add one of each every time, for an hour each. Four covers the person who tries
/// a few times in a row, on a new random port each time, and the oldest hold is the one whose
/// page is least likely to be still open. A flow with a fixed port never needs more than one:
/// its next run takes the hold over.
///
/// The count is this isolate's, as [_heldPorts] is: isolates of one process share no memory, so
/// a process whose sign-ins run in several isolates can hold four ports for each of them.
const int maxHeldPorts = 4;

/// The header of the request by which a run that has bound a held port asks the holds of other
/// isolates to stop answering there ([_yieldOthers]). A web page cannot send it: a header of its
/// own makes a browser ask first (a CORS preflight), and neither a hold nor a run allows it.
const String _takeoverHeader = 'x-secure-flow-takeover';

/// The header a hold answers such a request with. A running flow never sends it.
const String _holdHeader = 'x-secure-flow-hold';

/// How long a run that takes a port over waits for a hold of another isolate to answer.
const Duration _yieldWait = Duration(seconds: 1);

/// The ports this isolate's running flows are bound to, fixed or not, from before the bind to the
/// close of the server: see [LoopbackServer.bind].
final Set<int> _livePorts = <int>{};

/// The abandoned ports this isolate keeps bound, oldest first, each with the port that releases
/// it and the time its hold has run for.
final Map<int, ({SendPort release, Stopwatch held, Duration hold})> _heldPorts =
    <int, ({SendPort release, Stopwatch held, Duration hold})>{};

/// Keeps the port of [server] bound for [hold] after its run ended without a taken answer, and
/// answers every request there with [page] and status 400, reading nothing of it.
///
/// The port is held by an isolate of its own, bound before [server] closes, so that it is never
/// free in between. An isolate, because a listening socket keeps its isolate alive: held here, it
/// would keep a command line tool from exiting for the whole of [hold]. The process still exits
/// when its main isolate is done, and the port is released then.
///
/// At most [maxHeldPorts] are held at a time: the oldest hold is released for a new one.
Future<void> _holdPort(
  LoopbackServer server,
  SecurePage page,
  Duration hold,
) async {
  if (hold <= Duration.zero) {
    return;
  }
  // Rendered once here, so that a page that cannot be rendered fails in this isolate.
  renderPage(page);
  final ReceivePort ready = ReceivePort();
  try {
    await Isolate.spawn<_HoldRequest>(_holdAbandonedPort, (
      port: server.port,
      alsoIPv6: server.addressCount > 1,
      hold: hold,
      page: page,
      ready: ready.sendPort,
    ), onExit: ready.sendPort);
  } on Object {
    // No isolate can be started here: the port is released with the server, as before 0.4.1.
    ready.close();
    rethrow;
  }
  // The port that releases the hold, or null when the isolate ended without one.
  final Object? release = await ready.first;
  if (release is! SendPort) {
    return;
  }
  _heldPorts.removeWhere(
    (int _, ({SendPort release, Stopwatch held, Duration hold}) held) =>
        held.held.elapsed >= held.hold,
  );
  _heldPorts[server.port] = (
    release: release,
    held: Stopwatch()..start(),
    hold: hold,
  );
  while (_heldPorts.length > maxHeldPorts) {
    await _releaseHeldPort(_heldPorts.keys.first);
  }
}

/// Releases the hold on [port], if this isolate has one: a new run on the same fixed port has
/// bound it and takes its requests from now on, or newer holds took its place ([maxHeldPorts]).
Future<void> _releaseHeldPort(int port) async {
  final ({SendPort release, Stopwatch held, Duration hold})? held = _heldPorts
      .remove(port);
  if (held == null || held.held.elapsed >= held.hold) {
    return;
  }
  final ReceivePort released = ReceivePort();
  held.release.send(released.sendPort);
  // An isolate whose hold ended in this very moment never answers.
  await released.first.timeout(_pageGrace, onTimeout: () => null);
  released.close();
}

/// Makes the holds that other isolates of this process have on [port] stop answering there, after
/// this isolate bound it for a new run, and throws [inUse] when a running flow of another isolate
/// answers there instead.
///
/// Isolates share no memory, and nothing in `dart:io` lists the isolates that have bound a shared
/// socket, so a hold that another isolate started (one that may have ended since) cannot be
/// released as [_releaseHeldPort] releases this isolate's own. The port itself is what every
/// isolate of the process can reach: this server is bound but does not listen yet, so a request
/// to the port goes to whoever else accepts connections there. It carries [_takeoverHeader]. A
/// hold answers it with [_holdHeader] and closes the servers it answers with (it keeps the port
/// bound, see [_holdAbandonedPort]); the next request goes to the next hold. When nothing answers
/// within [_yieldWait], no other isolate accepts connections on the port and this run has them
/// all. An answer without [_holdHeader] is a running flow's.
///
/// Anything on the machine can send that request. All it achieves is that a late answer to the
/// held port gets no page: the port stays bound, and nothing of an ended run is read either way.
Future<void> _yieldOthers(int port, SocketException inUse) async {
  // More rounds than one isolate holds ports; a port is held once for each isolate at most.
  for (int round = 0; round < 4 * maxHeldPorts; round++) {
    final HttpClient client = HttpClient()..connectionTimeout = _yieldWait;
    try {
      final HttpClientRequest request = await client.get(
        InternetAddress.loopbackIPv4.address,
        port,
        '/',
      );
      request
        ..followRedirects = false
        ..headers.set(_takeoverHeader, '1');
      final HttpClientResponse response = await request.close().timeout(
        _yieldWait,
      );
      final bool hold = response.headers.value(_holdHeader) != null;
      await response.drain<void>().timeout(_yieldWait);
      if (!hold) {
        throw inUse;
      }
    } on TimeoutException {
      return;
    } on HttpException {
      return;
    } on SocketException catch (error) {
      if (identical(error, inUse)) {
        rethrow;
      }
      return;
    } finally {
      client.close(force: true);
    }
  }
}

/// The isolate that holds an abandoned port: binds it next to the server that is about to close
/// (`shared`, which only this process can do; see [LoopbackServer.bind]), sends the port that
/// releases it to the `ready` port of [request], and ends after its `hold` or when released.
///
/// Each address is bound twice: by a socket that is never listened to, which keeps the port bound
/// for the whole hold, and by the server that answers. A request with [_takeoverHeader] closes
/// the servers and leaves the sockets: a run of another isolate has bound the port and takes its
/// requests ([_yieldOthers]).
Future<void> _holdAbandonedPort(_HoldRequest request) async {
  final List<ServerSocket> bound = <ServerSocket>[];
  final List<HttpServer> servers = <HttpServer>[];
  Future<void> yieldPort() async {
    for (final HttpServer server in servers) {
      await server.close(force: true);
    }
  }

  Future<void> close() async {
    await yieldPort();
    for (final ServerSocket socket in bound) {
      await socket.close();
    }
  }

  try {
    for (final InternetAddress address in <InternetAddress>[
      InternetAddress.loopbackIPv4,
      if (request.alsoIPv6) InternetAddress.loopbackIPv6,
    ]) {
      final bool v6Only = address.type == InternetAddressType.IPv6;
      bound.add(
        await ServerSocket.bind(
          address,
          request.port,
          v6Only: v6Only,
          shared: true,
        ),
      );
      servers.add(
        await HttpServer.bind(
          address,
          request.port,
          v6Only: v6Only,
          shared: true,
        ),
      );
    }
  } on SocketException {
    await close();
    return;
  }
  final ReceivePort control = ReceivePort();
  Timer? timer;
  Future<void> release() async {
    timer?.cancel();
    control.close();
    await close();
  }

  timer = Timer(request.hold, () => unawaited(release()));
  control.listen((Object? released) async {
    await release();
    if (released is SendPort) {
      released.send(null);
    }
  });
  for (final HttpServer server in servers) {
    server.listen(
      (HttpRequest received) =>
          unawaited(_answerAbandoned(received, request.page, yieldPort)),
      onError: (Object _) {},
    );
  }
  request.ready.send(control.sendPort);
}

/// Answers a request to an abandoned port: status 400 and [page], the failed page of its run,
/// whatever the request is. Its body is dropped unread (see [_dropBody]). The page has a nonce
/// of its own for each response and, as every page of a run, takes a query out of the browser's
/// history: a redirect that comes late carries the code and the state there.
///
/// A request with [_takeoverHeader] is answered with [_holdHeader], and [yieldPort] is called
/// after it. Nothing is thrown: an uncaught error would end the isolate, and the hold with it.
Future<void> _answerAbandoned(
  HttpRequest received,
  SecurePage page,
  Future<void> Function() yieldPort,
) async {
  try {
    final bool takeover = received.headers.value(_takeoverHeader) != null;
    bool dropQuery = false;
    try {
      dropQuery = received.method == 'GET' && received.uri.hasQuery;
    } on Object {
      // An address that cannot be read has no query to drop.
    }
    await _dropBody(received);
    final ({String html, String contentSecurityPolicy}) rendered = renderPage(
      page,
      dropQuery: dropQuery,
    );
    await _writePage(
      received,
      HttpStatus.badRequest,
      html: rendered.html,
      contentSecurityPolicy: rendered.contentSecurityPolicy,
      referrerPolicy: page.referrerPolicy,
      hold: takeover,
    );
    if (takeover) {
      await yieldPort();
    }
  } on Object {
    received.response.close().ignore();
  }
}

/// Reads the body of [request] and drops it, up to [_maxDrainedBytes] and for at most
/// [_pageGrace]: an answer sent while unread data waits closes the connection with a reset, and
/// the browser then shows an error of its own instead of the page.
Future<void> _dropBody(HttpRequest request) async {
  int seen = 0;
  try {
    await for (final Uint8List chunk in request.timeout(_pageGrace)) {
      seen += chunk.length;
      if (seen > _maxDrainedBytes) {
        return;
      }
    }
  } on Object {
    // A body that stalls or breaks off: the page is sent anyway.
  }
}

/// Writes a page of the loopback server to [request] with its fixed headers.
Future<void> _writePage(
  HttpRequest request,
  int status, {
  required String html,
  required String contentSecurityPolicy,
  required String referrerPolicy,
  String? refusal,
  bool hold = false,
}) async {
  try {
    final HttpResponse response = request.response
      ..statusCode = status
      ..headers.contentType = ContentType.html
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set('referrer-policy', referrerPolicy)
      ..headers.set('x-content-type-options', 'nosniff')
      ..headers.set('x-frame-options', 'DENY')
      ..headers.set('content-security-policy', contentSecurityPolicy);
    if (refusal != null) {
      response.headers.set('x-secure-flow-refusal', refusal);
    }
    if (hold) {
      response.headers.set(_holdHeader, 'yielded');
    }
    response.write(html);
    await response.close();
  } on Object {
    // The browser went away, or the server was closed; nothing to tell it.
  }
}

/// One run of a flow: which requests answer it and when it ends.
///
/// The presenter is not shown the URL of the flow ([SecureFlow.start]) but the launch address,
/// `http://<host>:<port>/<128 random bits>`: the opener and a browser that was not running carry
/// what they open in their arguments, which other accounts of the machine can read on Linux and
/// macOS, and the URL of the flow holds its state (and an OAuth request its PKCE challenge and
/// nonce). The first GET of the launch address is answered with a redirect to the URL of the flow,
/// which then exists only inside the person's browser.
///
/// * The launch address is good once. A second request to it, at any time before the answer is
///   taken, ends the run with a [SecureFlowRefused], and so does a request to it that is not a
///   GET or does not carry the server's `Host`. Nothing is taken afterwards. A HEAD is the
///   exception: it gets a 405, does not use the address up and ends nothing (a program that
///   looks at a link before the person opens it sends one).
/// * A request to a path that is neither the launch address nor the flow's gets the not-found
///   page, before and after the launch, and ends nothing: a web page open in a browser of the
///   machine can make such a request to a port it guesses (an image, a fetch without CORS), and
///   must not be able to end a sign-in with it.
/// * Nothing of the flow's path is answered before the launch address was fetched.
/// * The launch address, the page of the flow and its answer are taken only from a connection of
///   this program's own account ([PeerOwner.own]). One of another account ([PeerOwner.foreign])
///   is refused and ends the run; so is one that does not come from a loopback address
///   ([isLoopbackPeer]), without a lookup.
/// * An answer is held until `launchHold` has passed since the launch address was fetched, in
///   every run: whoever fetches the launch address first makes the person's browser the second
///   fetch, which ends the run.
/// * When the system cannot tell ([PeerOwner.unknown]), the answer is held until `launchGrace`
///   has passed instead. What is left is a browser that needs longer than that to make its
///   request. A run that requires the check ([requiringAccountCheck]) ends instead of holding.
///
/// The timeout and the cancel end the run whenever they come before its outcome is decided, also
/// while an answer is being parsed (the work of `map`): the browser that sent that answer gets the
/// flow's failed page, and the late result of the parser is dropped (the work is not stopped), as
/// a direct presenter drops it (see `withDeadline`).
final class _Round<T> {
  _Round(
    this.flow,
    this.session, {
    required this.launchPath,
    required this.peerOwner,
    required this.launchGrace,
    required this.launchHold,
    required this.requireAccountCheck,
  });

  final SecureFlow<T> flow;
  final SecureFlowSession session;

  /// The path of the launch address.
  final String launchPath;
  final PeerOwnerLookup peerOwner;
  final Duration launchGrace;
  final Duration launchHold;

  /// A connection whose account is unknown ends the run instead of being held.
  final bool requireAccountCheck;
  final Completer<T> _result = Completer<T>();

  /// Where the launch address redirects to: [SecureFlow.start] of this run. Null until built.
  Uri? _target;

  /// The launch address was answered with the redirect: a browser was given [_target].
  bool _redirected = false;

  /// The launch address was requested (once: a second request ends the run; a HEAD does not
  /// count).
  bool _launched = false;

  /// Runs from the moment the launch address was answered with the redirect.
  final Stopwatch _sinceLaunch = Stopwatch();

  /// The owner of a connection that was let in could not be told: the answer waits for
  /// [launchGrace] instead of [launchHold].
  bool _holdAnswer = false;

  /// Completes when the answer that is being held may go on (see [_release]).
  Completer<void>? _held;

  /// An answer is being parsed; other answers wait for its outcome by getting a 404.
  bool _busy = false;

  /// The outcome of the run is decided: an answer was taken, or the parser, the presenter, the
  /// timeout or the cancel ended the run. Nothing else changes it, and nothing else is answered.
  bool _decided = false;

  /// The request whose answer is being parsed, until it is given its page.
  HttpRequest? _parsing;

  /// The launch address of the run was handed to the presenter, which has not failed.
  bool _shown = false;

  /// An answer ended the run: its parser returned a result, or failed for good.
  bool _answerTaken = false;

  /// Whether the launch address was shown, or fetched, and no answer ended the run (the timeout,
  /// the cancel, the presenter or a request that ended the run did, or the run still goes on): an
  /// answer may still come to its port.
  ///
  /// Not so when the presenter threw and nothing fetched the address: as far as this run knows,
  /// nobody was shown anything (an opener that is missing or fails), and no browser has the URL
  /// an answer would come from.
  bool get abandoned => (_shown || _launched) && !_answerTaken;

  /// Tells a flow that runs once that no browser was given the URL it built for this run, if so
  /// ([urlNeverGiven]; [_launch] tells it of the other case). Called when the run has ended.
  void releaseUnusedUrl() {
    final Uri? target = _target;
    if (target != null && !_redirected) {
      urlNeverGiven(target);
    }
  }

  Future<T> run({
    required ShowUrl show,
    required Duration timeout,
    required Duration reportedTimeout,
    required Future<void>? cancel,
    required String? hint,
  }) async {
    final SecureFlowTimeout timedOut = timeoutError(reportedTimeout, hint);
    final Timer timer = Timer(
      timeout,
      () => unawaited(_end(timedOut, StackTrace.current)),
    );
    if (cancel != null) {
      void cancelled([Object? _]) =>
          unawaited(_end(const SecureFlowCancelled(), StackTrace.current));
      unawaited(cancel.then<void>(cancelled, onError: cancelled));
    }
    // Not awaited before the wait: a presenter may return only once the browser is done.
    unawaited(
      Future<void>.sync(() {
        // Built before anything is shown, so that its errors end the run with nothing opened
        // and no port held.
        _target = flow.start(session);
        // From the call on: a presenter may show the address long before it returns.
        _shown = true;
        return show(Uri.parse('${session.origin}$launchPath'));
      }).then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          _shown = false;
          unawaited(_end(error, stackTrace));
        },
      ),
    );
    try {
      return await _result.future;
    } finally {
      timer.cancel();
    }
  }

  /// Ends the run with [error] unless its outcome is already decided. The browser whose answer is
  /// being parsed gets the failed page first; whatever the parser returns later is dropped.
  Future<void> _end(Object error, StackTrace stackTrace) async {
    if (_decided) {
      return;
    }
    _decided = true;
    final HttpRequest? parsing = _parsing;
    _parsing = null;
    if (parsing != null) {
      // A browser that does not read its page does not hold the run past the deadline.
      await _respond(
        parsing,
        HttpStatus.badRequest,
        flow.failedPage,
      ).timeout(_pageGrace, onTimeout: () {});
    }
    _fail(error, stackTrace);
  }

  /// Stops holding an answer: its time has passed, or the run has ended.
  void _release() {
    final Completer<void>? held = _held;
    _held = null;
    if (held != null && !held.isCompleted) {
      held.complete();
    }
  }

  void _fail(Object error, StackTrace stackTrace) {
    _release();
    if (!_result.isCompleted) {
      _result.completeError(error, stackTrace);
    }
  }

  void handle(HttpRequest request) => unawaited(
    // Nothing a request does may end the program with an uncaught error: what [_guarded] does
    // not answer itself only has its connection closed.
    _guarded(request).catchError((Object _) {
      request.response.close().ignore();
    }),
  );

  /// [_dispatch], with a request that `dart:io` cannot read (a header it refuses to parse)
  /// answered as a rejected one, with status 400 and the reason `malformed`.
  Future<void> _guarded(HttpRequest request) async {
    try {
      await _dispatch(request);
    } on HttpException {
      await _reject(request, _Refusal.malformed);
    } on FormatException {
      await _reject(request, _Refusal.malformed);
    }
  }

  Future<void> _dispatch(HttpRequest request) async {
    final String path = request.uri.path;
    if (_decided) {
      return _respond(request, HttpStatus.notFound, flow.notFoundPage);
    }
    // Neither comparison tells, by the time it takes, how much of a path was right.
    if (constantTimeEquals(path, launchPath)) {
      return _launch(request);
    }
    if (!constantTimeEquals(path, session.path)) {
      // Not an address of the flow: a browser's own requests (its icons), or a web page that
      // guesses the port. Nothing of the run changes.
      return _respond(request, HttpStatus.notFound, flow.notFoundPage);
    }
    if (_busy) {
      return _respond(request, HttpStatus.notFound, flow.notFoundPage);
    }
    if (_single(request, HttpHeaders.hostHeader)?.toLowerCase() !=
        session.hostHeader) {
      return _reject(request, _Refusal.host);
    }
    if (!_sinceLaunch.isRunning) {
      return _reject(request, _Refusal.launch);
    }
    final SecureAnswer answer = flow.answer;
    if (request.method == 'GET') {
      final Map<String, String>? query = _queryOf(request.uri);
      if (answer.encoding == SecureAnswerEncoding.query) {
        return _take(request, query);
      }
      if (!_carriesState(query)) {
        return _reject(request, _Refusal.state);
      }
      // Built only for a request that carries the state.
      final SecurePage? page = flow.page(session);
      if (page == null) {
        return _respond(request, HttpStatus.notFound, flow.notFoundPage);
      }
      if (!await _admit(request)) {
        return;
      }
      return _respond(request, HttpStatus.ok, page);
    }
    if (request.method == 'POST' &&
        answer.encoding == SecureAnswerEncoding.form) {
      return _takeForm(request);
    }
    return _respond(request, HttpStatus.notFound, flow.notFoundPage);
  }

  /// The first request to the launch address gets the redirect to the URL of the flow; any other
  /// one ends the run, a HEAD aside (405, and the address stays good).
  Future<void> _launch(HttpRequest request) async {
    if (request.method == 'HEAD') {
      return _methodNotAllowed(request);
    }
    if (_launched) {
      return _abort(request, _Abort.launchedTwice);
    }
    // Set before anything is awaited: a second request finds it even while the first one is
    // still being checked.
    _launched = true;
    if (request.method != 'GET' ||
        _single(request, HttpHeaders.hostHeader)?.toLowerCase() !=
            session.hostHeader) {
      return _abort(request, _Abort.launchRequest);
    }
    if (!await _admit(request)) {
      return;
    }
    _redirected = true;
    try {
      giveUrl(_target!);
    } on StateError catch (error, stackTrace) {
      // Another run of the same flow object gave its URL to a browser first: this one gives
      // nothing, as the state of the flow is good for one request.
      _decided = true;
      await _respond(
        request,
        HttpStatus.badRequest,
        flow.failedPage,
      ).timeout(_pageGrace, onTimeout: () {});
      _fail(error, stackTrace);
      return;
    }
    _sinceLaunch.start();
    try {
      request.response
        ..statusCode = HttpStatus.found
        ..headers.set(HttpHeaders.locationHeader, _target.toString())
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set('referrer-policy', 'no-referrer')
        ..headers.set('x-content-type-options', 'nosniff')
        ..headers.contentLength = 0;
      await request.response.close();
    } on Object {
      // The browser went away, or the server was closed; nothing to tell it.
    }
  }

  /// The answer to a HEAD of the launch address: 405 without a body.
  Future<void> _methodNotAllowed(HttpRequest request) async {
    try {
      request.response
        ..statusCode = HttpStatus.methodNotAllowed
        ..headers.set(HttpHeaders.allowHeader, 'GET')
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set('x-content-type-options', 'nosniff')
        ..headers.contentLength = 0;
      await request.response.close();
    } on Object {
      // The client went away, or the server was closed; nothing to tell it.
    }
  }

  /// Whether [request] comes from a connection that may take part in the run: one of this
  /// program's own account, or one whose owner the system cannot tell (the answer is then held
  /// for longer, [_holdAnswer]). A connection of another account ends the run and gets false, as
  /// does a request whose run ended while its owner was looked up (it gets the not-found page).
  ///
  /// A connection that does not come from a loopback address is another account's without a
  /// lookup, on every system: the lookups find a connection only by the address both of its ends
  /// share, and a client that picks another source address must not turn "another account" into
  /// "cannot tell".
  Future<bool> _admit(HttpRequest request) async {
    final HttpConnectionInfo? info = request.connectionInfo;
    PeerOwner owner;
    try {
      if (info == null) {
        owner = PeerOwner.unknown;
      } else if (!isLoopbackPeer(info.remoteAddress.address)) {
        owner = PeerOwner.foreign;
      } else {
        owner = await peerOwner(
          info.remoteAddress.address,
          info.remotePort,
          info.localPort,
        );
      }
    } on Object {
      owner = PeerOwner.unknown;
    }
    if (_decided) {
      await _respond(request, HttpStatus.notFound, flow.notFoundPage);
      return false;
    }
    switch (owner) {
      case PeerOwner.own:
        return true;
      case PeerOwner.unknown:
        if (requireAccountCheck) {
          await _abort(request, _Abort.unverified);
          return false;
        }
        _holdAnswer = true;
        return true;
      case PeerOwner.foreign:
        await _abort(request, _Abort.account);
        return false;
    }
  }

  /// Ends the run because of [request]: it gets the rejected page with the reason, the browser
  /// whose answer was being held or parsed gets the failed page, and the run fails with a
  /// [SecureFlowRefused]. Nothing is taken afterwards.
  Future<void> _abort(HttpRequest request, _Abort reason) async {
    final StackTrace stackTrace = StackTrace.current;
    final HttpRequest? parsing = _parsing;
    _decided = true;
    _parsing = null;
    await Future.wait(<Future<void>>[
      _rejectWith(
        request,
        reason.status,
        reason.header,
        reason.text,
      ).timeout(_pageGrace, onTimeout: () {}),
      if (parsing != null)
        _respond(
          parsing,
          HttpStatus.badRequest,
          flow.failedPage,
        ).timeout(_pageGrace, onTimeout: () {}),
    ]);
    _fail(SecureFlowRefused(reason.error), stackTrace);
  }

  /// The single value of the header [name] of [request]; null when it is missing or repeated.
  static String? _single(HttpRequest request, String name) {
    final List<String>? values = request.headers[name];
    return values == null || values.length != 1 ? null : values.single;
  }

  Future<void> _takeForm(HttpRequest request) async {
    final List<String>? origins = request.headers['origin'];
    if (origins != null &&
        (origins.length != 1 || !_fromAllowedOrigin(origins.single))) {
      return _reject(request, _Refusal.origin);
    }
    if (request.headers.contentType?.mimeType !=
        'application/x-www-form-urlencoded') {
      return _reject(request, _Refusal.contentType);
    }
    final Uint8List? body = await _readBody(request);
    if (body == null) {
      return _respond(
        request,
        HttpStatus.requestEntityTooLarge,
        const SecurePage.message(
          title: 'Too large',
          text: 'The answer is too large. Return to the app and try again.',
        ),
      );
    }
    Map<String, String>? form;
    try {
      form = Uri.splitQueryString(utf8.decode(body));
    } on FormatException {
      form = null;
    } on ArgumentError {
      form = null;
    }
    return _take(request, form);
  }

  /// Parses an answer that carries the state; the first one that is not rejected ends the run,
  /// unless the timeout, the cancel or the presenter ends it while the answer is parsed.
  Future<void> _take(
    HttpRequest request,
    Map<String, String>? parameters,
  ) async {
    if (!_carriesState(parameters)) {
      return _reject(request, _Refusal.state);
    }
    if (_busy || _decided) {
      return _respond(request, HttpStatus.notFound, flow.notFoundPage);
    }
    _busy = true;
    if (!await _admit(request)) {
      return;
    }
    _parsing = request;
    // Held, not parsed: nothing is done with an answer (no code is exchanged) while a second
    // fetch of the launch address can still end the run.
    final Duration hold = _holdAnswer && launchGrace > launchHold
        ? launchGrace
        : launchHold;
    final Duration left = hold - _sinceLaunch.elapsed;
    if (left > Duration.zero) {
      final Completer<void> held = _held = Completer<void>();
      final Timer timer = Timer(left, _release);
      await held.future;
      timer.cancel();
    }
    if (_decided) {
      // The run ended while the answer was held; the browser has its page.
      return;
    }
    final Map<String, String> answer = Map<String, String>.of(parameters!)
      ..remove('state');
    final T value;
    try {
      value = await flow.parse(answer, session);
    } on SecureAnswerRejected catch (rejection) {
      if (_decided) {
        // The run ended while the answer was parsed; the browser has its page.
        return;
      }
      _busy = false;
      _parsing = null;
      return _respond(request, HttpStatus.badRequest, rejection.page);
    } on Object catch (error, stackTrace) {
      if (_decided) {
        return;
      }
      _decided = true;
      _answerTaken = true;
      _parsing = null;
      await _respond(request, HttpStatus.badRequest, flow.failedPage);
      _fail(error, stackTrace);
      return;
    }
    if (_decided) {
      return;
    }
    _decided = true;
    _answerTaken = true;
    _parsing = null;
    await _respond(request, HttpStatus.ok, flow.donePage);
    if (!_result.isCompleted) {
      _result.complete(value);
    }
  }

  /// Whether a form with the `Origin` header [origin] may answer: the server's own origin, or, for a
  /// [SecureAnswer.crossOriginForm], exactly its allowed origin. An opaque origin (`null`) never. (A
  /// form without the header may answer too, as the state binds it; one with two headers may not.)
  bool _fromAllowedOrigin(String origin) {
    if (origin.toLowerCase() == session.origin) {
      return true;
    }
    final String? allowed = flow.answer.allowedOrigin;
    return allowed != null && httpsOriginOf(origin) == allowed;
  }

  bool _carriesState(Map<String, String>? parameters) =>
      parameters != null &&
      constantTimeEquals(parameters['state'] ?? '', session.state);

  /// The rejected page with [reason]: in the `x-secure-flow-refusal` header and, on a message
  /// page, at the end of the text. The reason names the check (`host`, `origin`, `content-type`,
  /// `malformed`, `state`, `launch`), never a value of the request or of the run.
  Future<void> _reject(HttpRequest request, _Refusal reason) =>
      _rejectWith(request, HttpStatus.badRequest, reason.header, reason.text);

  Future<void> _rejectWith(
    HttpRequest request,
    int status,
    String header,
    String reason,
  ) {
    final SecurePage page = flow.rejectedPage;
    final String? title = page.title;
    final String? text = page.text;
    return _respond(
      request,
      status,
      title == null || text == null
          ? page
          : SecurePage.message(title: title, text: '$text $reason'),
      refusal: header,
    );
  }

  Future<void> _respond(
    HttpRequest request,
    int status,
    SecurePage page, {
    String? refusal,
  }) {
    // An answer in the query is taken out of the browser's history by the page it gets.
    final ({String html, String contentSecurityPolicy}) rendered = renderPage(
      page,
      dropQuery: request.method == 'GET' && request.uri.hasQuery,
    );
    return _writePage(
      request,
      status,
      html: rendered.html,
      contentSecurityPolicy: rendered.contentSecurityPolicy,
      referrerPolicy: page.referrerPolicy,
      refusal: refusal,
    );
  }
}

/// The query parameters of [uri], or null when they do not decode (an invalid UTF-8 escape).
Map<String, String>? _queryOf(Uri uri) {
  try {
    return uri.queryParameters;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// The body of [request], or null when it is larger than [maxFormBytes].
///
/// The rest of a body that is too large is read and dropped, up to [_maxDrainedBytes]: an answer
/// sent while the client is still writing closes the connection with unread data, and on Windows
/// the client then sees a reset instead of the answer.
Future<Uint8List?> _readBody(HttpRequest request) async {
  final BytesBuilder bytes = BytesBuilder(copy: false);
  int seen = 0;
  try {
    await for (final Uint8List chunk in request) {
      seen += chunk.length;
      if (seen > _maxDrainedBytes) {
        return null;
      }
      if (seen <= maxFormBytes) {
        bytes.add(chunk);
      }
    }
  } on HttpException {
    return null;
  }
  return seen > maxFormBytes ? null : bytes.takeBytes();
}

/// How long the run waits, once the timeout or the cancel has ended it, for the failed page to reach
/// the browser whose answer was being parsed.
const Duration _pageGrace = Duration(seconds: 1);

/// How much of a body [_readBody] reads before it gives up on the connection.
const int _maxDrainedBytes = 1024 * 1024;

/// A one-shot HTTP server on the loopback interface: bound by [bind], closed by [close].
final class LoopbackServer {
  LoopbackServer._(this._servers);

  final List<HttpServer> _servers;

  /// The port of the server (the same on every address it is bound to).
  int get port => _servers.first.port;

  /// The number of addresses bound: 1 (127.0.0.1) or 2 (127.0.0.1 and ::1).
  int get addressCount => _servers.length;

  /// Binds 127.0.0.1 on [port] (0: any free port), never another interface.
  ///
  /// The sockets are `shared`: a second bind of the same address and port in this process, from
  /// any isolate, gets the socket that is already open. A run needs that for one thing only: the
  /// isolate that holds its port, should it end without an answer, binds the port before the
  /// server closes, and a new run on a held port binds it before the hold ends, so the port is
  /// never free in between. `shared` sets no socket option and gives another process nothing:
  /// `dart:io` sets `SO_REUSEADDR` on Linux and macOS and `SO_EXCLUSIVEADDRUSE` on Windows with
  /// and without it, never `SO_REUSEPORT`, so a bind of another process fails while this one
  /// listens (Dart SDK, `runtime/bin/socket.cc` and `socket_{linux,macos,win}.cc`).
  ///
  /// Two running flows never share a port: `dart:io` hands each connection to one of the servers
  /// of a shared socket, so both runs would fail. A fixed [port] is therefore bound in three
  /// steps:
  ///
  /// 1. A port that a run of this isolate is bound to is bound again without `shared`, which
  ///    fails as a second bind always did: with the [SocketException] of `dart:io`. The first run
  ///    goes on.
  /// 2. Otherwise the port is first bound without `shared`, and that socket closed again. When
  ///    that works, nothing has the port, and nothing of this process waits for an answer on it.
  ///    When another process has it, the [SocketException] of the system is rethrown. When this
  ///    process has it, the bind fails with the error of step 1, and the port is taken over:
  /// 3. The port is bound `shared`. A hold of this isolate is released once the new server is
  ///    bound, never before. Without one, the holder is another isolate, which this one cannot
  ///    name: its holds are asked to stop answering, and when a running flow answers instead, the
  ///    server is closed and the error of step 2 thrown (see [_yieldOthers]).
  ///
  /// What is left: two isolates that bind the same free fixed port in the same instant both pass
  /// step 2 and share it. The set of bound ports is this isolate's; isolates share no memory, and
  /// `dart:io` does not tell a caller of `bind` whether its socket was already open.
  ///
  /// With [alsoIPv6], ::1 is bound on the same port too, so that a browser that resolves
  /// `localhost` to ::1 first reaches this server and not another process that holds ::1 on that
  /// port. When the machine has no IPv6 loopback at all, only 127.0.0.1 is bound (nothing can
  /// listen on ::1 then). When ::1 is taken on the port that 127.0.0.1 got, another port is tried,
  /// up to five times; with a fixed [port] the [SocketException] is rethrown.
  static Future<LoopbackServer> bind({
    int port = 0,
    bool alsoIPv6 = false,
  }) async {
    if (port == 0) {
      final List<HttpServer> servers = await _bindShared(0, alsoIPv6);
      _livePorts.add(servers.first.port);
      return LoopbackServer._(servers);
    }
    // One fixed port at a time: a second run on the same port, started while the first one is
    // still binding, waits here and then finds the first one's server, or its failure.
    final Future<void> before = _fixedBind;
    final Completer<void> done = Completer<void>();
    _fixedBind = done.future;
    await before;
    try {
      return await _bindFixed(port, alsoIPv6);
    } finally {
      done.complete();
    }
  }

  /// Completes when the last call of [bind] with a fixed port has bound it or failed.
  static Future<void> _fixedBind = Future<void>.value();

  static Future<LoopbackServer> _bindFixed(int port, bool alsoIPv6) async {
    if (_livePorts.contains(port)) {
      // Throws: a run of this isolate has the port.
      final ServerSocket second = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await second.close();
      throw SocketException(
        'Failed to create server socket',
        osError: const OSError('Address already in use'),
        address: InternetAddress.loopbackIPv4,
        port: port,
      );
    }
    _livePorts.add(port);
    try {
      final SocketException? inUse = _heldPorts.containsKey(port)
          ? null
          : await _boundByThisProcess(port);
      final List<HttpServer> servers = await _bindShared(port, alsoIPv6);
      try {
        if (_heldPorts.containsKey(port)) {
          await _releaseHeldPort(port);
        } else if (inUse != null) {
          await _yieldOthers(port, inUse);
        }
      } on Object {
        for (final HttpServer server in servers) {
          await server.close(force: true);
        }
        rethrow;
      }
      return LoopbackServer._(servers);
    } on Object {
      _livePorts.remove(port);
      rethrow;
    }
  }

  /// Whether this process has [port] bound on 127.0.0.1 already: the error of a bind without
  /// `shared` when it has, null when nothing has the port. Rethrows the error of the system when
  /// another process has it.
  ///
  /// `dart:io` refuses a second bind of this process itself, before it asks the system, with an
  /// error that carries no code of the system (-1).
  static Future<SocketException?> _boundByThisProcess(int port) async {
    try {
      final ServerSocket probe = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await probe.close();
      return null;
    } on SocketException catch (error) {
      if (error.osError?.errorCode == -1) {
        return error;
      }
      rethrow;
    }
  }

  /// The `shared` servers of [port] (0: any free port): 127.0.0.1 and, with [alsoIPv6], ::1.
  static Future<List<HttpServer>> _bindShared(int port, bool alsoIPv6) async {
    for (int attempt = 1; ; attempt++) {
      final HttpServer ipv4 = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        port,
        shared: true,
      );
      if (!alsoIPv6) {
        return <HttpServer>[ipv4];
      }
      try {
        final HttpServer ipv6 = await HttpServer.bind(
          InternetAddress.loopbackIPv6,
          ipv4.port,
          v6Only: true,
          shared: true,
        );
        return <HttpServer>[ipv4, ipv6];
      } on SocketException {
        if (!(LoopbackSettings.current.ipv6Loopback ??
            await hasIPv6Loopback())) {
          return <HttpServer>[ipv4];
        }
        await ipv4.close(force: true);
        if (port != 0 || attempt == 5) {
          rethrow;
        }
      }
    }
  }

  /// Sends every request of every address to [onRequest]. Errors of the connections are dropped.
  void listen(void Function(HttpRequest request) onRequest) {
    for (final HttpServer server in _servers) {
      server.listen(onRequest, onError: (Object _) {});
    }
  }

  /// Closes every address at once, dropping open connections. The port is free for a new run
  /// of this isolate from this call on.
  Future<void> close() {
    _livePorts.remove(port);
    return Future.wait(<Future<void>>[
      for (final HttpServer server in _servers) server.close(force: true),
    ]);
  }
}

/// Whether ::1 can be bound at all on this machine.
Future<bool> hasIPv6Loopback() async {
  try {
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv6,
      0,
      v6Only: true,
    );
    await probe.close();
    return true;
  } on SocketException {
    return false;
  }
}

/// Why the loopback server refused a request of the flow's path.
enum _Refusal {
  host('host', '(Refused: the Host header is not this server\'s.)'),
  origin(
    'origin',
    '(Refused: the page that sent it is not of an allowed origin.)',
  ),
  contentType('content-type', '(Refused: not a form.)'),
  malformed('malformed', '(Refused: the request cannot be read.)'),
  state('state', '(Refused: it does not carry the state of this run.)'),
  launch(
    'launch',
    '(Refused: the address the app opened was not opened first.)',
  );

  const _Refusal(this.header, this.text);

  /// The value of the `x-secure-flow-refusal` header.
  final String header;

  /// The sentence added to the rejected page.
  final String text;
}

/// Why the loopback server ended a run because of a request. Nothing here names a value of the
/// request or of the run.
enum _Abort {
  launchedTwice(
    HttpStatus.notFound,
    'launch-used',
    '(Stopped: the address the app opened is good once, and it was opened again.)',
    'The flow was stopped: the address the app opened is good for one request, and a second one '
        'came. Another program or account of this machine may have opened it, or the browser '
        'asked for it twice. Nothing was taken; run the flow again.',
  ),
  launchRequest(
    HttpStatus.badRequest,
    'launch-request',
    '(Stopped: the address the app opened takes one GET, with the address of this server.)',
    'The flow was stopped: the address the app opened got a request that a browser opening it '
        'does not send (not a GET, or for another host), so something other than the browser '
        'the app opened is talking to the loopback server. Nothing was taken; run the flow '
        'again.',
  ),
  account(
    HttpStatus.badRequest,
    'account',
    '(Stopped: the request comes from another account of this machine.)',
    'The flow was stopped: a request for it came from a connection that does not belong to the '
        'account this program runs as (another account of this machine, or a browser that runs '
        'as another user). Nothing was taken; run the flow again in a browser of the same '
        'account.',
  ),
  unverified(
    HttpStatus.badRequest,
    'account',
    '(Stopped: the account behind the request could not be checked.)',
    'The flow was stopped: the system could not tell which account a request for it came from, '
        'and this flow runs only where it can. Nothing was taken; run the flow again.',
  );

  const _Abort(this.status, this.header, this.text, this.error);

  /// The status of the answer to the request.
  final int status;

  /// The value of the `x-secure-flow-refusal` header.
  final String header;

  /// The sentence added to the rejected page.
  final String text;

  /// The message of the [SecureFlowRefused] the run ends with.
  final String error;
}
