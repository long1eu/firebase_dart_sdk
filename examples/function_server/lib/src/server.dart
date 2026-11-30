// The only server of the process. Every end of it ends the process: if it ended and the process did
// not, the runtime of package:firebase_functions would serve the port in its place, without any of
// the limits here.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'answer.dart';
import 'log.dart';
import 'process.dart';

/// `dart:io` cuts a connection that sent nothing, or no whole head, between one and two times this.
const Duration headerIdle = Duration(seconds: 10);

/// How long an answered connection stays while its client still sends.
const Duration lingerTime = Duration(seconds: 1);

/// After SIGTERM: how long an open request may take. Then it gets its answer from the server.
const Duration drainTime = Duration(seconds: 7);

/// And how long the answers that were started have after that. Cloud Run kills ten seconds after
/// SIGTERM.
const Duration drainRest = Duration(seconds: 2);

/// The most connections that linger at a time.
const int maxLingering = 20;

/// What no cap of [ServerOptions] can exceed: every open request may hold as much.
const int maxCap = 1 << 20;

int _lingering = 0;

/// What differs between functions. The times are checked against each other: a request gets its
/// answer from the handler, or from the watchdog, and has its whole [answerTime] to take it, before
/// the platform ends it.
final class ServerOptions {
  /// [serviceTimeout] is the `timeoutSeconds` of the function's declaration. Throws an
  /// [ArgumentError] that names what does not fit. [timedOut] and [failed] are what the server answers
  /// in the handler's place: `{}` with 504 and 500, unless given.
  ServerOptions({
    required this.buildId,
    required this.serviceTimeout,
    this.bodyCap = 8192,
    this.bodyTime = const Duration(seconds: 2),
    this.watchdog = const Duration(seconds: 12),
    this.answerTime = const Duration(seconds: 2),
    this.answerCap = 128 * 1024,
    Answer? timedOut,
    Answer? failed,
    this.mustEnd = _never,
  }) : timedOut = timedOut ?? Answer.json(504, const <String, Object>{}),
       failed = failed ?? Answer.json(500, const <String, Object>{}) {
    // ignore: avoid_positional_boolean_parameters
    void require(bool ok, String what) {
      if (!ok) {
        throw ArgumentError(what);
      }
    }

    const Duration second = Duration(seconds: 1);
    require(RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(buildId), 'buildId');
    require(bodyCap >= 0 && bodyCap <= maxCap, 'bodyCap: up to maxCap');
    require(answerCap >= 2 && answerCap <= maxCap, 'answerCap: up to maxCap');
    require(bodyTime > Duration.zero, 'bodyTime');
    require(
      watchdog >= bodyTime + second,
      'watchdog: a second more than bodyTime',
    );
    require(
      answerTime >= lingerTime + second,
      'answerTime: 2 s at least, for the linger',
    );
    require(
      watchdog + answerTime + second <= serviceTimeout,
      'watchdog + answerTime + 1 s must fit in serviceTimeout',
    );
    require(
      this.timedOut.status == 504 && bodyOf(this.timedOut, answerCap) != null,
      'timedOut: a 504 within answerCap',
    );
    require(
      this.failed.status == 500 && bodyOf(this.failed, answerCap) != null,
      'failed: a 500 within answerCap',
    );
  }

  /// Which build answers: sent with every answer, as `x-build`.
  final String buildId;

  /// When the platform ends a request.
  final Duration serviceTimeout;

  /// The most bytes of a body. Every open request may hold as many.
  final int bodyCap;

  /// All of a body, from the moment the head is here.
  final Duration bodyTime;

  /// When a request that is still open is answered [timedOut], whatever it is doing.
  final Duration watchdog;

  /// How long the client has to take an answer, from its start. Nothing else cuts one.
  final Duration answerTime;

  /// The most bytes of an answer's body. A larger one becomes [failed], before anything is sent.
  final int answerCap;

  /// What the watchdog answers.
  final Answer timedOut;

  /// What is answered for an error.
  final Answer failed;

  /// Asked after every answer, also a 500 and a 504: once it says so, the server drains and the process ends with 70, for
  /// a new one to take its place.
  final bool Function() mustEnd;

  static bool _never() => false;
}

/// A body, or the status that refuses it.
final class Body {
  const Body._(int this.refusal) : _bytes = null;
  const Body._whole(Uint8List this._bytes) : refusal = null;

  /// Null when [bytes] are the whole body. 413 when it is too large, 408 when it was not here in
  /// time, 400 when it broke off, 504 when the request has its answer already.
  final int? refusal;

  final Uint8List? _bytes;

  /// The whole body. Throws when there is a [refusal].
  Uint8List get bytes =>
      _bytes ?? (throw StateError('a refused body has no bytes'));
}

/// One request. Its body is listened to from the first moment and never cancelled: `dart:io` waits
/// for a body nobody listens to before it answers, and destroys the connection of one that is
/// cancelled. So the bytes that arrive before [read] is called are kept, up to [ServerOptions.bodyCap].
final class Exchange {
  /// Must be made in the same step in which [_request] arrives, outside its zone.
  Exchange._(this._request, this._options, this._onGone, this._onAnswered) {
    _request.response
      ..persistentConnection = false
      ..deadline = _options.watchdog + _options.answerTime;
    _body = _request.listen(
      _take,
      // `dart:io` reports a body that broke off as an error and, in the same step, the end.
      onError: (_) => _failed = true,
      onDone: _done,
    );
    _watchdog = Timer(_options.watchdog, _bark);
    _request.response.done.then((_) => _gone(), onError: (_) => _gone());
  }

  final HttpRequest _request;
  final ServerOptions _options;

  /// The method, as sent.
  String get method => _request.method;

  /// The address, as sent. `dart:io` decoded its path.
  Uri get uri => _request.uri;

  /// The headers.
  HttpHeaders get headers => _request.headers;

  /// The header [name] if it was sent exactly once, or null.
  String? header(String name) {
    final List<String>? values = headers[name];
    return values != null && values.length == 1 ? values.single : null;
  }

  /// The length the head declares, or -1.
  int get contentLength => _request.contentLength;

  /// Whether the head declares more than the server reads.
  bool get declaresTooMuch => contentLength > _options.bodyCap;
  final void Function(Exchange) _onGone;
  final void Function() _onAnswered;
  final Stopwatch _age = Stopwatch()..start();
  late final StreamSubscription<List<int>> _body;
  late final Timer _watchdog;

  /// Copies: a chunk is a view of a buffer that may be far larger than it.
  final BytesBuilder _bytes = BytesBuilder();
  bool _read = false;
  bool _tooMuch = false;
  bool _complete = false;
  bool _failed = false;
  bool _ended = false;
  bool _paused = false;
  bool _answered = false;
  void Function()? _wake;
  void Function()? _onBodyOver;
  void Function()? _onOver;
  Timer? _timer;

  /// Whether nothing may be started for this request any more: it has its answer.
  bool get over => _answered;

  /// Calls [call] when the request is [over], at once if it is: whatever still works for it must
  /// stop. One at a time: null takes it back, and a second one throws.
  void whenOver(void Function()? call) {
    if (_answered) {
      call?.call();
    } else if (call != null && _onOver != null) {
      throw StateError('whenOver was called twice');
    } else {
      _onOver = call;
    }
  }

  void _take(List<int> chunk) {
    if (_tooMuch || over) {
      return;
    }
    if (_bytes.length + chunk.length > _options.bodyCap) {
      _tooMuch = true;
      _bytes.clear();
      _wake?.call();
    } else {
      _bytes.add(chunk);
    }
  }

  void _done() {
    final int declared = contentLength;
    _complete =
        !_failed && !_upgrades && (declared < 0 || _bytes.length == declared);
    _end();
  }

  /// Of such a request `dart:io` drops the body and reports it as ended.
  bool get _upgrades => <String>[...?headers['connection']].any(
    (String v) => v.toLowerCase().split(',').any((t) => t.trim() == 'upgrade'),
  );

  void _end() {
    _ended = true;
    _wake?.call();
    _bodyOver();
  }

  void _bodyOver() {
    final void Function()? call = _onBodyOver;
    _onBodyOver = null;
    _run(call);
  }

  static void _run(void Function()? call) {
    try {
      call?.call();
    } on Object {
      // A fault of the function's, and nothing of the server's depends on it.
    }
  }

  void _pause() {
    if (!_paused && !_ended) {
      _paused = true;
      _body.pause();
    }
    _bodyOver();
  }

  /// Calls [call] once, when the body has ended or is listened to no more. Throws on a second call
  /// while the first waits: what that one would give back would stay taken.
  void whenBodyOver(void Function() call) {
    if (_ended || _paused) {
      call();
    } else if (_onBodyOver != null) {
      throw StateError('whenBodyOver was called twice');
    } else {
      _onBodyOver = call;
    }
  }

  /// The whole body, if it is here in time and not too large: otherwise a refusal, as always once the
  /// request is [over]. Call it once, at any moment; a second call throws.
  Future<Body> read() async {
    if (_read) {
      throw StateError('read was called twice');
    }
    _read = true;
    if (!_tooMuch && !_ended && !over) {
      final Completer<void> woken = Completer<void>();
      void wake() {
        if (!woken.isCompleted) {
          woken.complete();
        }
      }

      _wake = wake;
      final Duration left = _options.bodyTime - _age.elapsed;
      _timer = Timer(left.isNegative ? Duration.zero : left, wake);
      await woken.future;
      if (!over) {
        _timer?.cancel();
        _wake = null;
      }
    }
    if (over) {
      return const Body._(504);
    }
    if (_tooMuch) {
      return const Body._(413);
    }
    if (!_ended) {
      _tooMuch = true; // nothing more is kept
      _bytes.clear();
      return const Body._(408);
    }
    return _complete ? Body._whole(_bytes.takeBytes()) : const Body._(400);
  }

  /// The body stays listened to: [_answer] lingers, and what still comes is dropped.
  void _bark() => unawaited(_answer(_options.timedOut));

  /// Writes [what] whole and at once, unless there was an answer; one that is too large is replaced
  /// before its first byte. Then stays up to [lingerTime] while the client still sends, reading and
  /// dropping: closing a socket with unread bytes resets it, and the reset can overtake the answer. It
  /// never throws.
  Future<void> _answer(Answer what) async {
    if (_answered) {
      return;
    }
    _answered = true;
    _watchdog.cancel();
    _timer?.cancel();
    _bytes.clear();
    // The work stops before the answer: the CPU may be withdrawn after it.
    final void Function()? stop = _onOver;
    _onOver = null;
    _run(stop);
    // A read that still waits gets its refusal.
    final void Function()? wake = _wake;
    _wake = null;
    wake?.call();
    final HttpResponse response = _request.response;
    try {
      Answer sent = what;
      Uint8List? body = bodyOf(sent, _options.answerCap);
      if (body == null) {
        unawaited(log('answer', <String, Object>{'cap': _options.answerCap}));
        sent = _options.failed;
        body = bodyOf(sent, _options.answerCap)!;
      }
      response
        // From here on the answer has a time of its own, whatever the request took.
        ..deadline = _options.answerTime
        ..statusCode = sent.status
        ..bufferOutput = false
        ..contentLength = body.length;
      writeHeaders(sent, response.headers);
      response.headers.set('x-build', _options.buildId);
      response.add(body);
      await response.flush();
      if (!_ended && !_paused && _lingering < maxLingering) {
        _lingering++;
        final Completer<void> enough = Completer<void>();
        void wake() {
          if (!enough.isCompleted) {
            enough.complete();
          }
        }

        _wake = wake;
        _timer = Timer(lingerTime, wake);
        await enough.future;
        _timer?.cancel();
        _wake = null;
        _lingering--;
      }
      _pause();
      await response.close();
      // Of a connection that was gone before, `dart:io` would keep the timer, and all of this.
      response.deadline = null;
    } on Object {
      // The client is gone. Not logged: anyone can cause it as often as they like.
      _pause();
    }
    _gone();
    _onAnswered();
  }

  /// The connection is gone: no timer and no callback of it stays.
  void _gone() {
    _watchdog.cancel();
    _timer?.cancel();
    _wake?.call();
    _bodyOver();
    _onGone(this);
  }
}

/// Serves until the process ends: on SIGTERM, or, once [ServerOptions.mustEnd] says so after any answer, with 70.
/// It never returns. Inside [guardProcess] only.
///
/// A handler that throws, or leaves an error behind, is answered [ServerOptions.failed]. All of them, and
/// what was made before, share one error zone, so requests can share a future that fails: an error
/// never crosses into another zone, and the second request would wait for ever.
Future<Never> serveForEver(
  Future<Answer> Function(Exchange) handle,
  ServerOptions options,
) async {
  if (Zone.current[strayError] == null) {
    throw StateError('serveForEver outside guardProcess');
  }
  bool draining = false;
  final Set<Exchange> active = <Exchange>{};
  final HttpServer server = await HttpServer.bind(
    InternetAddress.anyIPv4,
    int.parse(Platform.environment['PORT'] ?? '8080'),
    shared: false,
  );
  server
    ..idleTimeout = headerIdle
    ..defaultResponseHeaders.clear();
  Future<void> drain(int code) async {
    if (draining) {
      return;
    }
    draining = true;
    Timer(
      drainTime + drainRest + const Duration(milliseconds: 500),
      () => exit(code),
    );
    try {
      unawaited(server.close());
      Future<void> wait(Duration most) async {
        final Stopwatch waited = Stopwatch()..start();
        while (active.isNotEmpty && waited.elapsed < most) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }

      await wait(drainTime);
      // An answer that started is not cut: none starts after this.
      for (final Exchange x in active.toList()) {
        x._bark();
      }
      await wait(drainRest);
      await log('exit', <String, Object>{
        'active': active.length,
      }).timeout(const Duration(milliseconds: 200));
    } finally {
      exit(code);
    }
  }

  // Whoever gave the answer: the handler, its error, or the watchdog.
  void answered() {
    try {
      if (!options.mustEnd()) {
        return;
      }
    } on Object catch (e) {
      log('mustEnd', <String, Object>{'type': '${e.runtimeType}'});
      return;
    }
    unawaited(log('stuck'));
    unawaited(drain(70));
  }

  ProcessSignal.sigterm.watch().listen((_) => drain(0));
  server.listen(
    (HttpRequest request) {
      final Exchange x = Exchange._(
        request,
        options,
        active.remove,
        answered,
      ); // first, and in this step
      active.add(x);
      void fail(Object e) {
        log('request', <String, Object>{'type': '${e.runtimeType}'});
        unawaited(x._answer(options.failed));
      }

      unawaited(
        runZoned(() async {
          try {
            await x._answer(await handle(x));
          } on Object catch (e) {
            fail(e);
          }
        }, zoneValues: <Object?, Object?>{strayError: fail}),
      );
    },
    onError: (Object e) =>
        log('server', <String, Object>{'type': '${e.runtimeType}'}),
    onDone: () {
      if (!draining) {
        exit(70);
      }
    },
  );
  serverStarted();
  unawaited(
    log('listening', <String, Object>{
      'build': options.buildId,
      'dart': Platform.version.split(' ').first,
    }),
  );
  await Completer<void>().future;
  throw StateError('the server ended');
}
