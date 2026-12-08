import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/clocks.dart';
import 'package:firebase_app_check_dart/src/exception.dart';
import 'package:firebase_app_check_dart/src/exchange_client.dart';
import 'package:firebase_app_check_dart/src/gate.dart';
import 'package:firebase_app_check_dart/src/logger.dart';
import 'package:firebase_app_check_dart/src/provider.dart';
import 'package:firebase_app_check_dart/src/token_store.dart';
import 'package:firebase_app_check_dart/src/ttl.dart';
import 'package:meta/meta.dart';
import 'package:secure_flow/secure_flow.dart'
    show
        RecaptchaFailure,
        RecaptchaFailureReason,
        RecaptchaPresenter,
        RecaptchaRequest;

/// The largest reCAPTCHA token that is sent to the exchange, in UTF-8 bytes. `grecaptcha` is a
/// page global: without a bound, whatever replaced it would choose the size of the request body
/// and of the redaction pattern.
@internal
const int recaptchaTokenCap = 16384;

/// The least time the exchange of a reCAPTCHA provider is started with. With less left of the
/// provider deadline nothing is sent: reCAPTCHA would spend an assessment on an exchange that
/// cannot finish.
@internal
const Duration recaptchaExchangeFloor = Duration(seconds: 1);

/// How long the calls that arrive during the first load of the stored record wait for it.
@internal
const Duration loadLimit = Duration(milliseconds: 500);

/// The forced floor: a forced call gets the cached token while it is younger than this.
const Duration _forcedFloor = Duration(seconds: 30);

/// The ids of the two "requests are paused" lines, one per gate.
const String _sessionPause = 'session';
const String _limitedUsePause = 'limited-use';

/// The rules for the [answer] of a custom provider's callback; returns the token it becomes.
///
/// The issue time is now on [clocks], the moment the callback returned; the JWT is not parsed,
/// because this package cannot verify it. An expiry later than 7 days from now counts as 7 days.
/// [replacing] is the cached token's text for the answer to a forced session request, and null
/// otherwise: that token was rejected, so the same string again is not a refresh.
///
/// Throws `provider-error` when the token is not 1 to 8192 characters in U+0021 to U+007E, when
/// it expires less than 60 s from now, or when it is [replacing].
@internal
SessionToken checkCustomResult(
  AppCheckToken answer,
  Clocks clocks, {
  String? replacing,
}) {
  // Whole milliseconds, as the stored record keeps them: a token and its record then order the
  // same way.
  final DateTime issuedWall = DateTime.fromMillisecondsSinceEpoch(
    clocks.wallNow().millisecondsSinceEpoch,
    isUtc: true,
  );
  final Duration issuedMono = clocks.monoNow();
  if (!isTokenText(answer.token)) {
    throw providerError(ProviderProblem.invalidToken);
  }
  final Duration life = Duration(
    milliseconds: answer.expireTime.difference(issuedWall).inMilliseconds,
  );
  if (life < minTokenLifetime) {
    throw providerError(ProviderProblem.expiresTooSoon);
  }
  if (answer.token == replacing) {
    throw providerError(ProviderProblem.sameToken);
  }
  return SessionToken(
    token: answer.token,
    issuedWall: issuedWall,
    issuedMono: issuedMono,
    ttl: life > maxTokenLifetime ? maxTokenLifetime : life,
  );
}

/// How a request for the session token ended: a [token], a [token] together with a [failure], or
/// a [failure].
///
/// With both set, the exchange failed and the cached token has not expired. The token may still
/// be usable (a forced call that could not replace it) or be in its last minutes. The seam object
/// checks `isUsable` to decide whether the error goes with the token; the public `getToken`
/// decides by whether the call was forced.
@internal
final class Outcome {
  /// The session token, with nothing to report.
  const Outcome.token(SessionToken this.token) : failure = null;

  /// The exchange failed with [failure]; [token] is the cached token when it has not expired.
  const Outcome.failed(FirebaseAppCheckException this.failure, {this.token});

  /// The session token to hand out, if there is one.
  final SessionToken? token;

  /// Why no new token could be had, if an exchange failed or was refused.
  final FirebaseAppCheckException? failure;
}

/// One session exchange in flight.
final class _Flight {
  _Flight(this.future, {required this.forced});

  final Future<SessionToken> future;

  /// True when the call that started the exchange was forced.
  final bool forced;
}

/// Owns the cached session token of one instance, the one session exchange in flight, the two
/// gates and the first load of the stored record. It runs the provider.
///
/// Three controls bound how often it exchanges: a cached token is handed out while it is usable;
/// a forced call gets the cached token while it is usable and younger than 30 s; and after a
/// failure a gate refuses exchanges for a while.
///
/// Closing is a method, [close], not a future given to the constructor: the owner calls it, and
/// it takes effect before it returns. Every pending wait registers what ends it and removes that
/// when it is over, so a long-lived instance keeps nothing per call. Only the exchange client
/// takes the close signal as a future, to abort its request.
@internal
final class TokenManager {
  /// A manager for [provider]. [exchangeClient] is needed with a debug or a reCAPTCHA provider,
  /// [recaptchaPresenter] with a reCAPTCHA provider only, and [tokenStore] only when the token
  /// is persisted. [random] returns a number in [0, 1) and is
  /// the jitter of the gates. [appName] is used in log lines only.
  TokenManager({
    required AppCheckProvider provider,
    required ExchangeClient? exchangeClient,
    RecaptchaPresenter? recaptchaPresenter,
    required TokenStore? tokenStore,
    required Clocks clocks,
    required double Function() random,
    required AppCheckLogger? logger,
    required String appName,
  }) : _provider = provider,
       _exchangeClient = exchangeClient,
       _recaptchaPresenter = recaptchaPresenter,
       _tokenStore = tokenStore,
       _clocks = clocks,
       _logger = logger,
       _appName = appName,
       _sessionGate = ExchangeGate(clocks: clocks, random: random),
       _limitedUseGate = ExchangeGate(clocks: clocks, random: random),
       _paused = logOnceAt(logger, AppCheckLogLevel.warning);

  final AppCheckProvider _provider;
  final ExchangeClient? _exchangeClient;
  final RecaptchaPresenter? _recaptchaPresenter;
  final TokenStore? _tokenStore;
  final Clocks _clocks;
  final AppCheckLogger? _logger;
  final String _appName;
  final ExchangeGate _sessionGate;
  final ExchangeGate _limitedUseGate;
  final LogOnce _paused;

  final StreamController<TokenEvent> _events =
      StreamController<TokenEvent>.broadcast();

  /// What ends each pending wait when [close] runs.
  final Set<void Function()> _closers = <void Function()>{};

  SessionToken? _current;

  /// The limited-use tokens a custom callback was last given credit for, newest last: at most
  /// [_limitedUseMemory], and none that expired. A session answer may not be one of them (see
  /// [_onCustomAnswer]).
  final List<SessionToken> _handedOutLimitedUse = <SessionToken>[];

  /// How many limited-use tokens are remembered. A callback that ignores `limitedUse` returns
  /// the one token it caches, so a few are enough; the bound keeps a long-lived instance small.
  static const int _limitedUseMemory = 16;
  _Flight? _flight;
  Completer<void>? _loadWait;
  Timer? _loadTimer;
  StreamSubscription<void>? _storeChanges;
  bool _closed = false;

  /// The cached session token, usable or not, or null when there is none.
  SessionToken? get current => _current;

  /// One event each time the cached token is replaced, also by the same string. Broadcast, no
  /// replay; done after [close].
  Stream<TokenEvent> get events => _events.stream;

  /// The time left in the session gate's window; zero while the gate is open.
  Duration get sessionGateRemaining => _sessionGate.remaining;

  /// Gets the session token, exchanging when the cached one will not do.
  ///
  /// Not forced, a usable cached token is the answer. Forced, the cached token is the answer only
  /// inside the forced floor. Otherwise the call joins the exchange in flight or starts one, and
  /// after a failure falls back to the cached token while it has not expired.
  ///
  /// Every failure is in the [Outcome].
  Future<Outcome> obtain({required bool forceRefresh}) async {
    if (_closed) {
      return Outcome.failed(appCheckClosed());
    }
    await _firstLoad();
    if (_closed) {
      return Outcome.failed(appCheckClosed());
    }
    final SessionToken? cached = _current;
    if (cached != null && _answersWithoutExchange(cached, forceRefresh)) {
      return Outcome.token(cached);
    }
    try {
      final SessionToken token = await _exchanged(
        forced: forceRefresh,
        rejected: cached?.token,
      );
      // A close that ran while this call waited wins over the token the exchange brought.
      return _closed ? Outcome.failed(appCheckClosed()) : Outcome.token(token);
    } on FirebaseAppCheckException catch (failure) {
      return _afterFailure(failure);
    }
  }

  /// The refresher's entry: waits for the exchange in flight, or runs one without force while
  /// the session gate is open. Never throws: a failure is in the gate and in the log.
  Future<void> refresh() async {
    if (_closed) {
      return;
    }
    try {
      final _Flight? flight = _flight;
      if (flight != null) {
        await flight.future;
      } else if (!_sessionGate.isClosed) {
        await _startSession(forced: false);
      }
    } on FirebaseAppCheckException {
      // The exchange that failed told the gate and wrote the log line.
    } on StateError {
      // A missing option of the app: every public call reports it.
    }
  }

  /// A new limited-use token: one exchange per call, never shared, cached, stored or announced.
  /// Its outcome goes to the limited-use gate only.
  ///
  /// Throws a [FirebaseAppCheckException], or the [StateError] of [obtain].
  Future<SessionToken> limitedUse() async {
    if (_closed) {
      throw appCheckClosed();
    }
    if (_limitedUseGate.isClosed) {
      throw _refusal(_limitedUseGate, _limitedUsePause);
    }
    final int generation = _limitedUseGate.begin();
    final SessionToken token;
    try {
      token = await _mint(limitedUse: true, forceRefresh: false);
    } on FirebaseAppCheckException catch (error) {
      if (_closed) {
        throw appCheckClosed();
      }
      throw _counted(_limitedUseGate, _limitedUsePause, generation, error);
    }
    if (_closed) {
      throw appCheckClosed();
    }
    _limitedUseGate.succeeded(generation);
    return token;
  }

  /// Reads the stored record and adopts it when it was issued later than the cached token (on the
  /// wall clock), or when there is no cached token. True when the cached token was replaced. The
  /// adopted token is announced only when it is usable.
  Future<bool> adoptFromStore() async {
    final TokenStore? store = _tokenStore;
    if (store == null || _closed) {
      return false;
    }
    final SessionToken? stored = await store.readIfIssuedAfter(_current);
    if (stored == null || _closed || !_isIssuedAfterCurrent(stored)) {
      return false;
    }
    _replace(stored, TokenOrigin.adopt, announce: stored.isUsable(_clocks));
    return true;
  }

  /// Answers every pending wait with `app-check-closed`, stops listening to the store and ends
  /// [events]. The result of an exchange or a callback still running is dropped: it sets no
  /// token, feeds no gate and writes no log line. Idempotent.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _loadTimer?.cancel();
    final Completer<void>? loadWait = _loadWait;
    if (loadWait != null && !loadWait.isCompleted) {
      loadWait.complete();
    }
    for (final void Function() closer in _closers.toList()) {
      closer();
    }
    _closers.clear();
    unawaited(_storeChanges?.cancel());
    _tokenStore?.close();
    unawaited(_events.close());
  }

  /// True when [cached] is the answer without an exchange: usable for a call that is not forced;
  /// usable and inside the forced floor for one that is. A token that is not usable is never the
  /// answer by itself: a result without an error is always a usable token.
  bool _answersWithoutExchange(SessionToken cached, bool forced) {
    if (!cached.isUsable(_clocks)) {
      return false;
    }
    return !forced || _clocks.monoNow() - cached.issuedMono < _forcedFloor;
  }

  /// The token of the exchange in flight, or of a new one when none is in flight and the session
  /// gate is open. Throws the failure otherwise.
  ///
  /// A forced call does not take the token of an exchange that was started without force when it
  /// is the [rejected] string again (a custom callback that was not told `forceRefresh` may
  /// return it): it then runs, or joins, a forced exchange.
  Future<SessionToken> _exchanged({
    required bool forced,
    required String? rejected,
  }) async {
    _Flight? flight = _flight;
    while (flight != null) {
      final SessionToken token = await flight.future;
      if (!forced || flight.forced || token.token != rejected) {
        return token;
      }
      flight = _flight;
    }
    if (_closed) {
      throw appCheckClosed();
    }
    if (_sessionGate.isClosed) {
      throw _refusal(_sessionGate, _sessionPause);
    }
    return _startSession(forced: forced);
  }

  /// After [failure]: the cached token goes with it while it has not expired.
  Outcome _afterFailure(FirebaseAppCheckException failure) {
    if (_closed) {
      return Outcome.failed(appCheckClosed());
    }
    final SessionToken? cached = _current;
    final bool unexpired = cached != null && cached.isUnexpired(_clocks);
    return Outcome.failed(failure, token: unexpired ? cached : null);
  }

  Future<SessionToken> _startSession({required bool forced}) {
    final Future<SessionToken> future = _runSession(forced: forced);
    _flight = _Flight(future, forced: forced);
    return future;
  }

  /// One session exchange: on success the token is cached, stored and announced; on failure the
  /// gate is told and the "request failed" warning is logged.
  Future<SessionToken> _runSession({required bool forced}) async {
    final int generation = _sessionGate.begin();
    try {
      final SessionToken token = await _mint(
        limitedUse: false,
        forceRefresh: forced,
      );
      if (_closed) {
        throw appCheckClosed();
      }
      _sessionGate.succeeded(generation);
      _keep(token);
      return token;
    } on FirebaseAppCheckException catch (error) {
      if (_closed) {
        throw appCheckClosed();
      }
      final FirebaseAppCheckException failure = _counted(
        _sessionGate,
        _sessionPause,
        generation,
        error,
      );
      safeLog(
        _logger,
        AppCheckLogLevel.warning,
        requestFailedText(_appName, failure, _sessionGate.remaining),
      );
      throw failure;
    } finally {
      _flight = null;
    }
  }

  /// A token of this instance's own provider becomes the cached one.
  void _keep(SessionToken token) {
    _replace(token, TokenOrigin.exchange, announce: true);
    _tokenStore?.save(token);
  }

  void _replace(
    SessionToken token,
    TokenOrigin origin, {
    required bool announce,
  }) {
    if (_closed) {
      return;
    }
    _current = token;
    _events.add(TokenEvent(token, origin, announce: announce));
  }

  bool _isIssuedAfterCurrent(SessionToken token) {
    final SessionToken? cached = _current;
    return cached == null || token.issuedWall.isAfter(cached.issuedWall);
  }

  /// The `throttled` failure of a call that [gate] refused; the first one of each window logs
  /// the "requests are paused" warning.
  FirebaseAppCheckException _refusal(ExchangeGate gate, String id) {
    _paused(id, requestsPausedText(_appName, gate.remaining));
    return throttled(retryAfter: gate.retryAfter, httpStatus: gate.httpStatus);
  }

  /// Tells [gate] that the exchange which noted [generation] failed with [error], and returns
  /// [error] with the end of the gate's window as its `retryAfter`.
  FirebaseAppCheckException _counted(
    ExchangeGate gate,
    String id,
    int generation,
    FirebaseAppCheckException error,
  ) {
    final Duration? wait = gate.failed(
      generation,
      refused: isRefusal(error),
      httpStatus: error.httpStatus,
    );
    if (wait != null) {
      // A new window: its first refused call is logged again.
      _paused.reset(id);
    }
    final DateTime? retryAfter = gate.retryAfter;
    return retryAfter == null ? error : withRetryAfter(error, retryAfter);
  }

  /// Runs the provider once. Completes with `app-check-closed` when [close] runs first.
  Future<SessionToken> _mint({
    required bool limitedUse,
    required bool forceRefresh,
  }) async {
    if (_closed) {
      // Nothing is started after the close: no request, and no callback that would run on.
      throw appCheckClosed();
    }
    final AppCheckProvider provider = _provider;
    switch (provider) {
      case DebugAppCheckProvider():
        final ExchangeClient? client = _exchangeClient;
        if (client == null) {
          throw StateError('A debug provider needs an exchange client.');
        }
        return _untilClosed(
          client.exchange(
            kind: ExchangeKind.debug,
            credential: debugTokenOf(provider),
            limitedUse: limitedUse,
          ),
        );
      case RecaptchaEnterpriseAppCheckProvider():
        return _mintWithRecaptcha(
          recaptchaRequestOf(provider),
          ExchangeKind.recaptchaEnterprise,
          limitedUse: limitedUse,
        );
      case CustomAppCheckProvider():
        return _callCustom(
          provider,
          limitedUse: limitedUse,
          forceRefresh: forceRefresh,
        );
    }
  }

  /// Runs the reCAPTCHA check of [request] and trades its token in an exchange of [kind], both
  /// under the one 7 s provider deadline.
  ///
  /// - The presenter is called directly, once per mint: checks are independent, so a session mint
  ///   and limited-use mints that overlap each get their own reCAPTCHA token.
  /// - The wait for the presenter ends at the deadline with `recaptcha-error`. The deadline is
  ///   not given to the presenter: a script load that outlives this mint keeps running under the
  ///   loader's own bound and serves the next mint.
  /// - Everything the presenter throws becomes `recaptcha-error`, and nothing of it is kept as a
  ///   cause. No path here ends in an exchange without a token of the presenter.
  /// - The token must be a non-empty [String] of at most [recaptchaTokenCap] bytes.
  /// - A token that arrives after the deadline, or after [close], is dropped: not exchanged and
  ///   not cached.
  /// - The exchange gets the time that is left; with less than [recaptchaExchangeFloor] left,
  ///   nothing is sent.
  Future<SessionToken> _mintWithRecaptcha(
    RecaptchaRequest request,
    ExchangeKind kind, {
    required bool limitedUse,
  }) {
    final ExchangeClient? client = _exchangeClient;
    final RecaptchaPresenter? presenter = _recaptchaPresenter;
    if (client == null || presenter == null) {
      throw StateError(
        'A reCAPTCHA provider needs an exchange client and a presenter.',
      );
    }
    final Duration started = _clocks.monoNow();
    final Completer<SessionToken> done = Completer<SessionToken>();
    void fail(RecaptchaProblem problem) {
      if (!done.isCompleted) {
        // A stack trace of this package: the one of a failure of the page is not passed on.
        done.completeError(recaptchaError(problem), StackTrace.current);
      }
    }

    final Timer deadline = Timer(
      providerDeadline,
      () => fail(RecaptchaProblem.timeout),
    );
    // Typed Object?: on dart2js a page-defined grecaptcha can resolve with a value that is not a
    // string, and the static type of the presenter's future does not stop it.
    final Future<Object?> pending = Future<Object?>.sync(
      () => presenter.recaptcha(request),
    );
    unawaited(
      pending.then<void>(
        (Object? token) {
          if (done.isCompleted || _closed) {
            // Late: this mint was given up (deadline) or the instance closed.
            return;
          }
          deadline.cancel();
          if (token is! String ||
              token.isEmpty ||
              token.length > recaptchaTokenCap ||
              utf8.encode(token).length > recaptchaTokenCap) {
            fail(RecaptchaProblem.noToken);
            return;
          }
          final Duration left =
              providerDeadline - (_clocks.monoNow() - started);
          if (left < recaptchaExchangeFloor) {
            fail(RecaptchaProblem.timeout);
            return;
          }
          unawaited(
            client
                .exchange(
                  kind: kind,
                  credential: token,
                  limitedUse: limitedUse,
                  deadline: left,
                )
                .then<void>(
                  (SessionToken minted) {
                    if (!done.isCompleted) {
                      done.complete(minted);
                    }
                  },
                  onError: (Object error, StackTrace stack) {
                    if (!done.isCompleted) {
                      done.completeError(error, stack);
                    }
                  },
                ),
          );
        },
        onError: (Object error, StackTrace _) {
          if (done.isCompleted) {
            return;
          }
          deadline.cancel();
          fail(_recaptchaProblemOf(error));
        },
      ),
    );
    return _untilClosed(done.future, timer: deadline);
  }

  /// The problem a throw of the reCAPTCHA presenter stands for: a [RecaptchaFailure] by its
  /// reason, anything else (an [Error], a JavaScript exception, a type error) as
  /// [RecaptchaProblem.widget].
  static RecaptchaProblem _recaptchaProblemOf(Object error) {
    if (error is! RecaptchaFailure) {
      return RecaptchaProblem.widget;
    }
    return switch (error.reason) {
      RecaptchaFailureReason.scriptLoad => RecaptchaProblem.scriptLoad,
      RecaptchaFailureReason.loadTimeout => RecaptchaProblem.loadTimeout,
      RecaptchaFailureReason.noToken => RecaptchaProblem.noToken,
      RecaptchaFailureReason.widget ||
      RecaptchaFailureReason.superseded => RecaptchaProblem.widget,
    };
  }

  /// Calls the custom callback under the 7 s deadline.
  ///
  /// The callback cannot be cancelled. Its answer after the deadline is kept when it is for the
  /// session and passes the rules: it becomes the cached token and the session gate is reset as
  /// after a success. A late limited-use answer is dropped: nobody waits for it and it may not be
  /// cached. What the callback throws is kept as the `cause` and never put into a message.
  Future<SessionToken> _callCustom(
    CustomAppCheckProvider provider, {
    required bool limitedUse,
    required bool forceRefresh,
  }) {
    final Completer<SessionToken> done = Completer<SessionToken>();
    // The token this call is asked to replace: the one cached now, not the one cached when the
    // callback answers.
    final String? replacing = forceRefresh && !limitedUse
        ? _current?.token
        : null;
    // The session token cached now: a limited-use answer may not be that string (see
    // [_onCustomAnswer]).
    final String? session = limitedUse ? _current?.token : null;
    final Timer deadline = Timer(providerDeadline, () {
      if (!done.isCompleted) {
        done.completeError(providerTimeout(), StackTrace.current);
      }
    });
    final Future<AppCheckToken> pending = Future<AppCheckToken>.sync(
      () => customCallbackOf(provider)(
        AppCheckTokenRequest(
          limitedUse: limitedUse,
          forceRefresh: forceRefresh,
        ),
      ),
    );
    unawaited(
      pending.then<void>(
        (AppCheckToken answer) {
          deadline.cancel();
          _onCustomAnswer(
            answer,
            done,
            limitedUse: limitedUse,
            replacing: replacing,
            session: session,
          );
        },
        onError: (Object error, StackTrace stack) {
          deadline.cancel();
          if (!done.isCompleted) {
            done.completeError(
              providerError(ProviderProblem.threw, cause: error),
              stack,
            );
          }
        },
      ),
    );
    return _untilClosed(done.future, timer: deadline);
  }

  /// The callback returned [answer]: in time, it settles [done]; late, a session answer that
  /// passes the rules is kept and one that fails a rule is dropped.
  ///
  /// A limited-use answer that is the session token is refused with `provider-error`: a callback
  /// that ignores `limitedUse` would otherwise hand the cached session token to a backend that
  /// consumes it, and every later request of the session would be rejected. It is compared with
  /// the token cached when the call began ([session]) and with the one cached now.
  ///
  /// The other direction is refused in the same way: a session answer that is a limited-use
  /// token this instance handed out and that has not expired. The backend that got it may have
  /// consumed it already, so as the session token it would be rejected from the first request
  /// on. In time or late, such an answer is never cached.
  void _onCustomAnswer(
    AppCheckToken answer,
    Completer<SessionToken> done, {
    required bool limitedUse,
    required String? replacing,
    required String? session,
  }) {
    if (_closed) {
      return;
    }
    final bool late = done.isCompleted;
    try {
      final SessionToken token = checkCustomResult(
        answer,
        _clocks,
        replacing: replacing,
      );
      if (limitedUse &&
          (token.token == session || token.token == _current?.token)) {
        throw providerError(ProviderProblem.sessionTokenForLimitedUse);
      }
      if (!limitedUse && _wasHandedOutForLimitedUse(token.token)) {
        throw providerError(ProviderProblem.limitedUseTokenForSession);
      }
      if (!late) {
        if (limitedUse) {
          _rememberLimitedUse(token);
        }
        done.complete(token);
      } else if (!limitedUse) {
        _sessionGate.succeeded(_sessionGate.begin());
        _keep(token);
      }
    } on FirebaseAppCheckException catch (error, stack) {
      if (!late) {
        done.completeError(error, stack);
      }
    } on Object catch (error, stack) {
      // Nothing above is expected to throw anything else; if it does, the call must still end.
      if (!late) {
        done.completeError(
          providerError(ProviderProblem.threw, cause: error),
          stack,
        );
      }
    }
  }

  /// Whether [token] is a limited-use token of [_handedOutLimitedUse] that has not expired.
  bool _wasHandedOutForLimitedUse(String token) {
    _handedOutLimitedUse.removeWhere(
      (SessionToken given) => !given.isUnexpired(_clocks),
    );
    return _handedOutLimitedUse.any(
      (SessionToken given) => given.token == token,
    );
  }

  void _rememberLimitedUse(SessionToken token) {
    _handedOutLimitedUse
      ..removeWhere(
        (SessionToken given) =>
            given.token == token.token || !given.isUnexpired(_clocks),
      )
      ..add(token);
    if (_handedOutLimitedUse.length > _limitedUseMemory) {
      _handedOutLimitedUse.removeAt(0);
    }
  }

  /// Completes like [work], or with `app-check-closed` when [close] runs first; [timer] is
  /// cancelled then. A result of [work] that arrives after the close is dropped.
  ///
  /// A [close] that ran before this call (a custom callback that closed its own instance before
  /// it returned) gives `app-check-closed` at once: no closer would ever answer this wait.
  Future<T> _untilClosed<T>(Future<T> work, {Timer? timer}) {
    if (_closed) {
      timer?.cancel();
      work.ignore();
      return Future<T>.error(appCheckClosed(), StackTrace.current);
    }
    final Completer<T> done = Completer<T>();
    void closer() {
      timer?.cancel();
      if (!done.isCompleted) {
        done.completeError(appCheckClosed(), StackTrace.current);
      }
    }

    _closers.add(closer);
    unawaited(
      work.then<void>(
        (T value) {
          _closers.remove(closer);
          if (!done.isCompleted) {
            done.complete(value);
          }
        },
        onError: (Object error, StackTrace stack) {
          _closers.remove(closer);
          if (!done.isCompleted) {
            done.completeError(error, stack);
          }
        },
      ),
    );
    return done.future;
  }

  /// The first load of the stored record: started by the first call, awaited by that call and by
  /// every call that arrives before it settles, for at most 500 ms from its start.
  Future<void> _firstLoad() {
    final TokenStore? store = _tokenStore;
    if (store == null) {
      return Future<void>.value();
    }
    return (_loadWait ??= _startLoad(store)).future;
  }

  Completer<void> _startLoad(TokenStore store) {
    final Completer<void> wait = Completer<void>();
    void settle() {
      if (!wait.isCompleted) {
        wait.complete();
      }
    }

    _storeChanges = store.changed.listen((_) => unawaited(adoptFromStore()));
    _loadTimer = Timer(loadLimit, settle);
    unawaited(
      store.load().then<void>((SessionToken? token) {
        _loadTimer?.cancel();
        if (token != null && !_closed) {
          _applyLoaded(token, slow: wait.isCompleted);
        }
        settle();
      }),
    );
    return wait;
  }

  /// A record that arrived within the 500 ms becomes the cached token. A [slow] load counted as
  /// "nothing stored" for the calls that waited, so its record is adopted only when it was issued
  /// later than what is cached by now. Either way it is announced only when it is usable: one in
  /// its last minutes is about to be replaced.
  void _applyLoaded(SessionToken token, {required bool slow}) {
    if (_current == null && !slow) {
      _replace(token, TokenOrigin.load, announce: token.isUsable(_clocks));
    } else if (_isIssuedAfterCurrent(token)) {
      _replace(token, TokenOrigin.adopt, announce: token.isUsable(_clocks));
    }
  }
}
