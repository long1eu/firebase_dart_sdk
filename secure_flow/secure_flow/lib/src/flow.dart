/// @docImport 'package:secure_flow/src/flows/oauth_flow.dart';
library;

import 'dart:async';

import 'package:secure_flow/src/deadline.dart';
import 'package:secure_flow/src/environment.dart';
import 'package:secure_flow/src/errors.dart';
import 'package:secure_flow/src/loopback_runner_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/loopback_server.dart';
import 'package:secure_flow/src/loopback_settings.dart';
import 'package:secure_flow/src/origins.dart';
import 'package:secure_flow/src/presenter.dart';

/// What a flow is for. A presenter may use it to choose how it shows the flow, but a presenter
/// that does not know a purpose (one added later) must still show what the flow hands it: the URL
/// of a loopback flow, the code of a device flow.
enum SecureFlowPurpose {
  /// An OAuth 2.0 authorization code request whose redirect comes back to the loopback server.
  oauth,

  /// A reCAPTCHA check served from the loopback server.
  recaptcha,

  /// A code typed by the person into a page of the loopback server.
  codeEntry,

  /// A device sign-in (OAuth 2.0 device authorization, RFC 8628, or a provider's variant of it):
  /// the person opens a page on another device and types a code there, while the flow polls the
  /// provider. No loopback server.
  deviceCode,
}

/// The host name the browser uses to reach the loopback server. The server checks that every
/// request carries exactly this name (and the port) in its `Host` header, so that a page of another
/// site whose name resolves to the loopback address (DNS rebinding) is refused.
enum SecureFlowHost {
  /// `127.0.0.1`: only 127.0.0.1 is bound. The host of OAuth loopback redirects (RFC 8252).
  loopbackIPv4('127.0.0.1'),

  /// `localhost`: 127.0.0.1 and, on the same port, ::1 are bound, so that a browser that resolves
  /// `localhost` to ::1 first still reaches this server and no other process. The host of a
  /// reCAPTCHA page; the key must list `localhost` among its domains (not there by default).
  localhost('localhost');

  const SecureFlowHost(this.hostName);

  /// The name in the URL and in the `Host` header.
  final String hostName;
}

/// How the answer of a flow is encoded.
enum SecureAnswerEncoding {
  /// In the query of a GET (an OAuth redirect).
  query,

  /// In an `application/x-www-form-urlencoded` POST body (a form of a page of the flow).
  form,
}

/// Which request completes a flow: its method and encoding, and its path.
final class SecureAnswer {
  /// A GET whose query carries the answer. [path] is the path of the request; null for a random
  /// one.
  const SecureAnswer.query({this.path})
    : encoding = SecureAnswerEncoding.query,
      allowedOrigin = null;

  /// A form POST whose body carries the answer. [path] is the path of the request; null for a
  /// random one. Only a form of the loopback server's own pages may send it: a request whose
  /// `Origin` is another one is refused.
  const SecureAnswer.form({this.path})
    : encoding = SecureAnswerEncoding.form,
      allowedOrigin = null;

  /// A form POST whose body carries the answer, which a page of [allowedOrigin] may send too (the
  /// relay of an `AppleWebFlow`, which hands the provider's answer to the loopback server as a
  /// form). [path] is the path of the request; null for a random one.
  ///
  /// [allowedOrigin] must be an `https` origin: a host, no user info, a path that is empty or `/`,
  /// no query and no fragment; anything else (`http`, another scheme, a path) throws an
  /// [ArgumentError]. It is kept as [Uri.origin] (`https://<host>` with the host in lower case, and
  /// `:<port>` only for a port other than 443), and a request is taken when its `Origin` header,
  /// read the same way, is exactly that, or is the loopback server's own origin. An opaque origin
  /// (`Origin: null`) is never taken. As with [SecureAnswer.form], a request without an `Origin`
  /// header is taken (a browser sends one with every cross-origin form), and the state binds it.
  SecureAnswer.crossOriginForm({this.path, required Uri allowedOrigin})
    : encoding = SecureAnswerEncoding.form,
      allowedOrigin = checkedHttpsOrigin(allowedOrigin, 'allowedOrigin');

  /// The fixed path of the answer (it starts with `/`), or null for a random path for each run.
  final String? path;

  /// The other origin whose pages may post the answer ([SecureAnswer.crossOriginForm]), as
  /// `https://<host>[:<port>]`; null when only the loopback server's own pages may.
  final String? allowedOrigin;

  /// Where the answer is.
  final SecureAnswerEncoding encoding;

  /// The HTTP method of the answer: GET for [SecureAnswerEncoding.query], POST for
  /// [SecureAnswerEncoding.form].
  String get method => encoding == SecureAnswerEncoding.query ? 'GET' : 'POST';
}

/// One run of a flow on the loopback server: where it listens and what the answer must carry.
final class SecureFlowSession {
  /// Made by the presenter for each run.
  const SecureFlowSession({
    required this.host,
    required this.port,
    required this.path,
    required this.state,
  });

  /// The host name of the URLs and of the `Host` header.
  final SecureFlowHost host;

  /// The port of the loopback server.
  final int port;

  /// The path of the answer (and of the page, when the flow serves one).
  final String path;

  /// The value of the `state` parameter that the answer must carry. Secret until the answer came.
  final String state;

  /// `http://<host>:<port>`.
  String get origin => 'http://${host.hostName}:$port';

  /// `<host>:<port>`, the `Host` header every request must carry.
  String get hostHeader => '${host.hostName}:$port';

  /// The address of [path]: [origin] followed by [path], or [origin] alone when [path] is `/` (the
  /// shape of an OAuth loopback redirect URI that some providers require, for example GitHub's
  /// `http://127.0.0.1`).
  String get address => path == '/' ? origin : '$origin$path';

  /// Leaves out the path and the state.
  @override
  String toString() => 'SecureFlowSession($hostHeader)';
}

/// A page the loopback server answers with. Pages follow the light or dark setting of the system.
final class SecurePage {
  /// A short page: [title] as its heading and [text] below it, both escaped.
  const SecurePage.message({
    required String this.title,
    required String this.text,
  }) : html = null,
       contentSecurityPolicy = null,
       referrerPolicy = 'no-referrer';

  /// A whole document, sent as it is with [contentSecurityPolicy] and [referrerPolicy]. The flow
  /// that makes it escapes what it puts in.
  const SecurePage.html(
    String this.html, {
    required String this.contentSecurityPolicy,
    this.referrerPolicy = 'no-referrer',
  }) : title = null,
       text = null;

  /// The heading of a message page.
  final String? title;

  /// The text of a message page.
  final String? text;

  /// The document of an HTML page.
  final String? html;

  /// The `Content-Security-Policy` of an HTML page.
  final String? contentSecurityPolicy;

  /// The `Referrer-Policy` of the page.
  final String referrerPolicy;
}

/// Thrown by [SecureFlow.parse] for an answer that is not good enough (for example an empty
/// token): the browser gets [page] with status 400, the state stays valid, and the presenter keeps
/// waiting.
final class SecureAnswerRejected implements Exception {
  /// A rejection that answers with [page].
  const SecureAnswerRejected(this.page);

  /// What the browser is told.
  final SecurePage page;

  @override
  String toString() => 'SecureAnswerRejected: ${page.title ?? 'page'}';
}

/// A browser round trip, self-contained: what to open or serve, which request answers it, how
/// that request becomes a [T], and which presenters fit it best.
///
/// [run] starts it. Without a presenter, the flow picks the first presenter of the environment
/// whose kind comes first in [presenterKinds] and that it can drive ([canDrive]). With one, the
/// flow uses it if it accepts it, and throws [SecureFlowRefused] otherwise; it never switches to
/// another presenter on its own.
///
/// With a [LoopbackPresenter] the flow binds the loopback server on [host] and [port], makes a
/// [SecureFlowSession] (a random path unless [answer] fixes one, and the [state], random unless the
/// flow fixes it), shows [start], serves [page] on a GET of the session path that carries the
/// state, and passes the parameters of the first request that matches [answer] and carries the
/// state (compared in constant time) to [parse]. One answer is taken, ever. A flow can also
/// complete without the server, with a presenter that returns the result itself
/// ([presentDirectly]).
///
/// A presenter never looks at the type of a flow, and a flow looks only at the kind of a
/// presenter and at the interfaces it implements, so third parties can write either.
abstract class SecureFlow<T> {
  /// For subclasses.
  const SecureFlow();

  /// How long [run] waits for an answer when no timeout is given: five minutes.
  static const Duration defaultTimeout = Duration(minutes: 5);

  /// How long the loopback port of a run stays bound after the run ended without a taken answer
  /// (its timeout, its cancel, a presenter that threw after the launch address was fetched, or a
  /// request that ended the run): one hour.
  ///
  /// The page the person was sent to may still be open, and its answer can come after the app gave
  /// up. With the port free, the next program to bind it, another local account's included, would
  /// receive that answer (for an `AppleWebFlow`, the ID token and the code). So the port stays
  /// taken: every request to it, the launch address of the ended run included, gets [failedPage]
  /// with status 400 and nothing of it is read. The hold ends after this time, when the process
  /// exits, or when a new run binds the same fixed [port]; that run has a launch address and a
  /// state of its own. It does not keep a command line tool from exiting. A run that ended with an
  /// answer, or before its launch address was shown, or whose presenter threw before anything
  /// fetched the launch address (nobody was sent to a page), closes its port at once.
  ///
  /// An isolate holds at most four ports: a fifth abandoned run releases the oldest hold, so a
  /// program whose runs keep timing out does not gather ports and isolates for an hour each. A
  /// hold made by another isolate of the process stops answering when a new run binds its port,
  /// and keeps the port bound until its time is over.
  ///
  /// While a run is going on, a second run on the same fixed [port] fails with the
  /// `SocketException` of a port in use; two servers on one port would each get a part of the
  /// connections.
  static const Duration abandonedPortHold = Duration(hours: 1);

  /// What the flow is for.
  SecureFlowPurpose get purpose;

  /// The presenter kinds this flow accepts, best first.
  List<SecurePresenterKind> get presenterKinds;

  /// Whether this flow can drive [presenter] (its kind aside): by default, a [LoopbackPresenter].
  bool canDrive(SecurePresenter presenter) => presenter is LoopbackPresenter;

  /// Completes the flow with [presenter] without the loopback server, or returns null (the
  /// default) to run it on the server. [SecureFlow.run] applies the timeout and the cancel.
  Future<T>? presentDirectly(SecurePresenter presenter) => null;

  /// [presentDirectly] with a signal: [abandoned] completes when [run] gives up on the result
  /// because its timeout or its cancel came first (never when the result, or an error, came
  /// first). A flow passes it on to a presenter that can stop (a provider app closing its sheet).
  /// [run] calls this one; by default it calls [presentDirectly] and ignores the signal, so a flow
  /// that overrides only [presentDirectly] works as before.
  Future<T>? presentDirectlyUntil(
    SecurePresenter presenter, {
    required Future<void> abandoned,
  }) => presentDirectly(presenter);

  /// Runs the flow and returns its result.
  ///
  /// [presenter], when given, must be of a kind in [presenterKinds] that the flow can drive;
  /// otherwise a [SecureFlowRefused] is thrown before anything starts. Without one, the flow picks
  /// from [environment] ([SecureEnvironment.current] when null); a [SecureFlowNoPresenter] says
  /// that none fits.
  ///
  /// Throws a [SecureFlowTimeout] when no answer came within [timeout] ([defaultTimeout] when null)
  /// and a [SecureFlowCancelled] when [cancel] completes (with a value or an error) first. The
  /// loopback server takes no answer after either, as after every other exit, but its port stays
  /// bound for [abandonedPortHold] so that no other program receives an answer that comes late.
  /// An error of [parse], or of the presenter, is rethrown as it is.
  ///
  /// On the loopback server, a [SecureFlowRefused] also ends a run that something else took part
  /// in: a second request to the launch address ([LoopbackPresenter.show]), a request to it that
  /// is not a GET, or a request from a connection of another account of the machine (on Linux and
  /// macOS, where the system tells; everywhere, one that does not come from 127.0.0.1 or ::1). No
  /// answer is accepted after that; run the flow again. A request to a path that is not part of
  /// the flow gets a 404 and changes nothing. An answer is never taken sooner than 3 seconds
  /// after the launch address was fetched, so that a second fetch of it can still end the run;
  /// where the system cannot tell the account of a connection, the wait is 15 seconds.
  ///
  /// A run whose result changes an account for good (a link) can require the check of the
  /// account: see [SecureFlowAccountCheck.runWithAccountCheck].
  ///
  /// The timeout and [cancel] bound the whole run, with every presenter, the work of [parse] and
  /// [map] included (an OAuth code exchange): when either comes while an answer is being parsed,
  /// [run] throws at once, the browser that sent the answer gets [failedPage], and the late
  /// result is dropped. The work itself is not stopped, so give a network call of [map] its own
  /// timeout, shorter than this one, to keep it from outliving the run. A flow that overrides
  /// [presentDirectlyUntil] can stop its own work at that moment (a `FacebookDeviceFlow` stops
  /// polling and aborts its request in flight).
  Future<T> run({
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration? timeout,
    Future<void>? cancel,
  }) async {
    timeout ??= defaultTimeout;
    final SecurePresenter chosen = presenter == null
        ? choosePresenter(environment ?? SecureEnvironment.current())
        : _accepted(presenter);
    final Completer<void> abandoned = Completer<void>();
    final Future<T>? direct = presentDirectlyUntil(
      chosen,
      abandoned: abandoned.future,
    );
    if (direct != null) {
      return withDeadline(
        direct,
        timeout: timeout,
        cancel: cancel,
        onAbandon: abandoned.complete,
      );
    }
    if (chosen is! LoopbackPresenter) {
      throw SecureFlowRefused(
        'A ${purpose.name} flow cannot run with this ${chosen.kind.name} presenter.',
      );
    }
    final Stopwatch clock = Stopwatch()..start();
    if (accountCheckRequired) {
      // Before prepare(): a run that is refused fetches nothing (no discovery document).
      await withDeadline(
        ensureAccountCheck(),
        timeout: timeout,
        cancel: cancel,
      );
    }
    final Completer<void> stop = Completer<void>();
    final SecureFlow<T> prepared;
    try {
      prepared = await withDeadline(
        Future<SecureFlow<T>>.sync(() => prepare(cancel: stop.future)),
        timeout: timeout,
        cancel: cancel,
      );
    } finally {
      stop.complete();
    }
    final Duration remaining = timeout - clock.elapsed;
    if (remaining <= Duration.zero) {
      throw timeoutError(timeout, null);
    }
    return runOnLoopback<T>(
      prepared,
      chosen,
      timeout: remaining,
      reportedTimeout: timeout,
      cancel: cancel,
    );
  }

  /// The flow to run on the loopback server, made before the server starts: this flow (the
  /// default), or one with what it had to fetch first (the discovery document of an
  /// [OAuthFlow.discovery]). [run] bounds it by its timeout and cancel; [cancel] completes when
  /// [run] no longer waits for it (stop the work then). Not called for a presenter that completes
  /// the flow itself ([presentDirectly]).
  Future<SecureFlow<T>> prepare({required Future<void> cancel}) async => this;

  /// The presenter of [environment] that fits best: the first one, in the order of
  /// [presenterKinds], that this flow can drive. Throws a [SecureFlowNoPresenter] when none does.
  SecurePresenter choosePresenter(SecureEnvironment environment) {
    final List<SecurePresenter> available = environment.presenters;
    for (final SecurePresenterKind kind in presenterKinds) {
      for (final SecurePresenter presenter in available) {
        if (presenter.kind == kind && canDrive(presenter)) {
          return presenter;
        }
      }
    }
    throw SecureFlowNoPresenter(
      'No presenter of $environment fits a ${purpose.name} flow (it takes '
      '${presenterKinds.map((SecurePresenterKind k) => k.name).join(', ')}): pass one.',
    );
  }

  SecurePresenter _accepted(SecurePresenter presenter) {
    if (!presenterKinds.contains(presenter.kind) || !canDrive(presenter)) {
      throw SecureFlowRefused(
        'A ${purpose.name} flow does not run with a ${presenter.kind.name} presenter '
        '(it takes ${presenterKinds.map((SecurePresenterKind k) => k.name).join(', ')}).',
      );
    }
    return presenter;
  }

  /// The host name the browser reaches the loopback server by.
  SecureFlowHost get host;

  /// The port of the loopback server; 0 (the default) for any free port.
  int get port => 0;

  /// Which request completes the flow.
  SecureAnswer get answer;

  /// The state the answer must carry, or null (the default) for a new random one for each run.
  String? get state => null;

  /// The URL the browser is sent to for [session]: the loopback server redirects to it from the
  /// launch address the presenter is shown ([LoopbackPresenter.show]). Called once for each run.
  Uri start(SecureFlowSession session);

  /// The page served on a GET of the session path whose `state` query parameter is the session's,
  /// or null (the default) when the flow serves no page. Called once for each such GET.
  SecurePage? page(SecureFlowSession session) => null;

  /// The result of the flow from the [parameters] of the answer (the `state` removed), for
  /// [session]. Throw [SecureAnswerRejected] to refuse the answer and keep waiting; any other error
  /// ends the flow (the browser gets [failedPage]) and is rethrown by the presenter as it is.
  FutureOr<T> parse(Map<String, String> parameters, SecureFlowSession session);

  /// The page of a request to another path, or of a request that comes after the answer.
  SecurePage get notFoundPage => const SecurePage.message(
    title: 'Not found',
    text: 'This address only answers a flow of the app.',
  );

  /// The page of a request with another `Host`, `Origin` or state.
  SecurePage get rejectedPage => const SecurePage.message(
    title: 'Not this request',
    text:
        'This request does not belong to the flow in progress. Return to the app and try again.',
  );

  /// The page of a taken answer.
  SecurePage get donePage => const SecurePage.message(
    title: 'Done',
    text: 'You can close this window and return to the app.',
  );

  /// The page of an answer whose [parse] failed.
  SecurePage get failedPage => const SecurePage.message(
    title: 'Something went wrong',
    text: 'The app could not use this answer. Return to the app and try again.',
  );

  /// This flow, with [convert] applied to its result before the browser gets [donePage]: work that
  /// decides whether the round trip worked (an OAuth code exchange) runs while the browser waits,
  /// and an error of [convert] gives the browser [failedPage]. [convert] runs within the timeout
  /// and the cancel of [run]: when either ends the run first, its result is dropped.
  SecureFlow<R> map<R>(FutureOr<R> Function(T value) convert) =>
      _MappedFlow<T, R>(this, convert);
}

/// [SecureFlow.run] for a result that changes an account for good.
extension SecureFlowAccountCheck<T> on SecureFlow<T> {
  /// [SecureFlow.run], which takes part on the loopback server only where the system tells which
  /// account a connection belongs to.
  ///
  /// Where it cannot (the 15 second case of [SecureFlow.run]), the run throws a
  /// [SecureFlowRefused] with [SecureFlowRefused.accountCheckUnavailable] before the flow is
  /// prepared (no discovery document is fetched), before the server is bound and before anything
  /// is shown, and a connection whose account cannot be told during the run ends it instead of
  /// being held. Use it when the result changes an account for good and without a sign the
  /// person would notice: linking a provider to the signed-in user, for example. A sign-in that
  /// another account completes signs the app in to that account's identity, which the person
  /// sees; a link it completes adds its identity to the person's account.
  ///
  /// It changes nothing for a presenter that completes the flow itself
  /// ([SecureFlow.presentDirectly]: a provider app, a terminal prompt, a device code, so every
  /// `FacebookDeviceFlow`), which has no loopback server.
  ///
  /// The requirement holds for every run that starts inside this one (a flow that a `map` or a
  /// presenter of yours runs), and for a flow whose `run` is overridden as long as it ends in
  /// [SecureFlow.run]; the parameters are those of [SecureFlow.run].
  Future<T> runWithAccountCheck({
    SecurePresenter? presenter,
    SecureEnvironment? environment,
    Duration? timeout,
    Future<void>? cancel,
  }) => requiringAccountCheck(
    () => run(
      presenter: presenter,
      environment: environment,
      timeout: timeout,
      cancel: cancel,
    ),
  );
}

final class _MappedFlow<T, R> extends SecureFlow<R> {
  const _MappedFlow(this._flow, this._convert);

  final SecureFlow<T> _flow;
  final FutureOr<R> Function(T value) _convert;

  @override
  SecureFlowPurpose get purpose => _flow.purpose;

  @override
  List<SecurePresenterKind> get presenterKinds => _flow.presenterKinds;

  @override
  bool canDrive(SecurePresenter presenter) => _flow.canDrive(presenter);

  @override
  Future<R>? presentDirectly(SecurePresenter presenter) {
    final Future<T>? direct = _flow.presentDirectly(presenter);
    return direct?.then<R>(_convert);
  }

  @override
  Future<R>? presentDirectlyUntil(
    SecurePresenter presenter, {
    required Future<void> abandoned,
  }) {
    final Future<T>? direct = _flow.presentDirectlyUntil(
      presenter,
      abandoned: abandoned,
    );
    return direct?.then<R>(_convert);
  }

  @override
  Future<SecureFlow<R>> prepare({required Future<void> cancel}) async {
    final SecureFlow<T> prepared = await _flow.prepare(cancel: cancel);
    return identical(prepared, _flow)
        ? this
        : _MappedFlow<T, R>(prepared, _convert);
  }

  @override
  SecureFlowHost get host => _flow.host;

  @override
  int get port => _flow.port;

  @override
  SecureAnswer get answer => _flow.answer;

  @override
  String? get state => _flow.state;

  @override
  Uri start(SecureFlowSession session) => _flow.start(session);

  @override
  SecurePage? page(SecureFlowSession session) => _flow.page(session);

  @override
  Future<R> parse(
    Map<String, String> parameters,
    SecureFlowSession session,
  ) async => _convert(await _flow.parse(parameters, session));

  @override
  SecurePage get notFoundPage => _flow.notFoundPage;

  @override
  SecurePage get rejectedPage => _flow.rejectedPage;

  @override
  SecurePage get donePage => _flow.donePage;

  @override
  SecurePage get failedPage => _flow.failedPage;
}
