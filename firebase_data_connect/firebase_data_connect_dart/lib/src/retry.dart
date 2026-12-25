import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_data_connect_dart/src/errors.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';

/// Runs the attempts of one operation: one, and at most one more after the service refused the
/// Auth token of the first.
///
/// Every attempt fetches its own tokens and has its own budget of `requestTimeout`, which covers
/// the wait for the tokens and the request. The second attempt is made only when all of these
/// hold:
///
/// 1. the first ended with the status `unauthenticated`;
/// 2. the first carried an Auth token: a call without a signed-in user is never sent twice, and
///    costs no token refresh;
/// 3. after `invalidate(TokenKind.auth)` the token source gives tokens that differ from those of
///    the first attempt. The source forces an Auth refresh at most once per
///    [TokenSource.authForcedRefreshMinInterval], so a second refusal inside that time brings the
///    same tokens back and the call ends `unauthenticated` with one request.
///
/// The App Check token is never invalidated: no refusal of the service that names App Check is
/// known. Queries and mutations follow the same rule.
///
/// A call is bound to the caller it was made for: the Auth provider of the app and its signed-in
/// user, read when the call starts. An Auth provider answers a token request for whoever is signed
/// in when its refresh ends, so the caller is read again after every token wait. When it differs,
/// the attempt is not sent and the call ends `aborted`: a call made for one user is never sent
/// with the token of another, or without a token after a sign-out. The same holds before the
/// retry, so the token of the new user is not refreshed for a refusal the old one got. A call
/// made for a user also ends `aborted` when its tokens hold no Auth token although the same user
/// is signed in after the wait: the user signed out and in again while another token (App Check)
/// was still awaited, and the provider answered in between.
///
/// A call made with no user is bound to "no user", and is not aborted: a query sent when the
/// application starts, while Auth still restores its user, must not fail. When a user signs in
/// during its token wait, the attempt goes out without an Auth token, as it was made (the App
/// Check token stays), also when the provider answered with the token of the new user. A caller
/// without a user id whose first tokens hold an Auth token is not "no user" (a service account):
/// its call aborts when the provider is replaced.
///
/// Reading the caller before and after the wait does not see a change there and back (a sign-in
/// and a sign-out, or a switch to another user and back, inside one wait). So the attempt is
/// also bound to the user its token names ([RequestTokens.authUserId], the `user_id` claim of a
/// Firebase ID token):
///
/// - A call made for a user is sent with a token that names that user. A token that names
///   another user is thrown away and the tokens are fetched again, within the same budget and at
///   most [maxTokenRounds] times in all; then the call ends `aborted`.
/// - A call made with no user is sent without an Auth token whenever the token names a user.
///
/// A token that names nobody (an OAuth 2.0 access token, the ID token of a Google service
/// account) cannot be bound this way. For such a token the announcements of the provider decide:
/// it is sent only when it was fetched in a quiet wait, one in which the provider announced
/// nothing on `onTokenChanged` and was not replaced. After a wait that was not quiet the tokens
/// are fetched again as above; when no round was quiet, a call made for a user ends `aborted` and
/// a call made with no user goes out without an Auth token. A call made with no user also never
/// carries such a token of a provider that has shown a user id to this instance before.
///
/// What is left open: a provider with users whose tokens name nobody, that changes its user
/// there and back inside one wait and announces nothing in that wait (for a call made with no
/// user: and never showed a user id to this instance). Its token is sent. A provider may show a
/// new user on `uid` before it announces it, so a quiet wait is not proof; only the user id in
/// the token is.
final class OperationRunner {
  /// A runner that takes tokens from [tokenSource] and gives each attempt [requestTimeout],
  /// measured with the monotonic clock [elapsed].
  ///
  /// [isClosed] is asked after every wait; once it answers true the call ends with
  /// [clientClosedException] and nothing more is sent. [caller] reads who is signed in now; it is
  /// asked when a call starts and after every wait, never on a closed instance.
  ///
  /// [authEvents] counts what the Auth provider of the app announced on `onTokenChanged` (and its
  /// replacements) so far; the owner listens to the current provider whenever it is asked.
  /// [hadUser] says whether a provider ever showed a user id to the owner.
  OperationRunner({
    required TokenSource tokenSource,
    required Duration requestTimeout,
    required Duration Function() elapsed,
    required bool Function() isClosed,
    required Caller Function() caller,
    required int Function() authEvents,
    required bool Function(Object provider) hadUser,
  }) : _tokenSource = tokenSource,
       _requestTimeout = requestTimeout,
       _elapsed = elapsed,
       _isClosed = isClosed,
       _caller = caller,
       _authEvents = authEvents,
       _hadUser = hadUser;

  /// How many times one attempt fetches its tokens at most, while the Auth provider keeps
  /// announcing changes during the fetch.
  static const int maxTokenRounds = 3;

  final TokenSource _tokenSource;
  final Duration _requestTimeout;
  final Duration Function() _elapsed;
  final bool Function() _isClosed;
  final Caller Function() _caller;
  final int Function() _authEvents;
  final bool Function(Object provider) _hadUser;

  /// Sends the operation [operationName] of [kind] over [transport] and gives what the last
  /// attempt returned (a response, or the failure of the transport) with what that attempt
  /// carried: whether an Auth token, and the user it names ([RequestTokens.authUserId]).
  ///
  /// Throws a [DataConnectException] when an attempt could not be sent: `client-closed`,
  /// `deadline-exceeded` when its budget ran out during the token wait, or the code of a token
  /// failure (`unauthenticated`, `unavailable`, `failed-precondition`), or `aborted` when the
  /// signed-in user or the Auth provider changed since the call started, or a call made for a
  /// user got no Auth token (a sign-in during a call made with no user is not such a change; see
  /// the class). Such a failure is not retried, and
  /// its `cause` is null.
  ///
  /// [onSend] is called for each attempt in the turn in which it is sent, after its token wait.
  Future<RunOutcome> run(
    OperationTransport transport,
    OperationKind kind,
    String operationName,
    Map<String, Object?>? variables, {
    void Function()? onSend,
  }) async {
    final _Call call = _Call(
      transport,
      kind,
      operationName,
      variables,
      _caller(),
      onSend,
    );
    final _Attempt first = await _prepare(call, first: true);
    final WireResult result = await _send(call, first);
    final RunOutcome outcome = RunOutcome._(result, first.tokens);
    if (!_isAuthRefusal(result) || !first.tokens.hasAuthToken) {
      return outcome;
    }
    // The refusal is the old caller's: it must not force a refresh of the new one's token.
    _checkCaller(call);
    _tokenSource.invalidate(TokenKind.auth);
    final _Attempt second = await _prepare(call, first: false);
    if (second.tokens.sameTokensAs(first.tokens)) {
      return outcome;
    }
    return RunOutcome._(await _send(call, second), second.tokens);
  }

  /// Starts the budget of an attempt and fetches its tokens, again while the Auth provider
  /// announced a change during the fetch (see the class).
  ///
  /// The first attempt of a call made with no user goes out without an Auth token when a user
  /// signed in during the wait; in every other case a changed caller ends the call `aborted`.
  Future<_Attempt> _prepare(_Call call, {required bool first}) async {
    if (_isClosed()) {
      throw clientClosedException();
    }
    final Duration startedAt = _elapsed();
    for (int round = 1; ; round++) {
      final Duration timeLeft = _requestTimeout - (_elapsed() - startedAt);
      if (timeLeft <= Duration.zero) {
        throw _outOfTime();
      }
      final int eventsBefore = _authEvents();
      final RequestTokens tokens = await _fetch(call, timeLeft);
      // The tokens are those of whoever was signed in when the provider answered.
      final Caller now = _caller();
      if (first && call.caller.uid == null && _differs(now, call.caller)) {
        // The first tokens were asked from the provider the call started with.
        if (!tokens.hasAuthToken) {
          // Made with no user and no token came back: it goes out as it was made.
          return _Attempt(tokens, startedAt);
        }
        if (identical(now.provider, call.caller.provider)) {
          // The provider answered for the user who signed in meanwhile.
          return _Attempt(tokens.withoutAuth(), startedAt);
        }
        // A provider that gave a token without a user id (a service account) was replaced.
      }
      _checkCaller(call);
      final bool quiet = _authEvents() == eventsBefore;
      // Null when the token does not say whose it is; then only a quiet wait speaks for it.
      final String? tokenUser = tokens.authUserId;
      if (call.caller.uid != null) {
        if (!tokens.hasAuthToken) {
          // The same user is signed in again (the check above passed), but the provider answered
          // while nobody was: a call made for a user is not sent anonymously.
          throw DataConnectException(
            DataConnectExceptionCode.aborted,
            message:
                'The user signed out while the call waited for its tokens; it was '
                'not sent without an Auth token.',
          );
        }
        if ((tokenUser != null &&
                tokenUser.isNotEmpty &&
                tokenUser == call.caller.uid) ||
            (tokenUser == null && quiet)) {
          return _Attempt(tokens, startedAt);
        }
        // The same user is signed in, but the token names another user who was signed in between,
        // or it names nobody and the provider announced a change during the wait.
        if (round == maxTokenRounds) {
          throw DataConnectException(
            DataConnectExceptionCode.aborted,
            message:
                'The Auth provider gave no token that is known to be the '
                "signed-in user's while the call waited for its tokens; it was "
                'not sent.',
          );
        }
        continue;
      }
      // Made with no user, and nobody is signed in now.
      if (!tokens.hasAuthToken) {
        return _Attempt(tokens, startedAt);
      }
      if (tokenUser != null || _hadUser(call.caller.provider)) {
        // The token of a user who signed in and out again during the wait: it names one, or its
        // provider has users and gives a token only for one. The call goes out as it was made.
        return _Attempt(tokens.withoutAuth(), startedAt);
      }
      if (quiet) {
        // A token that names nobody, from a provider that never showed a user: a service account.
        return _Attempt(tokens, startedAt);
      }
      if (round == maxTokenRounds) {
        return _Attempt(tokens.withoutAuth(), startedAt);
      }
    }
  }

  /// The tokens of one round, or the failure of the token source as the exception of the call.
  Future<RequestTokens> _fetch(_Call call, Duration timeLeft) async {
    final RequestTokens tokens;
    try {
      tokens = await _tokenSource.tokensFor(
        call.transport.tokenUrl(call.kind),
        timeLeft: timeLeft,
      );
    } on TokenFetchException catch (failure) {
      if (_isClosed()) {
        throw clientClosedException();
      }
      throw exceptionOfTokenFailure(failure);
    } on TimeoutException {
      if (_isClosed()) {
        throw clientClosedException();
      }
      throw _outOfTime();
    } on StateError {
      // The token source reports a deleted app this way; the instance of a deleted app is closed.
      if (_isClosed()) {
        throw clientClosedException();
      }
      rethrow;
    }
    if (_isClosed()) {
      throw clientClosedException();
    }
    return tokens;
  }

  static bool _differs(Caller a, Caller b) =>
      !identical(a.provider, b.provider) || a.uid != b.uid;

  /// Throws `aborted` when the caller is no longer the one [call] was made for.
  void _checkCaller(_Call call) {
    if (_differs(_caller(), call.caller)) {
      throw DataConnectException(
        DataConnectExceptionCode.aborted,
        message:
            'The signed-in user changed during the call; it was not sent for '
            'the new user.',
      );
    }
  }

  /// Sends [attempt] within what its token wait left of the budget.
  Future<WireResult> _send(_Call call, _Attempt attempt) async {
    final Duration timeLeft =
        _requestTimeout - (_elapsed() - attempt.startedAt);
    if (timeLeft <= Duration.zero) {
      throw _outOfTime();
    }
    call.onSend?.call();
    final WireResult result = await call.transport.execute(
      call.kind,
      call.operationName,
      call.variables,
      attempt.tokens,
      timeout: timeLeft,
    );
    if (_isClosed()) {
      throw clientClosedException();
    }
    return result;
  }
}

/// What [OperationRunner.run] returns: the result of the attempt that was sent last, and what
/// that attempt carried.
///
/// The cache reads the second part: a response is stored for a caller without a user only when
/// its attempt carried no Auth token, and for a user only when it carried a token that does not
/// name another user.
final class RunOutcome {
  RunOutcome._(this.result, RequestTokens tokens)
    : sentWithAuth = tokens.hasAuthToken,
      authUserId = tokens.authUserId;

  /// The response, or the failure of the transport.
  final WireResult result;

  /// Whether the attempt carried an Auth token.
  final bool sentWithAuth;

  /// [RequestTokens.authUserId] of the attempt: the user its Auth token names, or null when it
  /// carried none or the token names nobody.
  final String? authUserId;
}

/// Who a call is made for: the Auth provider of the app (the app itself when it has none) and the
/// id of its signed-in user, null without one.
typedef Caller = ({Object provider, String? uid});

/// What every attempt of one call sends, and the caller it is sent for.
final class _Call {
  const _Call(
    this.transport,
    this.kind,
    this.operationName,
    this.variables,
    this.caller,
    this.onSend,
  );

  final OperationTransport transport;
  final OperationKind kind;
  final String operationName;
  final Map<String, Object?>? variables;

  /// The caller when the call started.
  final Caller caller;

  final void Function()? onSend;
}

/// An attempt that has its tokens and was not sent yet.
final class _Attempt {
  const _Attempt(this.tokens, this.startedAt);

  final RequestTokens tokens;

  /// The clock reading at which the budget of the attempt started.
  final Duration startedAt;
}

bool _isAuthRefusal(WireResult result) {
  return result is WireFailure &&
      !result.invalidResponse &&
      result.status == RpcStatus.unauthenticated;
}

DataConnectException _outOfTime() {
  return DataConnectException(
    DataConnectExceptionCode.deadlineExceeded,
    message: 'The call ran out of time while waiting for a token.',
  );
}
