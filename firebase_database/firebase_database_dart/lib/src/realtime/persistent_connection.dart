/// The connection that survives disconnects (owner P): requests, the listen table, puts, gets,
/// the onDisconnect queue, replay after reconnect, `.info` callbacks and interrupt/resume
/// (`rtdb_protocol.md` 4, 5 and 8). The implementation of the core's [ServerActions] seam.
library;

import 'dart:async';

import 'package:firebase_database_dart/src/core/connection/listen_hash_provider.dart';
import 'package:firebase_database_dart/src/core/connection/listen_spec.dart';
import 'package:firebase_database_dart/src/core/connection/server_actions.dart';
import 'package:firebase_database_dart/src/core/database_error.dart';
import 'package:firebase_database_dart/src/core/util/logger.dart';
import 'package:firebase_database_dart/src/realtime/auth_session.dart';
import 'package:firebase_database_dart/src/realtime/connection.dart';
import 'package:firebase_database_dart/src/realtime/connection_timings.dart';
import 'package:firebase_database_dart/src/realtime/realtime_error.dart';
import 'package:firebase_database_dart/src/realtime/realtime_target.dart';
import 'package:firebase_database_dart/src/realtime/reconnect_backoff.dart';
import 'package:firebase_database_dart/src/realtime/replay.dart';
import 'package:firebase_database_dart/src/realtime/request_table.dart';
import 'package:firebase_database_dart/src/realtime/server_message.dart';

/// Creates the [RealtimeConnection] of the next attempt for [delegate] (test plan section 5).
/// Production passes a closure over `RealtimeConnection` and the platform connector; tests pass
/// the fake connector. The persistent connection sets `RealtimeConnection.onInboundFrame` on
/// what it returns (the input of the link-silence timer, review H1).
typedef RealtimeConnectionFactory =
    RealtimeConnection Function(
      RealtimeDelegate delegate, {
      String? lastSessionId,
      String? appId,
      String? appCheckToken,
    });

/// The WebSocket implementation of [ServerActions] (test plan section 5, P gives the Repo half).
///
/// Follows the reconnect contract of [ServerActions]: after each hello it replays auth, App Check,
/// listens (hash recomputed through their [ListenHashProvider]), unacknowledged puts and merges,
/// onDisconnect requests queued offline and outstanding gets (8.4), then calls
/// [ServerActionsDelegate.onConnect] if that connection is still the live one. On a drop, sent
/// transaction puts complete with [statusDisconnect] (8.5) and so do sent onDisconnect requests
/// that were not answered (review H3); neither is replayed.
///
/// Paths cross the seam as `/a/b` both ways (`wirePathFromServer`, `rtdb_seam_changes.md` A.3);
/// merge maps keep the server's keys. A `c` push cancels every listen at its path with
/// `permission_denied` (lead's decision). Every delegate call and every [RequestResultCallback]
/// takes one microtask hop in socket arrival order (addendum 5). Before each attempt the tokens
/// are fetched (bounded by `ConnectionTimings.connectTimeout`); a token change during the fetch
/// wins over the fetched value (review H2). An auth change event is a signal: the token is fetched
/// again, never taken from the event (shim review H1). Tokens are handed over only where
/// [RealtimeTarget.mayReceiveTokens] allows (review M1, threat model T3). A message the decoder
/// marks as a protocol error closes the connection, and the next attempt waits for the backoff at
/// its cap (threat model T11, decisions section 6).
///
/// Timeouts (review H1, the lead's replaced rule): the request table measures link silence. When
/// the link has been silent for `ConnectionTimings.requestTimeout` with requests waiting, the
/// connection is closed and the replay follows. Writes, listens and onDisconnect requests are
/// never failed by a timeout; a get fails with [statusNetworkError] once
/// `ConnectionTimings.maxRequestTimeouts` (2) connections ended in such a silence while it waited.
final class PersistentConnection implements ServerActions {
  /// Creates the connection; nothing happens before [initialize].
  ///
  /// [now] and [random] replace the clock and the random source (test plan 2.4); [appId] goes to
  /// every connection (2.3); [logger] gets every log line, never a token (threat model T7, A.10);
  /// null drops them (the core's `ServerActionsFactory` passes a nullable logger).
  PersistentConnection({
    required RealtimeTarget target,
    required RealtimeConnectionFactory connectionFactory,
    required ReconnectBackoff backoff,
    required RealtimeTokenSource tokens,
    required ServerActionsDelegate delegate,
    ConnectionTimings timings = const ConnectionTimings(),
    String? appId,
    DatabaseLogger? logger,
    required DateTime Function() now,
    required double Function() random,
    Stream<void>? connectivityHints,
  }) : _target = target,
       _connectionFactory = connectionFactory,
       _backoff = backoff,
       _tokens = tokens,
       _delegate = delegate,
       _timings = timings,
       _appId = appId,
       _logger = logger,
       _now = now,
       _connectivityHints = connectivityHints,
       _authRetryBackoff = ReconnectBackoff(
         min: timings.reconnectMin,
         max: timings.reconnectMax,
         multiplier: timings.reconnectMultiplier,
         resetAfter: timings.reconnectResetAfter,
         now: now,
         random: random,
       ) {
    _requests = RequestTable(
      timeout: timings.requestTimeout,
      onSilence: _onLinkSilent,
    );
    _session = AuthSession(
      _sendSessionRequest,
      tokens,
      invalidTokenThreshold: timings.invalidTokenThreshold,
      protocol: RealtimeProtocol(
        isUsingEmulator: target.repoInfo.isUsingEmulator,
      ),
      onAuthStatus: (String status, String? explanation) =>
          _emit(() => _delegate.onAuthStatus(status, explanation: explanation)),
      onAppCheckStatus: (String status, String? explanation) => _emit(
        () => _delegate.onAppCheckStatus(status, explanation: explanation),
      ),
    );
  }

  final RealtimeTarget _target;
  final RealtimeConnectionFactory _connectionFactory;
  final ReconnectBackoff _backoff;
  final RealtimeTokenSource _tokens;
  final ServerActionsDelegate _delegate;
  final ConnectionTimings _timings;
  final String? _appId;
  final DatabaseLogger? _logger;
  final DateTime Function() _now;
  final Stream<void>? _connectivityHints;
  late final RequestTable _requests;
  late final AuthSession _session;

  /// The request numbers of the `g` requests sent and not answered: their answers are decoded
  /// with the key check on (one walk of the data, review M6).
  final Set<int> _getNumbers = <int>{};

  final ReplayQueues _queues = ReplayQueues();
  final Set<String> _interruptReasons = <String>{};
  final List<StreamSubscription<Object?>> _subscriptions =
      <StreamSubscription<Object?>>[];

  bool _initialized = false;
  bool _shutdown = false;

  /// Bumped for every attempt and on interrupt/shutdown/hint: a token fetch of an older attempt
  /// is dropped when it completes (8.1 step 3, PersistentConnection.ts:844-875).
  int _attempt = 0;
  Timer? _reconnectTimer;
  bool _fetchingTokens = false;
  DateTime? _attemptStartedAt;

  /// Bumped on every token change event, per kind (review H2).
  int _authVersion = 0;

  /// The delays between the fetches of a changed auth token that failed ([_retryChangedAuthToken]):
  /// the bounds of the reconnect delay, counted apart from it.
  final ReconnectBackoff _authRetryBackoff;
  Timer? _authRetryTimer;
  bool _warnedChangedTokenFailure = false;

  /// How many token fetches in a row ended with another uid than they started with. The first of
  /// a run is repeated at once, the following ones after a delay ([_repeatAtOnceAfterUidChange]).
  int _uidChangesInARow = 0;
  int _appCheckVersion = 0;
  String? _latestAppCheck;

  RealtimeConnection? _connection;
  _Link? _link;
  bool _connected = false;
  bool _reportedConnected = false;
  bool _tokensAllowed = true;
  String? _lastSessionId;
  int _messagesOnConnection = 0;
  bool _okOnConnection = false;
  bool _established = false;
  final Set<int> _pendingCredentials = <int>{};
  bool _warnedSilentCredentials = false;
  bool _warnedInsecure = false;
  bool _warnedTokenFailure = false;

  // ---------------------------------------------------------------------------------------------
  // Lifecycle

  @override
  void initialize() {
    if (_initialized || _shutdown) {
      return;
    }
    _initialized = true;
    // Exactly one subscriber to the token changes: P, which forwards each change to
    // AuthSession.authChanged/appCheckChanged (AuthSession never subscribes; A.1).
    _subscriptions
      ..add(_tokens.authChanges.listen(_onAuthTokenChanged))
      ..add(_tokens.appCheckChanges.listen(_onAppCheckTokenChanged))
      ..add(_session.connectionMustClose.listen((_) => _onCredentialRevoked()));
    final Stream<void>? hints = _connectivityHints;
    if (hints != null) {
      _subscriptions.add(hints.listen((_) => _onConnectivityHint()));
    }
    // The first connection starts at once, not at the first operation (8.1, test plan B-8.1a).
    _scheduleConnect(Duration.zero);
  }

  /// Closes the connection first, then releases the subscriptions without waiting for them one
  /// after the other (review L4). Every outstanding get fails with `database_closed` (review M7);
  /// every other pending callback is dropped.
  @override
  Future<void> shutdown() async {
    if (_shutdown) {
      return;
    }
    _shutdown = true;
    _attempt++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _authRetryTimer?.cancel();
    _authRetryTimer = null;
    final RealtimeConnection? connection = _connection;
    _detach();
    connection?.close();
    _requests.clear();
    for (final OutstandingGet get in _queues.gets) {
      get.completer.completeError(
        ServerActionsException(DatabaseErrorCode.databaseClosed.wireStatus),
      );
    }
    _queues.clear();
    final List<Future<void>> cancels = <Future<void>>[
      for (final StreamSubscription<Object?> subscription in _subscriptions)
        subscription.cancel(),
    ];
    _subscriptions.clear();
    unawaited(Future.wait(cancels));
  }

  // ---------------------------------------------------------------------------------------------
  // Listens

  @override
  void listen(
    ListenSpec spec, {
    required ListenHashProvider hashProvider,
    int? tag,
    required RequestResultCallback onComplete,
  }) {
    if (_shutdown) {
      return;
    }
    // A query listen without a tag takes the emulator's whole namespace down for 30 s
    // (rtdb_emulator_probe.md, measured): a non-default spec must carry its tag.
    if (!spec.isDefault && tag == null) {
      throw ArgumentError.value(tag, 'tag', 'A non-default listen needs a tag');
    }
    final ListenRecord record = ListenRecord(
      spec,
      tag,
      hashProvider,
      onComplete,
    );
    if (!_queues.addListen(record)) {
      // PersistentConnection.ts:243-246.
      throw StateError('Listen called twice for the same path and query');
    }
    if (_connected) {
      _sendListen(record);
    }
  }

  @override
  void unlisten(ListenSpec spec, {int? tag}) {
    if (_shutdown) {
      return;
    }
    final ListenRecord? record = _queues.removeListen(
      spec.path,
      spec.queryIdentifier,
    );
    if (record == null || !_connected) {
      return;
    }
    // 4.2: `q` and `t` only for a tagged listen (PersistentConnection.ts:452-469).
    final Map<String, Object?> body = <String, Object?>{'p': spec.path};
    if (tag != null) {
      body['q'] = spec.queryObject;
      body['t'] = tag;
    }
    _send(RealtimeProtocol.unlisten, body);
  }

  bool _sendListen(ListenRecord record) => _send(
    RealtimeProtocol.listen,
    record.wireBody(),
    onResponse: (Map<String, Object?> response) =>
        _onListenResponse(record, response),
  );

  void _onListenResponse(ListenRecord record, Map<String, Object?> response) {
    final String status = _statusOf(response);
    final Object? data = response['d'];
    // The index warning is logged even for a listen removed meanwhile, which goes past the JS SDK
    // (PersistentConnection.ts:296-300 drops it): `once()` cancels its listen on the first data
    // push, which comes before this answer, and a one-shot read of an unindexed query is the
    // commonest way a developer meets a missing index. The warning uses only the record's spec.
    if (status == statusOk) {
      _warnOnMissingIndex(record.spec, data);
    }
    // The rest of a response for a listen removed (or replaced) meanwhile is ignored
    // (PersistentConnection.ts:296-300).
    if (!_queues.hasListen(record)) {
      return;
    }
    if (status != statusOk) {
      _queues.removeListen(record.spec.path, record.spec.queryIdentifier);
    }
    _emit(() => record.onComplete(status, data));
  }

  void _warnOnMissingIndex(ListenSpec spec, Object? data) {
    // PersistentConnection.ts:316-331.
    if (data is Map<String, Object?>) {
      final Object? warnings = data['w'];
      if (warnings is List<Object?> && warnings.contains(noIndexWarning)) {
        _log(
          DatabaseLogLevel.warning,
          'Using an unspecified index. Consider adding ".indexOn": '
          '"${spec.indexName}" at ${spec.path} to your security rules for better '
          'performance.',
        );
      }
    }
  }

  // ---------------------------------------------------------------------------------------------
  // Gets

  @override
  Future<Object?> get(ListenSpec spec) {
    if (_shutdown) {
      return Future<Object?>.error(
        ServerActionsException(DatabaseErrorCode.databaseClosed.wireStatus),
      );
    }
    final OutstandingGet get = OutstandingGet(<String, Object?>{
      'p': spec.path,
      'q': spec.queryObject,
    });
    _queues.gets.add(get);
    if (_connected) {
      _sendGet(get);
    }
    return get.completer.future;
  }

  bool _sendGet(OutstandingGet get) {
    final bool sent = _send(
      RealtimeProtocol.get,
      get.body,
      onResponse: (Map<String, Object?> response) =>
          _onGetResponse(get, response),
      onNumber: _getNumbers.add,
    );
    get.sent = sent;
    return sent;
  }

  void _onGetResponse(OutstandingGet get, Map<String, Object?> response) {
    if (!_queues.gets.remove(get)) {
      return;
    }
    final String status = _statusOf(response);
    final Object? data = response['d'];
    // Completed here, not through _emit: the completer is asynchronous, so its listeners run in a
    // microtask scheduled now, in arrival order with the delegate calls (addendum 5). Data that is
    // not valid server data (review M6, threat model rule 4) was refused by the decoder: the get
    // fails with `failure` and _onDataMessage closes the connection.
    if (status != statusOk) {
      get.completer.completeError(
        ServerActionsException(status, data is String ? data : null),
      );
      return;
    }
    get.completer.complete(data);
  }

  // ---------------------------------------------------------------------------------------------
  // Writes

  @override
  void put(
    String path,
    Object? data, {
    String? hash,
    RequestResultCallback? onComplete,
  }) => _write(RealtimeProtocol.put, path, data, hash, onComplete);

  @override
  void merge(
    String path,
    Map<String, Object?> data, {
    String? hash,
    RequestResultCallback? onComplete,
  }) => _write(RealtimeProtocol.merge, path, data, hash, onComplete);

  void _write(
    String action,
    String path,
    Object? data,
    String? hash,
    RequestResultCallback? onComplete,
  ) {
    if (_shutdown) {
      return;
    }
    final Map<String, Object?> body = <String, Object?>{'p': path, 'd': data};
    if (hash != null) {
      body['h'] = hash;
    }
    final OutstandingWrite write = OutstandingWrite(
      action,
      body,
      onComplete,
      isTransaction: hash != null,
    );
    _queues.writes.add(write);
    if (_connected) {
      _sendWrite(write);
    }
  }

  bool _sendWrite(OutstandingWrite write) {
    final bool sent = _send(
      write.action,
      write.body,
      onResponse: (Map<String, Object?> response) {
        if (!_queues.writes.remove(write)) {
          return; // Purged meanwhile.
        }
        final String status = _statusOf(response);
        final Object? reason = response['d'];
        final RequestResultCallback? onComplete = write.onComplete;
        if (onComplete != null) {
          _emit(() => onComplete(status, reason));
        }
      },
    );
    // Set only when it really left (review M5): a transaction marked sent is completed with
    // `disconnect` at the next drop.
    write.sent = sent;
    return sent;
  }

  /// Android PersistentConnectionImpl.purgeOutstandingWrites (:464-483): every put and merge not
  /// yet acked, and every onDisconnect request queued while offline, completes with
  /// `write_canceled`; a later ack of a sent put is ignored. An onDisconnect request already sent
  /// is kept, as Android keeps it (its queue holds only unsent requests, :578-586): the server
  /// may hold it, so its own answer, or `disconnect` at a drop (review H3), completes it.
  ///
  /// The seam's contract, as this connection keeps it: every write gets exactly one completion.
  /// After a purge the connection drops any later answer for a write it completed with
  /// `write_canceled` (the response callback finds the write gone from the queue). An answer
  /// already received before the purge, whose completion is already queued, is delivered once, as
  /// the server's status; the purge does not complete that write a second time.
  @override
  void purgeOutstandingWrites() {
    final List<RequestResultCallback?> purged = <RequestResultCallback?>[
      for (final OutstandingWrite write in _queues.writes) write.onComplete,
      for (final QueuedOnDisconnect request in _queues.onDisconnects)
        request.onComplete,
    ];
    _queues.writes.clear();
    _queues.onDisconnects.clear();
    for (final RequestResultCallback? onComplete in purged) {
      if (onComplete != null) {
        _emit(
          () => onComplete(DatabaseErrorCode.writeCanceled.wireStatus, null),
        );
      }
    }
  }

  // ---------------------------------------------------------------------------------------------
  // onDisconnect

  @override
  void onDisconnectPut(
    String path,
    Object? data, {
    RequestResultCallback? onComplete,
  }) => _onDisconnect(RealtimeProtocol.onDisconnectPut, path, data, onComplete);

  @override
  void onDisconnectMerge(
    String path,
    Map<String, Object?> data, {
    RequestResultCallback? onComplete,
  }) =>
      _onDisconnect(RealtimeProtocol.onDisconnectMerge, path, data, onComplete);

  @override
  void onDisconnectCancel(String path, {RequestResultCallback? onComplete}) =>
      // 4.5: `oc` carries `d: null` explicitly (PersistentConnection.ts:516).
      _onDisconnect(
        RealtimeProtocol.onDisconnectCancel,
        path,
        null,
        onComplete,
      );

  void _onDisconnect(
    String action,
    String path,
    Object? data,
    RequestResultCallback? onComplete,
  ) {
    if (_shutdown) {
      return;
    }
    final QueuedOnDisconnect request = QueuedOnDisconnect(
      action,
      <String, Object?>{'p': path, 'd': data},
      onComplete,
    );
    if (!_connected || !_sendOnDisconnect(request)) {
      // Queued while offline, sent at the next connection (PersistentConnection.ts:478-486).
      _queues.onDisconnects.add(request);
    }
  }

  /// Sends [request] and keeps it until its answer; a drop before the answer completes it with
  /// `disconnect` and does not replay it (review H3: the server may or may not hold it).
  bool _sendOnDisconnect(QueuedOnDisconnect request) {
    final bool sent = _send(
      request.action,
      request.body,
      onResponse: (Map<String, Object?> response) {
        if (!_queues.sentOnDisconnects.remove(request)) {
          return;
        }
        final RequestResultCallback? onComplete = request.onComplete;
        if (onComplete != null) {
          final String status = _statusOf(response);
          final Object? reason = response['d'];
          _emit(() => onComplete(status, reason));
        }
      },
    );
    if (sent) {
      _queues.sentOnDisconnects.add(request);
    }
    return sent;
  }

  // ---------------------------------------------------------------------------------------------
  // Interrupt, resume, hints

  @override
  void interrupt(String reason) {
    if (_shutdown) {
      return;
    }
    _interruptReasons.add(reason);
    _cancelPendingAttempt();
    if (_connection != null) {
      _closeConnection(DisconnectReason.other);
    }
  }

  @override
  void resume(String reason) {
    // A server kill is never cleared (PersistentConnection.ts:919-928): only the named reason goes.
    if (_shutdown || reason == RealtimeProtocol.serverKillInterruptReason) {
      return;
    }
    _interruptReasons.remove(reason);
    if (_interruptReasons.isEmpty) {
      // A waiting attempt is replaced by an immediate one (PersistentConnection.ts:919-928 and
      // scheduleConnect_, which clears the pending timer).
      _backoff.reset();
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _scheduleConnect(Duration.zero);
    }
  }

  @override
  bool isInterrupted(String reason) => _interruptReasons.contains(reason);

  void _onConnectivityHint() {
    if (_shutdown) {
      return;
    }
    // A network change: the delay goes back to its minimum (lead's decision; JS onOnline_,
    // PersistentConnection.ts:759-765). A waiting attempt and a token fetch in flight start over
    // now (review M3); a live connection is probed at once (C's probeNow).
    _backoff.reset();
    final RealtimeConnection? connection = _connection;
    if (connection != null) {
      if (_connected) {
        connection.probeNow();
      }
      return;
    }
    if (_reconnectTimer != null || _fetchingTokens) {
      _cancelPendingAttempt();
      _scheduleConnect(Duration.zero);
    }
  }

  void _cancelPendingAttempt() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (_fetchingTokens) {
      // The fetch result is dropped when it arrives (8.6, test plan B-8.6b).
      _attempt++;
      _fetchingTokens = false;
    }
  }

  // ---------------------------------------------------------------------------------------------
  // Tokens

  /// A sign-out (null) is applied at once. Any other event only says that the token changed: the
  /// token is fetched from the source and applied if no later event came meanwhile (shim review
  /// H1: a provider may announce a change with a marker in place of the token; review H2: a
  /// sign-out during the fetch wins).
  ///
  /// When the event is for another user than the one of the credential held, the credential is
  /// dropped before the fetch (`unauth` on a live connection): until the new `auth` is sent the
  /// connection is nobody's, also when the fetch hangs or fails. This runs inside the event, so a
  /// request issued after the event never leaves under the previous user's credential. A refresh
  /// (the same uid) keeps the credential during the fetch.
  void _onAuthTokenChanged(String? token) {
    if (_shutdown) {
      return;
    }
    final int version = ++_authVersion;
    _authRetryTimer?.cancel();
    _authRetryTimer = null;
    if (token == null) {
      _session.authChanged(null, uid: null);
      return;
    }
    _dropCredentialOfAnotherUser();
    unawaited(_fetchChangedAuthToken(version));
  }

  /// Forgets the credential held when its uid is not the one the token source shows now; null
  /// against a uid counts as another user. A source that names no user never differs from itself.
  void _dropCredentialOfAnotherUser() {
    if (_session.hasAuthCredential && _session.authUid != _tokens.authUid) {
      _session.authChanged(null, uid: null);
    }
  }

  /// Before a request that is not a credential request leaves, and before the state is sent on a
  /// new connection: when the token source shows another user than the one of the credential held,
  /// the credential goes first (`unauth` on a live connection) and the token is fetched, as for a
  /// change event. This covers what the listener of the events cannot: a request issued by a
  /// listener that the provider calls before this connection's, and a provider that shows a new
  /// user before it announces it.
  void _checkCredentialUserBeforeSend() {
    if (_session.hasAuthCredential && _session.authUid != _tokens.authUid) {
      final int version = ++_authVersion;
      _authRetryTimer?.cancel();
      _authRetryTimer = null;
      _session.authChanged(null, uid: null);
      unawaited(_fetchChangedAuthToken(version));
    }
  }

  /// Counts a token fetch during which the uid changed. True for the first of a run: the fetch is
  /// repeated at once. False from the second on: the caller waits for its backoff, so a provider
  /// whose uid changes in every fetch costs a delay and not the isolate.
  bool _repeatAtOnceAfterUidChange() {
    _uidChangesInARow++;
    if (_uidChangesInARow == 1) {
      return true;
    }
    _log(
      _uidChangesInARow == 2
          ? DatabaseLogLevel.warning
          : DatabaseLogLevel.debug,
      'The user of the auth provider changed during $_uidChangesInARow '
      'token fetches in a row; trying again after a delay',
    );
    return false;
  }

  Future<void> _fetchChangedAuthToken(int version) async {
    final DateTime startedAt = _now();
    final String? uid = _tokens.authUid;
    final String? token;
    try {
      // Bounded as the fetch of a connection attempt is: after a change of user the connection is
      // nobody's until a token comes, and a provider that never answers must not keep it so. A
      // fetch that runs over fails here and is tried again; its late answer goes nowhere.
      token = await _tokens
          .authToken(forceRefresh: false)
          .timeout(_timings.connectTimeout);
    } on Object catch (error) {
      if (version == _authVersion && !_shutdown) {
        // Only the type: the provider's message may hold a credential (threat model T8). A
        // credential of the same user stays; one of another user was dropped at the event, so
        // the connection is unauthenticated until a fetch succeeds. Logged at warning once per
        // run of consecutive failures; later ones go to debug.
        _log(
          _warnedChangedTokenFailure
              ? DatabaseLogLevel.debug
              : DatabaseLogLevel.warning,
          'Failed to get the changed auth token: ${error.runtimeType}; '
          'trying again',
        );
        _warnedChangedTokenFailure = true;
        _retryChangedAuthToken(version, startedAt);
      }
      return;
    }
    if (version != _authVersion || _shutdown) {
      return;
    }
    if (_tokens.authUid != uid) {
      // The user changed while the token was fetched and no event has said so: the token may be
      // either user's. It is not used, a credential of the earlier user goes, and the token is
      // fetched again.
      _dropCredentialOfAnotherUser();
      if (_repeatAtOnceAfterUidChange()) {
        unawaited(_fetchChangedAuthToken(version));
      } else {
        _retryChangedAuthToken(version, startedAt);
      }
      return;
    }
    _uidChangesInARow = 0;
    _warnedChangedTokenFailure = false;
    _authRetryBackoff.reset();
    _session.authChanged(token, uid: uid);
  }

  /// Fetches the changed auth token again after the next delay of [_authRetryBackoff], unless a
  /// later event, a shutdown or a connection attempt takes over. Without a connection, open or
  /// opening, nothing is scheduled: the next attempt fetches the token itself.
  void _retryChangedAuthToken(int version, DateTime startedAt) {
    bool needed() =>
        version == _authVersion &&
        !_shutdown &&
        (_connection != null || _fetchingTokens);
    if (!needed()) {
      return;
    }
    _authRetryTimer?.cancel();
    _authRetryTimer = Timer(
      _authRetryBackoff.nextDelay(attemptStartedAt: startedAt),
      () {
        _authRetryTimer = null;
        if (needed()) {
          unawaited(_fetchChangedAuthToken(version));
        }
      },
    );
  }

  void _onAppCheckTokenChanged(String? token) {
    if (!_shutdown) {
      _appCheckVersion++;
      _latestAppCheck = token;
      _session.appCheckChanged(token);
    }
  }

  void _onCredentialRevoked() {
    // 8.3: a revoked auth closes the connection; the next attempt forces a token refresh.
    if (_connection != null) {
      _closeConnection(DisconnectReason.other);
    }
  }

  void _sendSessionRequest(
    String action,
    Map<String, Object?> body,
    void Function(Map<String, Object?> body)? onResponse,
  ) {
    if (!_connected) {
      return;
    }
    if (onResponse == null) {
      _send(action, body);
      return;
    }
    late final int r;
    _send(
      action,
      body,
      onResponse: (Map<String, Object?> response) {
        _pendingCredentials.remove(r);
        _warnedSilentCredentials = false;
        onResponse(response);
      },
      onNumber: (int number) {
        r = number;
        _pendingCredentials.add(number);
      },
    );
  }

  // ---------------------------------------------------------------------------------------------
  // Connecting

  bool get _shouldConnect =>
      _initialized &&
      !_shutdown &&
      _interruptReasons.isEmpty &&
      _connection == null;

  void _scheduleConnect(Duration delay) {
    if (!_shouldConnect || _reconnectTimer != null || _fetchingTokens) {
      return;
    }
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(_establish());
    });
  }

  Future<void> _establish() async {
    if (!_shouldConnect) {
      return;
    }
    final int attempt = ++_attempt;
    final int authVersion = _authVersion;
    final int appCheckVersion = _appCheckVersion;
    final String? authUid = _tokens.authUid;
    _attemptStartedAt = _now();
    _fetchingTokens = true;
    final bool forceRefresh = _session.forceRefreshNext;
    final List<String?> fetched;
    try {
      // 8.1 steps 1-2: both tokens before every connection, forced after a revoke; bounded so a
      // provider that never answers cannot keep the client offline (review M3).
      fetched = await Future.wait(<Future<String?>>[
        _tokens.authToken(forceRefresh: forceRefresh),
        _tokens.appCheckToken(forceRefresh: forceRefresh),
      ]).timeout(_timings.connectTimeout);
    } on Object catch (error) {
      if (attempt != _attempt) {
        return;
      }
      _fetchingTokens = false;
      // The provider's message may hold a credential: only its type is logged (threat model T8).
      // Logged once per run of consecutive failures; later ones go to debug.
      _log(
        _warnedTokenFailure ? DatabaseLogLevel.debug : DatabaseLogLevel.warning,
        'Failed to get a token: ${error.runtimeType}',
      );
      _warnedTokenFailure = true;
      _scheduleReconnect();
      return;
    }
    if (attempt != _attempt) {
      return; // Interrupted, shut down or restarted while the tokens were fetched (8.1 step 3).
    }
    _fetchingTokens = false;
    _warnedTokenFailure = false;
    if (!_shouldConnect) {
      return;
    }
    // A token change during the fetch is newer than the fetched value: keep it (review H2; a
    // sign-out during the fetch must not be undone).
    if (authVersion == _authVersion) {
      if (_tokens.authUid != authUid) {
        // The user changed while the token was fetched and no event has said so: the token may
        // be either user's. Neither it nor the token stored from the earlier connection is sent;
        // the attempt starts over.
        _session.authChanged(null, uid: null);
        if (_repeatAtOnceAfterUidChange()) {
          _scheduleConnect(Duration.zero);
        } else {
          _scheduleReconnect();
        }
        return;
      }
      _uidChangesInARow = 0;
      // This token is at least as new as the one a failed fetch after a change event would get.
      _authRetryTimer?.cancel();
      _authRetryTimer = null;
      _session.authChanged(fetched[0], uid: authUid);
    }
    String? appCheckToken = _latestAppCheck;
    if (appCheckVersion == _appCheckVersion) {
      appCheckToken = fetched[1];
      _latestAppCheck = appCheckToken;
      _session.appCheckChanged(appCheckToken);
    }
    _openConnection(appCheckToken);
  }

  void _openConnection(String? appCheckToken) {
    final _Link link = _Link(this);
    _link = link;
    _messagesOnConnection = 0;
    _okOnConnection = false;
    _established = false;
    // No credential leaves unless the target allows tokens on this URL (review M1, T3).
    _tokensAllowed = _target.mayReceiveTokens(_target.connectionUri());
    if (!_tokensAllowed && !_warnedInsecure) {
      _warnedInsecure = true;
      _log(
        DatabaseLogLevel.warning,
        'The connection is not secure: no token is sent on it',
      );
    }
    final RealtimeConnection connection = _connectionFactory(
      link,
      lastSessionId: _lastSessionId,
      appId: _appId,
      appCheckToken: _tokensAllowed ? appCheckToken : null,
    );
    // Every inbound text frame, pieces and count frames included, re-arms the link-silence
    // timer before assembly (review H1; C's hook, addendum 7).
    connection.onInboundFrame = () {
      if (identical(link, _link)) {
        _requests.linkActivity();
      }
    };
    _connection = connection;
    connection.open();
  }

  void _scheduleReconnect() {
    if (!_shouldConnect) {
      return;
    }
    final DateTime started = _attemptStartedAt ?? _now();
    _scheduleConnect(_backoff.nextDelay(attemptStartedAt: started));
  }

  // ---------------------------------------------------------------------------------------------
  // Events of the current connection

  void _onReady(_Link link, int serverTimeMs, String sessionId) {
    if (!identical(link, _link)) {
      return;
    }
    _connected = true;
    _lastSessionId = sessionId;
    final int offset = serverTimeMs - _now().millisecondsSinceEpoch;
    _emit(
      () => _delegate.onServerInfoUpdate(<String, Object?>{
        'serverTimeOffset': offset,
      }),
    );
    _replay(link);
    // Reported only if the connection that carried the replay is still the live one (review M4).
    if (identical(link, _link) && _connected) {
      _reportedConnected = true;
      _emit(_delegate.onConnect);
    }
  }

  /// Sends the state after a hello, in the order of 8.4 (PersistentConnection.ts:1035-1069): auth
  /// and App Check (pipelined, not awaited), listens, unacked puts and merges, queued onDisconnect
  /// requests, outstanding gets. Stops at the first send that does not leave (the connection died
  /// inside the replay, review M4/M5); what was not sent stays for the next replay.
  void _replay(_Link link) {
    _checkCredentialUserBeforeSend();
    if (_tokensAllowed) {
      _session.onConnected();
    }
    bool live() => identical(link, _link) && _connected;
    for (final ListenRecord record in _queues.listens) {
      if (!live() || !_sendListen(record)) {
        return;
      }
    }
    for (final OutstandingWrite write in _queues.writes.toList()) {
      if (!live() || !_sendWrite(write)) {
        return;
      }
    }
    while (_queues.onDisconnects.isNotEmpty) {
      final QueuedOnDisconnect request = _queues.onDisconnects.first;
      if (!live() || !_sendOnDisconnect(request)) {
        return;
      }
      _queues.onDisconnects.removeAt(0);
    }
    for (final OutstandingGet get in _queues.gets.toList()) {
      if (!live() || !_sendGet(get)) {
        return;
      }
    }
  }

  void _onDataMessage(_Link link, Map<String, Object?> message) {
    if (!identical(link, _link)) {
      return;
    }
    _messagesOnConnection++;
    _requests.linkActivity();
    final ServerMessage decoded = decodeServerMessage(
      message,
      checkAnswerKeys: _getNumbers.remove,
    );
    switch (decoded) {
      case Response(
        :final int r,
        :final String status,
        :final Object? data,
        :final bool dataRefused,
      ):
        if (status == statusOk) {
          _okOnConnection = true;
        }
        _requests.complete(r, <String, Object?>{'s': status, 'd': data});
        if (dataRefused && identical(link, _link)) {
          _protocolError('invalid data in an answer');
        }
      case DataPush():
        _emit(
          () => _delegate.onDataUpdate(
            decoded.path,
            decoded.data,
            isMerge: decoded.isMerge,
            tag: decoded.tag,
          ),
        );
      case RangeMergePush():
        _emit(
          () => _delegate.onRangeMergeUpdate(
            decoded.path,
            decoded.merges,
            tag: decoded.tag,
          ),
        );
      case ListenRevokedPush():
        _onListenRevoked(decoded.path);
      case AuthRevokedPush():
        _session.onAuthRevoked(decoded.status, decoded.explanation);
      case AppCheckRevokedPush():
        _session.onAppCheckRevoked(decoded.status, decoded.explanation);
      case SecurityDebugPush():
        _log(
          DatabaseLogLevel.info,
          'Security debug: ${safeServerText(decoded.message)}',
        );
      case ServerError():
        // Android ignores it, JS throws (5); logged here (lead's decision, iOS U-I01).
        _log(
          DatabaseLogLevel.warning,
          'Server error: ${safeServerText(decoded.message)}',
        );
      case Ignored(isProtocolError: true):
        _protocolError(decoded.why);
      case Ignored():
        // An unknown action: a newer server must not break the connection.
        _log(
          DatabaseLogLevel.debug,
          'Ignored a server message: ${decoded.why}',
        );
    }
    // The message may have closed the connection (a protocol error, an invalid get answer): a
    // closed connection never counts as healthy.
    if (identical(link, _link)) {
      _markEstablishedWhenHealthy();
    }
  }

  /// The server sent a message this client must not use (threat model T11, decisions section 6):
  /// logged once at warning, the connection closed and the next attempt delayed by the backoff at
  /// its cap. The cap also forgets an earlier `markEstablished`, so a server that sends a
  /// malformed message on every connection never resets the delay to its minimum.
  void _protocolError(String what) {
    _log(
      DatabaseLogLevel.warning,
      'protocol error: ${safeServerText(what)}; reconnecting',
    );
    _backoff.setToMax();
    _closeConnection(DisconnectReason.other);
  }

  /// The backoff resets only after the connection was healthy (enough messages, 3.4) and the server
  /// answered at least one request `ok` (threat model T13).
  void _markEstablishedWhenHealthy() {
    if (_established || !_okOnConnection) {
      return;
    }
    if (_messagesOnConnection >= _timings.responsesRequiredToBeHealthy) {
      _established = true;
      _backoff.markEstablished();
    }
  }

  void _onListenRevoked(String path) {
    // Every listen at the path, whatever its query (Android PersistentConnectionImpl.java:912-930;
    // lead's decision).
    for (final ListenRecord record in _queues.removeListensAt(path)) {
      _emit(
        () => record.onComplete(
          DatabaseErrorCode.permissionDenied.wireStatus,
          null,
        ),
      );
    }
  }

  void _onDisconnected(_Link link) {
    if (!identical(link, _link)) {
      return;
    }
    _detach();
    _scheduleReconnect();
  }

  void _onKill(_Link link, String reason) {
    if (!identical(link, _link)) {
      return;
    }
    // 3.3: a shutdown is never followed by a reconnect (PersistentConnection.ts:879-882).
    _interruptReasons.add(RealtimeProtocol.serverKillInterruptReason);
    final String safeReason = safeServerText(reason);
    _log(
      DatabaseLogLevel.warning,
      'The server shut the connection down: $safeReason',
    );
    final RealtimeConnection? connection = _connection;
    _detach();
    connection?.close();
    _emit(() => _delegate.onServerShutdown(safeReason));
  }

  /// The link was silent for `requestTimeout` with requests waiting (review H1): every get that
  /// waited on this connection counts one silent connection and fails with
  /// [statusNetworkError] at `ConnectionTimings.maxRequestTimeouts`; the connection is closed and
  /// the rest is replayed. Writes, listens and onDisconnect requests count nothing.
  void _onLinkSilent() {
    if (_link == null) {
      return;
    }
    for (final OutstandingGet get in _queues.gets.toList()) {
      if (!get.sent) {
        continue;
      }
      get.silentConnections++;
      if (get.silentConnections >= _timings.maxRequestTimeouts) {
        _queues.gets.remove(get);
        get.completer.completeError(
          const ServerActionsException(statusNetworkError),
        );
      }
    }
    if (_pendingCredentials.isNotEmpty && !_warnedSilentCredentials) {
      // Review L3: an endless close/reconnect loop under the backoff, logged once.
      _warnedSilentCredentials = true;
      _log(
        DatabaseLogLevel.warning,
        'The server does not answer the credentials; reconnecting with backoff',
      );
    }
    _log(DatabaseLogLevel.info, 'The link was silent; reconnecting');
    _closeConnection(DisconnectReason.other);
  }

  /// Closes the current connection and runs the disconnect path now; the connection's own
  /// callback, if it comes, is ignored.
  void _closeConnection(DisconnectReason reason) {
    final RealtimeConnection? connection = _connection;
    if (connection == null) {
      return;
    }
    _detach();
    connection.close(reason);
    _scheduleReconnect();
  }

  /// Forgets the current connection (8.2 `onRealtimeDisconnect_`): request callbacks dropped,
  /// sent transaction puts and sent onDisconnect requests completed with `disconnect`, every
  /// request marked unsent for the replay, the delegate told once if it had been told connected.
  void _detach() {
    _link = null;
    _connection = null;
    _connected = false;
    _requests.clear();
    _getNumbers.clear();
    _pendingCredentials.clear();
    if (_shutdown) {
      return;
    }
    _session.onDisconnected();
    for (final OutstandingWrite write in _queues.takeSentTransactions()) {
      _completeDisconnect(write.onComplete);
    }
    for (final QueuedOnDisconnect request in _queues.takeSentOnDisconnects()) {
      _completeDisconnect(request.onComplete);
    }
    _queues.markAllUnsent();
    if (_session.invalidTokenThresholdReached) {
      _backoff.setToMax();
    }
    if (_reportedConnected) {
      _reportedConnected = false;
      _emit(_delegate.onDisconnect);
    }
  }

  void _completeDisconnect(RequestResultCallback? onComplete) {
    if (onComplete != null) {
      _emit(() => onComplete(statusDisconnect, null));
    }
  }

  // ---------------------------------------------------------------------------------------------
  // Sending

  /// Sends a request on the live connection; returns whether it left (review M4/M5). False when
  /// there is no live connection, or when the connection died while the frame was being sent.
  bool _send(
    String action,
    Map<String, Object?> body, {
    void Function(Map<String, Object?> body)? onResponse,
    void Function(int r)? onNumber,
  }) {
    if (!credentialActions.contains(action)) {
      // Before the connection is read: the unauth this may send is a request of its own.
      _checkCredentialUserBeforeSend();
    }
    final RealtimeConnection? connection = _connection;
    if (connection == null || !_connected) {
      return false;
    }
    final int r = _requests.add(onResponse);
    onNumber?.call(r);
    // Requests carrying a credential are never logged with their body (threat model T7); no
    // other body is logged either: it holds user data.
    _log(
      DatabaseLogLevel.debug,
      credentialActions.contains(action)
          ? '$action (contents hidden)'
          : 'send $action r=$r',
    );
    try {
      connection.send(<String, Object?>{
        RealtimeProtocol.requestNumberKey: r,
        RealtimeProtocol.actionKey: action,
        RealtimeProtocol.bodyKey: body,
      });
    } on StateError {
      return false;
    }
    return identical(connection, _connection) && _connected;
  }

  static String _statusOf(Map<String, Object?> response) {
    final Object? status = response['s'];
    return status is String
        ? status
        : DatabaseErrorCode.operationFailed.wireStatus;
  }

  /// Runs [action] on the event loop, never inside the current call (seam rule).
  ///
  /// Every delegate call and every RequestResultCallback takes this same single microtask hop, in
  /// the order the messages arrived on the socket: a write's data push (sent first by the server,
  /// measured) always reaches the delegate before the write's completion, also when both arrive in
  /// one burst (addendum 5). No kind of message may take a different path.
  void _emit(void Function() action) {
    scheduleMicrotask(() {
      if (!_shutdown) {
        action();
      }
    });
  }

  void _log(DatabaseLogLevel level, String message) =>
      _logger?.call(level, message);

  /// Shows the state only: no session id, no token (threat model T7, T8).
  @override
  String toString() => 'PersistentConnection(connected: $_connected)';
}

/// The [RealtimeDelegate] of one connection attempt. Events of an attempt that is no longer the
/// current one are ignored by identity (re-entrancy, test plan B-3.5b).
final class _Link implements RealtimeDelegate {
  _Link(this._owner);

  final PersistentConnection _owner;

  @override
  void onReady(int serverTimeMs, String sessionId) =>
      _owner._onReady(this, serverTimeMs, sessionId);

  @override
  void onDataMessage(Map<String, Object?> message) =>
      _owner._onDataMessage(this, message);

  @override
  void onDisconnect(DisconnectReason reason) => _owner._onDisconnected(this);

  @override
  void onKill(String reason) => _owner._onKill(this, reason);
}
