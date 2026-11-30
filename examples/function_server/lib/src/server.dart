// The only server of the process. Every end of it ends the process: if it ended and the process did
// not, the runtime of package:firebase_functions would serve the port in its place, without any of
// the limits here.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'answer.dart';
import 'log.dart';
import 'process.dart';

/// `dart:io` cuts a connection that sent nothing, or no whole head, between one and two times this.
const Duration headerIdle = Duration(seconds: 10);

/// How long an answered connection stays while its client still sends.
const Duration lingerTime = Duration(seconds: 1);

/// Cloud Run kills ten seconds after SIGTERM.
const Duration drainTime = Duration(seconds: 8);

/// The most connections that linger at a time.
const int maxLingering = 20;

int _lingering = 0;

/// What differs between functions. The service's own timeout must be more than [watchdog] and 3 s.
final class ServerOptions {
  /// [buildId] is sent with every answer, as `x-build`.
  const ServerOptions({
    required this.buildId,
    this.bodyCap = 8192,
    this.bodyTime = const Duration(seconds: 2),
    this.watchdog = const Duration(seconds: 12),
    this.mustEnd = _never,
  });

  /// Which build answers.
  final String buildId;

  /// The most bytes of a body. Every open request may hold as many.
  final int bodyCap;

  /// All of a body, from the moment the head is here.
  final Duration bodyTime;

  /// When a request that is still open is answered 504, whatever it is doing. Two seconds later its
  /// connection is destroyed.
  final Duration watchdog;

  /// Asked after every answer: once it says so, the server drains and the process ends with 70, for
  /// a new one to take its place.
  final bool Function() mustEnd;

  static bool _never() => false;
}

/// A body, or the status that refuses it.
final class Body {
  const Body._(this.refusal, this.bytes);

  /// Null when [bytes] are the whole body.
  final int? refusal;

  /// Empty when [refusal] is set.
  final List<int> bytes;
}

/// One request. Its body is listened to from the first moment and never cancelled: `dart:io` waits
/// for a body nobody listens to before it answers, and destroys the connection of one that is
/// cancelled. So the bytes that arrive before [read] is called are kept, up to [ServerOptions.bodyCap].
final class Exchange {
  /// Must be made in the same step in which [_request] arrives, outside its zone.
  Exchange._(this._request, this._options, this._onGone) {
    _request.response
      ..persistentConnection = false
      ..deadline = _options.watchdog + const Duration(seconds: 2);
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

  /// The length the head declares, or -1.
  int get contentLength => _request.contentLength;

  /// Whether the head declares more than the server reads.
  bool get declaresTooMuch => contentLength > _options.bodyCap;
  final void Function(Exchange) _onGone;
  final Stopwatch _age = Stopwatch()..start();
  late final StreamSubscription<List<int>> _body;
  late final Timer _watchdog;

  /// Copies: a chunk is a view of a buffer that may be far larger than it.
  final BytesBuilder _bytes = BytesBuilder();
  bool _over = false;
  bool _complete = false;
  bool _failed = false;
  bool _ended = false;
  bool _paused = false;
  bool _answered = false;
  void Function()? _wake;
  void Function()? _onBodyOver;
  Timer? _timer;

  /// Set by whoever must stop when the watchdog ends the request.
  void Function()? onDead;

  /// Whether nothing may be started for this request any more: it has its answer.
  bool get over => _answered;

  void _take(List<int> chunk) {
    if (_over || over) {
      return;
    }
    if (_bytes.length + chunk.length > _options.bodyCap) {
      _over = true;
      _bytes.clear();
      _wake?.call();
    } else {
      _bytes.add(chunk);
    }
  }

  void _done() {
    final int declared = contentLength;
    _complete = !_failed && (declared < 0 || _bytes.length == declared);
    _end();
  }

  void _end() {
    _ended = true;
    _wake?.call();
    _bodyOver();
  }

  void _bodyOver() {
    final void Function()? call = _onBodyOver;
    _onBodyOver = null;
    call?.call();
  }

  void _pause() {
    if (!_paused && !_ended) {
      _paused = true;
      _body.pause();
    }
    _bodyOver();
  }

  /// Calls [call] once, when the body has ended or is listened to no more.
  void whenBodyOver(void Function() call) {
    if (_ended || _paused) {
      call();
    } else {
      _onBodyOver = call;
    }
  }

  /// The whole body, if it is here in time and not too large. Call it once, at any moment.
  Future<Body> read() async {
    if (!_over && !_ended) {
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
      _timer?.cancel();
      _wake = null;
    }
    if (_over) {
      return const Body._(413, <int>[]);
    }
    if (!_ended) {
      _over = true; // nothing more is kept
      _bytes.clear();
      return const Body._(408, <int>[]);
    }
    return _complete
        ? Body._(null, _bytes.takeBytes())
        : const Body._(400, <int>[]);
  }

  /// The body stays listened to: [answer] lingers, and what still comes is dropped. Nothing here
  /// can throw. The work stops before the answer: the CPU may be withdrawn after it.
  void _bark() {
    if (_answered) {
      return;
    }
    try {
      onDead?.call();
    } on Object {
      // Goes on.
    }
    _timer?.cancel();
    unawaited(answer(unavailable));
  }

  /// Writes [what] whole and at once, unless there was an answer. Then stays up to [lingerTime]
  /// while the client still sends, reading and dropping: closing a socket with unread bytes resets
  /// it, and the reset can overtake the answer. It never throws.
  Future<void> answer(Answer what) async {
    if (_answered) {
      return;
    }
    _answered = true;
    _watchdog.cancel();
    _timer?.cancel();
    _bytes.clear();
    final HttpResponse response = _request.response;
    try {
      response
        ..statusCode = what.$1
        ..bufferOutput = false
        ..contentLength = what.$2.length;
      response.headers
        ..set('content-type', 'application/json; charset=utf-8')
        ..set('cache-control', 'no-store')
        ..set('pragma', 'no-cache')
        ..set('x-content-type-options', 'nosniff')
        ..set('x-build', _options.buildId);
      response.add(what.$2);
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

/// Serves until the process ends: on SIGTERM, or, once [ServerOptions.mustEnd] says so after an answer, with 70.
/// It never returns.
Future<Never> serveForEver(
  Future<Answer> Function(Exchange) handle,
  ServerOptions options,
) async {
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
    Timer(drainTime + const Duration(seconds: 1), () => exit(code));
    try {
      unawaited(server.close());
      final Stopwatch waited = Stopwatch()..start();
      while (active.isNotEmpty && waited.elapsed < drainTime) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await log('exit', <String, Object>{
        'active': active.length,
      }).timeout(const Duration(milliseconds: 200));
    } finally {
      exit(code);
    }
  }

  ProcessSignal.sigterm.watch().listen((_) => drain(0));
  server.listen(
    (HttpRequest request) {
      final Exchange x = Exchange._(
        request,
        options,
        active.remove,
      ); // first, and in this step
      active.add(x);
      void fail(Object e) {
        log('request', <String, Object>{'type': '${e.runtimeType}'});
        unawaited(x.answer(plain(500)));
      }

      runZonedGuarded(() async {
        try {
          await x.answer(await handle(x));
          if (options.mustEnd()) {
            unawaited(log('stuck'));
            unawaited(drain(70));
          }
        } on Object catch (e) {
          fail(e);
        }
      }, (Object e, _) => fail(e));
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
