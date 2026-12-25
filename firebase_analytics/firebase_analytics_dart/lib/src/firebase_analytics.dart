import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'client_identity.dart';
import 'consent.dart';
import 'device.dart';
import 'event_user.dart';
import 'exception.dart';
import 'limits.dart';
import 'options.dart';
import 'state.dart';
import 'store.dart';
import 'transport.dart';
import 'validation.dart';
import 'warning.dart';

/// Google Analytics for Firebase over the GA4 Measurement Protocol.
///
/// The client records events, user properties and the user id the way Firebase Analytics does, queues them
/// in an [AnalyticsStore] and sends them in batches to a GA4 **web** data stream: a few seconds after the
/// first event of a batch, when a batch is full, on [flush] and on [close].
///
/// ```dart
/// final analytics = FirebaseAnalytics(
///   app,
///   measurementId: 'G-XXXXXXXXXX',
///   transport: AnalyticsTransport.relay(Uri.parse('https://example.com/collect')),
/// );
/// await analytics.logEvent(name: 'level_up', parameters: {'level': 3});
/// await analytics.close();
/// ```
///
/// What it cannot do, compared with the native SDKs: automatic events (`first_open`, `session_start`,
/// screen tracking), install attribution, audiences, and anything that needs an app stream. Sessions are
/// carried by the `session_id` and `engagement_time_msec` parameters on every event, and screens are sent as
/// `page_view` ([logScreenView]).
///
/// Invalid events throw a [FirebaseAnalyticsException] instead of being dropped; delivery problems never
/// throw, and the events stay queued.
///
/// Over a relay that carries ID tokens, each queued event belongs to the Firebase user of the client's
/// provider (the `authProvider` it was created with, or else `app.authProvider`) signed in when [logEvent] was called, and a request carries the ID token of that user only: the events of
/// nobody go without an `Authorization` header (App Check still goes), and those of another user than the
/// one signed in wait, also across restarts, until that user signs in again or they are too old to send
/// ([EventsHeldForUser]). The provider must answer [AuthTokenProvider.uid] for the user whose token it gives:
/// the user of an event is what it answers when [logEvent] is called, also when the program already signed
/// another user in but the provider has not heard of it (that of FlutterFire Auth: await its
/// `waitForCurrentUser` first). A token that does not name its user is taken to be of the user the provider
/// answers before and after it gives the token.
///
/// A null [AuthTokenProvider.uid] is nobody, so **a provider without users authenticates no event**: with
/// `OAuthTokenProvider` (a service account) requests carry no `Authorization` header. A relay that demands one
/// (`REQUIRE_USER=true` of the example relay, or Cloud Run that allows authenticated callers only) answers 401
/// or 403 to all of them, and the events are dropped when they are 72 hours old.
///
/// **A user is the uid string alone**, so uid strings must be unique within one store, app name and
/// measurement id. They are for the users of one Firebase project. With Identity Platform tenants (a uid is
/// unique in its tenant only), or a provider that is not this project's Firebase Auth, two accounts can have
/// the same uid string, and the stored events of one then go with the token of the other: give each tenant a
/// store of its own.
///
/// **One client at a time for an app, a stream and a store.** The stored queue and state belong to the first
/// client that is used, until it is closed (or its app deleted): it is never dispossessed while in use. The
/// calls of a second client on the same store object throw a [FirebaseAnalyticsException] of
/// [AnalyticsErrorCode.clientInUse] and read and write nothing ([flush] and [setAppActive] do nothing); each
/// call asks again, so they work once the first is closed. The first call decides who is first, not the
/// constructor. Make one client and keep it: a client per call, or a construction that runs again (a hot
/// reload), fails on the second. The next client waits for the calls made on the one before it, awaited or
/// not, before it reads. Two store objects on one storage, two isolates or two processes are not kept apart
/// (see [AnalyticsStore]).
///
/// A client let go without [close] gives the queue back once it is collected, which is a way out and not a
/// promise: collection has no deadline, and the client is not collected while something of its own is
/// pending. With an event waiting for the default batch delay the next client was let in after about 6.6
/// seconds; with a request in the air, not before its answer; with an endpoint that fails, never, as the
/// retries go on. A client that was collected is not closed when its app is deleted, so the queue is not
/// dropped then; its stored events still go for their own user only.
///
/// Each stored event names the client id it was logged under and is sent only under that one. A stored
/// event that names none (written by an earlier version) or another, and every stored event when the state
/// is gone, is dropped when the client reads the store ([StoredEventsDropped]).
///
/// The configuration, an [AnalyticsOptions] among it, is fixed at construction. The collection switch, consent, the user id, user properties
/// and default parameters are state, kept in the store across runs.
class FirebaseAnalytics {
  /// Creates a client for [app] that sends to the web stream [measurementId] over [transport].
  ///
  /// - [measurementId]: the `G-…` id of a GA4 web data stream; defaults to the id of an
  ///   [AnalyticsTransport.gtag], then to `app.options.measurementId`.
  /// - [store]: where the state and the queue are kept; [AnalyticsStore.memory] by default.
  /// - [options]: sessions, batching and the size of the queue; see [AnalyticsOptions]. It is fixed for the
  ///   life of the client.
  /// - [device]: sent with every request when set; none by default. The validation server in strict mode
  ///   refused a block without `model` and `browser`, which a program
  ///   cannot read, so pass one only when you can fill it. [AnalyticsDevice.detect] gives what the platform
  ///   tells.
  /// - [userLocation]: sent with every request when set; the client never guesses a location.
  /// - [onWarning]: receives what the client cannot throw (a store that fails, a refused request) as an
  ///   [AnalyticsWarning]; by default it goes to `dart:developer`'s `log`.
  /// - [httpClient]: the HTTP client to send with, for a proxy or custom TLS. A client passed in is not
  ///   closed by [close].
  /// - [authProvider]: whose ID token a relay request carries; `app.authProvider` by default. A host binding
  ///   that shares [app] with other products passes its own, so that a provider another product put on the app
  ///   does not send its user's token to the relay. The user of an event is read from the same provider. Its
  ///   uid strings must be unique within the store (see the class): a `FirebaseApp` given here is nobody.
  ///
  /// The collection endpoint of a direct transport is a setting of [AnalyticsTransport.direct].
  ///
  /// Throws an [ArgumentError] when [measurementId] is missing, not a `G-` id or not the id of an
  /// [AnalyticsTransport.gtag], or [options] is out of range.
  FirebaseAnalytics(
    FirebaseApp app, {
    String? measurementId,
    required AnalyticsTransport transport,
    AnalyticsStore? store,
    AnalyticsOptions options = const AnalyticsOptions(),
    AnalyticsDevice? device,
    AnalyticsUserLocation? userLocation,
    AnalyticsWarningHandler? onWarning,
    http.Client? httpClient,
    AuthTokenProvider? authProvider,
  }) : this._(
         app,
         measurementId: measurementId,
         transport: transport,
         store: store,
         options: options,
         device: device,
         userLocation: userLocation,
         onWarning: onWarning,
         httpClient: httpClient,
         authProvider: authProvider,
       );

  /// Like the main constructor, with the hooks that tests need: [clock] and [random]. Not for application
  /// code.
  @visibleForTesting
  FirebaseAnalytics.test(
    FirebaseApp app, {
    String? measurementId,
    required AnalyticsTransport transport,
    AnalyticsStore? store,
    AnalyticsOptions options = const AnalyticsOptions(),
    AnalyticsDevice? device,
    AnalyticsUserLocation? userLocation,
    AnalyticsWarningHandler? onWarning,
    http.Client? httpClient,
    AuthTokenProvider? authProvider,
    DateTime Function()? clock,
    Random? random,
  }) : this._(
         app,
         measurementId: measurementId,
         transport: transport,
         store: store,
         options: options,
         device: device,
         userLocation: userLocation,
         onWarning: onWarning,
         httpClient: httpClient,
         authProvider: authProvider,
         clock: clock,
         random: random,
       );

  FirebaseAnalytics._(
    this.app, {
    String? measurementId,
    required this.transport,
    AnalyticsStore? store,
    required this.options,
    required this.device,
    required this.userLocation,
    AnalyticsWarningHandler? onWarning,
    http.Client? httpClient,
    AuthTokenProvider? authProvider,
    DateTime Function()? clock,
    Random? random,
  }) : measurementId = _resolveMeasurementId(app, measurementId, transport),
       store = store ?? AnalyticsStore.memory(),
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure(),
       _warn = safeWarningHandler(onWarning ?? _defaultWarning) {
    options.check();
    _sender = AnalyticsSender(
      transport: transport,
      app: app,
      measurementId: this.measurementId,
      warn: _warn,
      authProvider: authProvider,
      httpClient: httpClient,
      device: device,
      random: _random,
    );
    _activeSince = _clock();
    _resumedAt = _activeSince!;
    // A deleted app's name throws, so a deleted app is refused here: its onDeleteApp would never fire.
    _appName = app.name;
    final _StoreClaim claim = _claim = _StoreClaim(_stored.nextEpoch++);
    // Weakly: the app must not keep alive a client that the program let go.
    final WeakReference<FirebaseAnalytics> self =
        WeakReference<FirebaseAnalytics>(this);
    final StreamSubscription<String> deleted = _appDeleted = app.onDeleteApp
        .listen((String _) => self.target?._closeQuietly());
    // The callback holds the claim and the subscription, never the client.
    _letGo.attach(this, () {
      claim.dead = true;
      unawaited(deleted.cancel());
    }, detach: this);
  }

  static String _resolveMeasurementId(
    FirebaseApp app,
    String? given,
    AnalyticsTransport transport,
  ) {
    final String? bound = switch (transport) {
      GtagTransport(:final String measurementId) => measurementId,
      _ => null,
    };
    final String? id = given ?? bound ?? app.options.measurementId;
    if (id == null) {
      throw ArgumentError.notNull('measurementId');
    }
    if (bound != null && bound != id) {
      throw ArgumentError.value(
        id,
        'measurementId',
        'Differs from the measurement id of the transport ($bound)',
      );
    }
    if (!measurementIdPattern.hasMatch(id)) {
      throw ArgumentError.value(
        id,
        'measurementId',
        'Must be the Measurement ID of a GA4 web data stream (G- followed by letters and digits)',
      );
    }
    return id;
  }

  /// The app whose tokens a relay request carries and whose app id is the `X-Firebase-GMPID` header.
  final FirebaseApp app;

  /// The Measurement ID of the GA4 web data stream.
  final String measurementId;

  /// How events reach Google Analytics.
  final AnalyticsTransport transport;

  /// Where the state and the queue are kept.
  final AnalyticsStore store;

  /// The policy the client was created with.
  final AnalyticsOptions options;

  /// The `device` block of every request, when set.
  final AnalyticsDevice? device;

  /// The `user_location` block of every request, when set.
  final AnalyticsUserLocation? userLocation;

  /// The user signed in now for this client: what its provider (the `authProvider` it was created with, or
  /// that of [app]) answers.
  AnalyticsEventUser get _eventUser =>
      AnalyticsEventUser.of(() => _sender.provider);

  final DateTime Function() _clock;
  final Random _random;
  final AnalyticsWarningHandler _warn;
  late final AnalyticsSender _sender;

  static const Duration _firstRetry = Duration(seconds: 2);
  static const Duration _maxRetry = Duration(minutes: 5);
  static const Duration _queueSaveDelay = Duration(seconds: 1);

  /// How many changes of the user properties, and how many of the default parameters, made while the stored
  /// state is unread are kept one by one for a later read. Past that they are kept as one: the values of
  /// this run then replace the stored ones, so that nothing the app removed comes back.
  static const int _maxUnreadChanges = 256;

  /// Events older than this are dropped rather than sent: the documented limit, less a margin for clocks.
  static final Duration _sendableAge =
      ProtocolLimits.maxEventAge - const Duration(minutes: 10);

  late AnalyticsState _state;

  /// Set when the stored state could not be read: nothing is collected and the stored state is not
  /// overwritten, since it may hold an opt-out, until a later read works ([_readAgain]) or the app makes an
  /// explicit choice ([_decideUnread]). Also set for a client that does not own the stored queue.
  bool _stateUnreadable = false;

  /// Whether [_stateUnreadable] is set because the read failed (and not because another client owns the
  /// store): only then is the state read again, or written over by an explicit choice.
  bool _stateReadFailed = false;

  /// What the app changed while the state was unread: applied to the stored state when a later read works,
  /// so that neither side is lost. The consents and the user id are kept as their last values, whatever
  /// the number of calls: a denial is never dropped to make room.
  ConsentState? _unreadConsent;
  bool _unreadUserIdSet = false;
  String? _unreadUserId;

  /// The changes of the user properties and of the default parameters made while the state was unread,
  /// each in order, at most [_maxUnreadChanges] ([_change]).
  final List<void Function(AnalyticsState)> _unreadProperties =
      <void Function(AnalyticsState)>[];
  final List<void Function(AnalyticsState)> _unreadDefaults =
      <void Function(AnalyticsState)>[];
  final List<QueuedEvent> _queue = <QueuedEvent>[];
  Future<void>? _loading;
  Future<void> _tail = Future<void>.value();
  bool _closed = false;
  Future<void>? _closing;
  late final StreamSubscription<String> _appDeleted;

  /// Bumped whenever the queue is emptied by the user, so a batch in flight does not remove other events.
  int _queueGeneration = 0;

  /// Set when the queue was read from [_legacyQueueKey]: the next save removes that key.
  bool _legacyQueueRead = false;

  /// Set when the queue was dropped, until the store has no event from before: the save then removes both
  /// keys, also what could not be read from them.
  bool _dropStored = false;

  /// Whether [close] was asked to drop the queue.
  bool _closeDrops = false;

  /// Whether the last [close] that was asked to drop the queue could not.
  bool _closeDropFailed = false;

  /// Whether a [close] dropped the queue while no later client had read it.
  bool _closeDropOwned = false;

  /// What the clients of this process know about the queue of this app and stream in [store].
  late final _StoredQueue _stored = _StoredQueue.of(
    store,
    '$_appName/$measurementId',
  );

  /// Whether no later client read the stored queue.
  bool get _ownsStored => identical(_stored.owner, _claim);

  /// Gives the stored queue back for a client that was let go without [close], once it is collected: the
  /// next client would be refused for ever otherwise.
  static final Finalizer<void Function()> _letGo = Finalizer<void Function()>(
    (void Function() release) => release(),
  );

  /// This client's right to the stored queue.
  late final _StoreClaim _claim;

  /// Whether the last load found another client in use on the stored queue, and read nothing.
  bool _refused = false;

  /// Whether it was reported that another client has the stored queue.
  bool _warnedNotOwner = false;

  /// The number of held events last reported with [EventsHeldForUser]; 0 when none wait.
  int _heldReported = 0;

  /// Whether [UserUnreadable] was reported since the uid was last read.
  bool _userUnreadableReported = false;
  bool _queueDirty = false;
  bool _warnedQueueFull = false;
  Timer? _queueSaveTimer;
  Timer? _batchTimer;
  Timer? _retryTimer;
  int _failures = 0;

  /// The users whose requests fail for a reason of their own (the endpoint refused their token, or the token
  /// was not theirs), by [_tokenUserOf]: each is retried with its own backoff and holds nobody else back.
  final Map<String, _Aside> _aside = <String, _Aside>{};
  Future<void>? _sending;
  bool _sendAgain = false;

  bool _active = true;
  DateTime? _activeSince;
  int _engagedMicros = 0;

  /// When the client was created or the app last became active.
  late DateTime _resumedAt;

  /// While the app is inactive, how long it was active from [_resumedAt] until it went inactive.
  int _lastStretchMicros = 0;

  /// The app's name, read once: reading it throws once the app was deleted, when the close that follows
  /// still has to write to the store, or to drop what is there.
  late final String _appName;

  String get _stateKey => '$_appName/$measurementId/state';

  /// The queue, each event with the user it belongs to (`au`). Not the key of earlier versions, which do
  /// not know `au`: after a downgrade they would send the events of one user with another user's token.
  String get _queueKey => '$_appName/$measurementId/queue2';

  /// The queue as earlier versions stored it: read once, its events of a user not known, then removed.
  String get _legacyQueueKey => '$_appName/$measurementId/queue';

  static void _defaultWarning(AnalyticsWarning warning) => developer.log(
    warning.toString(),
    name: 'firebase_analytics_dart',
    level: 900,
  );

  // ---------------------------------------------------------------------------------------------------------
  // Events

  /// Logs the event [name] with [parameters].
  ///
  /// [name] has 1 to 40 letters, digits or underscores and starts with a letter; it is not one of the names
  /// the Measurement Protocol reserves (`first_open`, `session_start`, `screen_view` and others) and does not
  /// start with `firebase_`, `google_`, `ga_` or `_`. Parameter values are `String` (at most 100 characters),
  /// `int`, `double` or `bool` (sent as `1` or `0`); a null value leaves the parameter out. `items` is a list
  /// of maps, as in GA4's e-commerce events. An event carries at most [AnalyticsLimits.maxParametersPerEvent]
  /// (23) parameters, default parameters included: the client adds `session_id` and `engagement_time_msec`,
  /// which brings a request to the protocol's 25.
  ///
  /// Throws a [FirebaseAnalyticsException] when a rule is broken; nothing is queued then. While collection is
  /// disabled or analytics storage is denied, a valid event is dropped.
  ///
  /// The event belongs to the Firebase user signed in when this is called, not when it is stored: the returned
  /// future need not be awaited before a sign-in. [user] is for integrations ([AnalyticsEventUser]).
  Future<void> logEvent({
    required String name,
    Map<String, Object?>? parameters,
    AnalyticsEventUser? user,
  }) async {
    // Before anything that could let a sign-in in between.
    final AnalyticsEventUser caller = user ?? _eventUser;
    checkEventName(name);
    final Map<String, Object> checked = normalizeParameters(
      parameters ?? const <String, Object?>{},
    );
    return _locked(() async {
      _noteUser(caller);
      if (!_collecting) {
        return;
      }
      final Map<String, Object> merged = <String, Object>{
        ..._state.defaultParameters,
        ...checked,
      };
      checkParameterCount(merged.length);
      final DateTime now = _clock();
      final int nowMicros = now.microsecondsSinceEpoch;
      final int? last = _state.lastEventMicros;
      final bool newSession =
          _state.sessionId == null ||
          last == null ||
          (nowMicros - last).abs() > options.sessionTimeout.inMicroseconds;
      final int sessionId = newSession
          ? max(now.millisecondsSinceEpoch ~/ 1000, (_state.sessionId ?? 0) + 1)
          : _state.sessionId!;
      final int previousCount = _state.sessionCount;
      final int sessionCount = newSession
          ? min(previousCount + 1, maxSessionCount)
          : max(previousCount, 1);
      final int engagementMs = _engagementMs(now, peek: true);
      // A new session counts, of the engagement of its first event, only the part since the app last
      // started or resumed, when that came after the previous event: the rest was spent in the session
      // that ended. A session whose progress is not known stays so.
      final SessionEngagement? engagement = newSession
          ? const SessionEngagement().after(
              name,
              min(_engagementSinceResume(now, last), engagementMs),
            )
          : _state.engagement?.after(name, engagementMs);
      final String clientId = await _clientId();
      final QueuedEvent event = QueuedEvent(
        name: name,
        client: clientId,
        parameters: <String, Object>{
          ...merged,
          'session_id': sessionId,
          'engagement_time_msec': engagementMs,
        },
        timestampMicros: nowMicros,
        context: _context(),
        user: caller.uid,
        session: SessionFacts(
          number: sessionCount,
          sessionStart: newSession,
          firstVisit: newSession && previousCount == 0,
          engaged: engagement?.engaged,
        ),
      );
      if (encodedSize(_requestBody(clientId, <QueuedEvent>[event])) >=
          ProtocolLimits.maxBodyBytes) {
        throw analyticsException(
          AnalyticsErrorCode.eventTooLarge,
          'Event "$name" alone is larger than one request may be (${ProtocolLimits.maxBodyBytes} bytes).',
        );
      }
      _engagementMs(now, peek: false);
      _state
        ..sessionId = sessionId
        ..lastEventMicros = nowMicros
        ..sessionCount = sessionCount
        ..engagement = engagement;
      _enqueue(event);
      await _saveState();
      _scheduleSend();
    });
  }

  /// Logs a screen view as `page_view`, since the Measurement Protocol allows `screen_view` for app streams
  /// only: `page_title` is [screenName], `page_location` is `app://<app id>/<screenName>`, and [screenClass]
  /// goes in `screen_class`. [parameters] and [user] are as in [logEvent].
  Future<void> logScreenView({
    required String screenName,
    String? screenClass,
    Map<String, Object?>? parameters,
    AnalyticsEventUser? user,
  }) async {
    if (screenName.isEmpty ||
        measuredLength(screenName) > AnalyticsLimits.maxParameterValueLength) {
      throw analyticsException(
        AnalyticsErrorCode.invalidParameter,
        'The screen name must be 1 to ${AnalyticsLimits.maxParameterValueLength} characters, counted in its '
        'percent-encoded form.',
      );
    }
    return logEvent(
      name: 'page_view',
      parameters: <String, Object?>{
        ...?parameters,
        'page_title': screenName,
        'page_location':
            'app://${_sender.appId}/${Uri.encodeComponent(screenName)}',
        'screen_class': ?screenClass,
      },
      user: user,
    );
  }

  /// Sets parameters added to every event logged from now on; an event's own value of the same name wins.
  ///
  /// The entries of [parameters] are merged into the current defaults: a null value removes that default.
  /// Null clears them all. They follow the rules of [logEvent] and are kept in the store.
  Future<void> setDefaultEventParameters(
    Map<String, Object?>? parameters,
  ) async {
    final Map<String, Object> checked = normalizeParameters(
      parameters ?? const <String, Object?>{},
    );
    // Read now, like [checked]: the caller may change its map before this call comes to its turn.
    final bool clear = parameters == null;
    final List<String> removed = <String>[
      for (final MapEntry<String, Object?> entry
          in (parameters ?? const <String, Object?>{}).entries)
        if (entry.value == null) entry.key,
    ];
    return _locked(() async {
      _change(_unreadDefaults, (AnalyticsState state) {
        final Map<String, Object> next = clear
            ? <String, Object>{}
            : <String, Object>{...state.defaultParameters};
        removed.forEach(next.remove);
        next.addAll(checked);
        checkParameterCount(next.length);
        state.defaultParameters = next;
      }, _keepDefaults);
      await _saveState();
    });
  }

  // ---------------------------------------------------------------------------------------------------------
  // The user

  /// Sets the user id sent with events logged from now on; null clears it. Kept in the store.
  ///
  /// At most 256 characters, counted in its percent-encoded form. Do not use personal data such as an email
  /// address.
  Future<void> setUserId({String? id}) async {
    checkUserId(id);
    return _locked(() async {
      _state.userId = id;
      if (_keepsUnreadChanges) {
        _unreadUserIdSet = true;
        _unreadUserId = id;
      }
      await _saveState();
    });
  }

  /// Sets the user property [name] to [value] for events logged from now on; a null [value] removes it. Kept
  /// in the store.
  ///
  /// [name] has 1 to 24 letters, digits or underscores and starts with a letter; [value] has at most 36
  /// characters. A user has at most 25 properties.
  Future<void> setUserProperty({
    required String name,
    required String? value,
  }) async {
    checkUserProperty(name, value);
    return _locked(() async {
      _change(_unreadProperties, (AnalyticsState state) {
        if (value == null) {
          state.userProperties.remove(name);
          return;
        }
        if (!state.userProperties.containsKey(name) &&
            state.userProperties.length >= AnalyticsLimits.maxUserProperties) {
          throw analyticsException(
            AnalyticsErrorCode.tooManyUserProperties,
            'A user has at most ${AnalyticsLimits.maxUserProperties} properties; remove one before adding '
            '"$name".',
          );
        }
        state.userProperties[name] = value;
      }, _keepProperties);
      await _saveState();
    });
  }

  /// Sets the A/B testing experiment properties of the user: each name is `firebase_exp_` followed by the
  /// experiment id, each value the variant id, and a null value removes the property. Kept in the store and
  /// sent with the other user properties of later events.
  ///
  /// **For integrations, not for apps.** Remote Config's A/B testing hand-off calls it on an activate that
  /// changes the template, then logs `set_firebase_experiment_state`, as the Firebase JS SDK does. These
  /// names break two rules [setUserProperty] enforces (the `firebase_` prefix and the 24-character limit),
  /// and whether a GA4 web stream keeps them is not verified.
  ///
  /// Names match `firebase_exp_[A-Za-z0-9_]{1,24}`; values have 1 to 36 characters. The properties count
  /// toward the limit of 25 user properties. The whole map is checked before anything changes: a bad entry,
  /// or more properties than the limit allows, throws [FirebaseAnalyticsException] and changes nothing.
  // Source: docs/analytics_protocol.md, section 10.
  Future<void> setExperimentProperties(Map<String, String?> properties) async {
    final Map<String, String?> copy = Map<String, String?>.of(properties);
    copy.forEach(checkExperimentProperty);
    return _locked(() async {
      _change(_unreadProperties, (AnalyticsState state) {
        final Map<String, String> next = Map<String, String>.of(
          state.userProperties,
        );
        copy.forEach((String name, String? value) {
          if (value == null) {
            next.remove(name);
          } else {
            next[name] = value;
          }
        });
        if (next.length > AnalyticsLimits.maxUserProperties &&
            next.length > state.userProperties.length) {
          throw analyticsException(
            AnalyticsErrorCode.tooManyUserProperties,
            'A user has at most ${AnalyticsLimits.maxUserProperties} properties; these experiment '
            'properties would make ${next.length}.',
          );
        }
        state.userProperties
          ..clear()
          ..addAll(next);
      }, _keepProperties);
      await _saveState();
    });
  }

  // ---------------------------------------------------------------------------------------------------------
  // Consent and collection

  /// Sets consent; a null argument leaves that consent as it is. Kept in the store. [getConsent] reads it
  /// back.
  ///
  /// Each event keeps the advertising consents in force when it was logged, and is sent with them, also when
  /// they change before the event leaves. How they are sent depends on the transport:
  ///
  /// - [adUserData] and [adPersonalization]: over [AnalyticsTransport.relay] and
  ///   [AnalyticsTransport.direct], the `consent` field of the request. Until one of them is set, no
  ///   `consent` is sent and Google Analytics keeps what it has for the client. Over
  ///   [AnalyticsTransport.gtag], `gcd`, `npa` (from [adPersonalization]) and `dma_cps`, as gtag.js sends
  ///   them.
  /// - [analyticsStorage]: while [ConsentStatus.denied], nothing is queued or sent, the queue is dropped, and
  ///   [appInstanceId] and [sessionId] are null, whatever the transport. The Measurement Protocol has no
  ///   field for it, and gtag's cookieless pings have no equivalent here. Over [AnalyticsTransport.gtag],
  ///   whether it was granted or never set goes in `gcd`.
  /// - [adStorage]: the Measurement Protocol has no field for it, so over [AnalyticsTransport.relay] and
  ///   [AnalyticsTransport.direct] it is kept and changes nothing. Over [AnalyticsTransport.gtag] it goes in
  ///   `gcs` and `gcd`. The client collects no advertising identifier either way.
  ///
  /// While the stored state could not be read ([StoreReadFailed]), this reads it again first and, when that
  /// works, changes the stored consent. When it still fails, only a call with [analyticsStorage] is the
  /// user's choice about collection: it writes a new state over the unread one, with the collection switch
  /// **off** (the unread switch may have been off), so `setAnalyticsCollectionEnabled(true)` is needed
  /// before anything is collected. A call without [analyticsStorage] then changes nothing in the store and
  /// collects nothing; its consents are kept for this run.
  Future<void> setConsent({
    ConsentStatus? adUserData,
    ConsentStatus? adPersonalization,
    ConsentStatus? analyticsStorage,
    ConsentStatus? adStorage,
  }) {
    return _locked(() async {
      final bool decided =
          !await _readAgain() &&
          analyticsStorage != null &&
          _decideUnread(collectionEnabled: false);
      final ConsentState given = ConsentState(
        adUserData: adUserData,
        adPersonalization: adPersonalization,
        analyticsStorage: analyticsStorage,
        adStorage: adStorage,
      );
      _state.consent = _withConsent(_state.consent, given);
      if (_keepsUnreadChanges) {
        _unreadConsent = _withConsent(
          _unreadConsent ?? const ConsentState(),
          given,
        );
      }
      if (decided || _state.consent.analyticsStorage == ConsentStatus.denied) {
        _dropQueue();
        await _saveQueueNow();
      }
      await _saveState();
    });
  }

  /// The consent as it stands: what [setConsent] set, kept across runs. A consent that was never set is
  /// null.
  Future<ConsentState> getConsent() => _locked(() async => _state.consent);

  /// Turns collection on or off, kept in the store. Turning it off drops the queued events and stops
  /// sending; events logged while it is off are dropped.
  ///
  /// This is the user's choice about collection. While the stored state could not be read
  /// ([StoreReadFailed]), it reads it again first and, when that still fails, writes a new state over the
  /// unread one: the stored client id, user id, user properties, default parameters and consents are then
  /// gone, also a stored denial of analytics storage.
  // Published API; batch B/C.
  // ignore: avoid_positional_boolean_parameters
  Future<void> setAnalyticsCollectionEnabled(bool enabled) {
    return _locked(() async {
      final bool decided =
          !await _readAgain() && _decideUnread(collectionEnabled: enabled);
      _state.collectionEnabled = enabled;
      if (decided || !enabled) {
        _dropQueue();
        await _saveQueueNow();
      }
      await _saveState();
    });
  }

  /// Starts over as a new installation: a new client id, no user id, no user properties, no session and no
  /// queued events. Default parameters, consent and the collection switch stay.
  ///
  /// A reset is not a choice about collection. While the stored state could not be read
  /// ([StoreReadFailed]), it reads it again first and, when that works, resets the stored state and keeps
  /// its switch and consent. When it still fails, it writes a new state over the unread one with collection
  /// **off**, since the unread switch may have been off: the old client id and user id do not come back,
  /// and nothing is collected until `setAnalyticsCollectionEnabled(true)`.
  ///
  /// Limit: the reset holds only while this client is the one user of its store. The queue is dropped and
  /// the new id written to the store, where another isolate or another process on the same directory, or
  /// another store object on the same storage, can undo it: when that one writes its own state afterwards,
  /// the earlier client id comes back at the next run. An event is still sent only under the client id it
  /// was logged under. See [AnalyticsStore].
  Future<void> resetAnalyticsData() {
    return _locked(() async {
      if (!await _readAgain()) {
        _decideUnread(collectionEnabled: false);
      }
      _state
        ..clientId = ClientIdentity.generate(_random, _clock())
        ..userId = null
        ..userProperties = <String, String>{}
        ..sessionId = null
        ..lastEventMicros = null
        ..sessionCount = 0
        ..engagement = null;
      // The queue first: after a crash between the two writes, the old user's events must not go out
      // under the new client id.
      _dropQueue();
      await _saveQueueNow();
      await _saveState();
    });
  }

  /// The client id of this installation, made on first use and kept in the store; null while analytics
  /// storage is denied, and while the stored state could not be read ([StoreReadFailed]): the stored id is
  /// not known then, and analytics storage may be denied in it.
  Future<String?> get appInstanceId => _locked(() async {
    if (_stateUnreadable ||
        _state.consent.analyticsStorage == ConsentStatus.denied) {
      return null;
    }
    return _clientId();
  });

  /// The id of the current session (its start time in Unix seconds); null when there is none, when it
  /// expired, while collection is disabled or while analytics storage is denied.
  Future<int?> get sessionId => _locked(() async {
    final int? id = _state.sessionId;
    final int? last = _state.lastEventMicros;
    if (!_collecting || id == null || last == null) {
      return null;
    }
    final int age = _clock().microsecondsSinceEpoch - last;
    return age.abs() > options.sessionTimeout.inMicroseconds ? null : id;
  });

  // ---------------------------------------------------------------------------------------------------------
  // Lifecycle

  /// Tells the client whether the app is in use: in the foreground and focused. Engagement time counts only
  /// while it is, and going inactive sends the queue. Without calls the app counts as active, which suits a
  /// command-line tool or a server. Does nothing once [close] was called, also while it is still sending, or
  /// once the app was deleted.
  // Published API; batch B/C.
  // ignore: avoid_positional_boolean_parameters
  void setAppActive(bool active) {
    if (_isClosedOrClose() || active == _active) {
      return;
    }
    final DateTime now = _clock();
    if (active) {
      _activeSince = now;
      _resumedAt = now;
    } else {
      final DateTime? since = _activeSince;
      if (since != null) {
        _engagedMicros += max(0, now.difference(since).inMicroseconds);
      }
      _activeSince = null;
      _lastStretchMicros = max(0, now.difference(_resumedAt).inMicroseconds);
      unawaited(flush().catchError((Object _) {}));
    }
    _active = active;
  }

  /// Sends every queued event now, without waiting for the batch delay or a retry, except those of another
  /// user than the one signed in (see the class). Completes when nothing is left to send or a request failed in a way worth retrying; the events of that request stay queued and are
  /// retried later with backoff. Never throws; does nothing once [close] was called, also while it is still
  /// sending, or once the app was deleted.
  Future<void> flush() async {
    if (_isClosedOrClose()) {
      return;
    }
    await _flush();
  }

  Future<void> _flush() async {
    _batchTimer?.cancel();
    _batchTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    for (final _Aside aside in _aside.values) {
      aside.stop();
    }
    await _send();
    await _locked(_saveQueueNow, allowClosed: true);
  }

  /// Whether [close] was called or the app was deleted (which closes the instance). Reading it has no effect.
  bool get isClosed => _closing != null || _isAppDeleted;

  /// Sends what is queued, as [flush] does, saves the state and releases the HTTP client. Calls made before
  /// it complete. Calls made once it is called, also while it is still sending, throw a [StateError]; [flush]
  /// and [setAppActive] do nothing then. Calling it again only
  /// waits for the first call, except that a call with [flush] or [keepUnsent] false drops the queue, from
  /// the store too, when the calls before kept it. It runs by itself when the app is deleted: with [flush]
  /// and [keepUnsent], but with [flush] false when the app outlived its host (`FirebaseApp.outlivedHost`), as
  /// the next app of the name may have another user.
  ///
  /// The events of another user than the one signed in are not sent; they are kept or dropped with the rest.
  ///
  /// Await it before the next client on the same store is used. While a request of this close is in the air,
  /// its events are still in the store: a next client that starts then reads them and sends them too, so
  /// they are delivered twice (under the same client id, each with its own user's token). The same holds
  /// when the app is deleted with a request in the air and the next client starts at once.
  ///
  /// A call that drops the queue fails with a [FirebaseAnalyticsException] of
  /// [AnalyticsErrorCode.queueNotDropped] when the store refused it, or when another client has read the
  /// queue already; the client is closed nevertheless. When the store refused it, such a call again retries;
  /// when another client has the queue, drop it there with `close(flush: false)` on that client. Until the store
  /// has taken it, the clients on the same store object in this process do not read the queue, and remove it with
  /// their next save; after a restart, or through another store object on the same directory, the program reads
  /// it again (the events still go for their own user only).
  ///
  /// With [flush] false nothing more is sent: the queued events are dropped, from the store too (kept there,
  /// the next instance on the store would send them), and a request whose tokens are being read does not
  /// leave. A request already on its way is not called back. The rest of the state is saved. For a caller
  /// that knows the events no longer belong to the user the app's providers now answer for.
  ///
  /// A client that another, in use, keeps out ([AnalyticsErrorCode.clientInUse]) neither reads, writes nor
  /// removes the queue: its close completes, and one that was to drop the queue fails as above. The client
  /// after this one reads the store only when the calls made before this close have written.
  ///
  /// With [keepUnsent] false the queue is sent as with [flush], and what the sending did not deliver (a
  /// request that failed) is dropped the same way instead of being kept for the next instance on the store.
  /// For a caller whose next instance may serve another user.
  Future<void> close({bool flush = true, bool keepUnsent = true}) {
    final bool drops = !flush || !keepUnsent;
    final Future<void>? running = _closing;
    if (running == null) {
      _closeDrops = drops;
      return _closing = _close(flush: flush, keepUnsent: keepUnsent);
    }
    if (!drops || (_closeDrops && !_closeDropFailed)) {
      return running;
    }
    // The client closed by itself before (its app was deleted) and kept the queue, or could not drop it.
    _closeDrops = true;
    _closeDropFailed = false;
    return _closing = _dropAfter(running);
  }

  Future<void> _dropAfter(Future<void> running) async {
    // Now, not after [running]: a request that has not left yet must not.
    await _locked(
      () async {
        // A client that read nothing takes the queue when no client in use or created later has it.
        if (_loading == null) {
          await _take();
        }
        // What an earlier call dropped stays dropped when another client took over since. No await between
        // the answer and the drop: a client that waits for this one takes the queue then.
        _closeDropOwned = _ownsStored || _closeDropOwned;
        _dropQueue();
        await _saveQueueNow();
        _queueSaveTimer?.cancel();
      },
      allowClosed: true,
      load: false,
    );
    try {
      await running;
    } on Object {
      // An earlier drop that failed; this one says how it went.
    }
    _checkDropped();
  }

  /// Throws when the stored queue may still hold the events that [close] was asked to drop.
  void _checkDropped() {
    // A client that read the queue after the drop saw it, and finishes it; one before has the events.
    if (!_closeDropOwned || (_ownsStored && _dropStored)) {
      _closeDropFailed = true;
      throw analyticsException(
        AnalyticsErrorCode.queueNotDropped,
        _closeDropOwned
            ? 'The queued events could not be removed from the store. Until they are, no client on this store '
                  'object reads them; call close again to retry.'
            : 'The queued events were not dropped: another client has the stored queue. They stay with that '
                  'client; drop them there, with close(flush: false) on it.',
      );
    }
  }

  /// Whether this client may take the stored queue from [owner]: never from a client that is in use, and a
  /// client that is closing only from one created before it.
  bool _mayTake(_StoreClaim? owner) =>
      owner == null ||
      identical(owner, _claim) ||
      (owner.dead && (!isClosed || owner.epoch < _claim.epoch));

  /// Makes this client the owner of the stored queue when it may be ([_mayTake]), and says whether it is.
  ///
  /// From a client that is over, only once the calls made on it before its close have run: their writes
  /// (an opt-out, a reset) are then in [_StoredQueue.settled], which the taker waits for before it reads,
  /// and are not skipped as those of a client that another took over from.
  Future<bool> _take() async {
    _StoreClaim? waited;
    while (true) {
      final _StoreClaim? owner = _stored.owner;
      if (!_mayTake(owner)) {
        return false;
      }
      if (owner == null ||
          identical(owner, _claim) ||
          identical(owner, waited)) {
        break;
      }
      await owner.released;
      // Asked again: another client may have taken it meanwhile, or this one was closed.
      waited = owner;
    }
    _stored.owner = _claim;
    return true;
  }

  /// Whether this client is closed or closing, and another has the stored queue: it writes nothing more.
  bool get _superseded => isClosed && !_ownsStored;

  Future<void> _close({required bool flush, required bool keepUnsent}) async {
    // Not awaited: cancelling a broadcast subscription takes effect at once.
    unawaited(_appDeleted.cancel());
    _letGo.detach(this);
    // The calls made before this one are not over yet. The next client waits for them before it takes the
    // queue ([_take]), so that what they write (an opt-out, a reset) is stored and is what it reads.
    _claim
      ..released = _tail
      ..dead = true;
    if (flush) {
      // A client that read nothing yet reads the queue to send it, but [_load] does not take it from a client
      // that is in use or was created later.
      await _flush();
    }
    await _locked(
      () async {
        _closed = true;
        if (!flush || !keepUnsent) {
          // A client that read nothing takes the queue when no client in use or created later has it.
          if (_loading == null) {
            await _take();
          }
          // Whether this client may drop the stored queue: it read it last. No await between the answer and
          // the drop: a client that waits for this one takes the queue then, and the drop would leave no
          // mark and write nothing while the close reports it done. A request between its tokens and the
          // wire asks stillWanted, which sees the new generation.
          _closeDropOwned = _ownsStored;
          _dropQueue();
        }
        _batchTimer?.cancel();
        _retryTimer?.cancel();
        for (final _Aside aside in _aside.values) {
          aside.stop();
        }
        _queueSaveTimer?.cancel();
        await _saveQueueNow();
        _queueSaveTimer?.cancel();
        _sender.close();
      },
      allowClosed: true,
      load: false,
    );
    if (!flush || !keepUnsent) {
      _checkDropped();
    }
  }

  // ---------------------------------------------------------------------------------------------------------
  // Internals

  bool get _collecting =>
      !_stateUnreadable &&
      (_state.collectionEnabled ?? options.collectionEnabledByDefault) &&
      _state.consent.analyticsStorage != ConsentStatus.denied;

  bool get _isAppDeleted {
    try {
      app.name;
      return false;
    } on StateError {
      return true;
    }
  }

  /// [isClosed], and when the app was deleted but its event has not arrived yet, closes the instance now, so
  /// that a call made in between already finds it closed.
  bool _isClosedOrClose() {
    if (_closing != null) {
      return true;
    }
    if (_isAppDeleted) {
      _closeQuietly();
      return true;
    }
    return false;
  }

  void _closeQuietly() {
    close(flush: !app.outlivedHost).catchError((Object error) {
      _warn(SendingStopped(error.runtimeType));
    });
  }

  /// Runs [action] after every earlier action, with the stored state loaded. Unless [allowClosed], it fails
  /// with a [StateError] when called after [close].
  Future<T> _locked<T>(
    Future<T> Function() action, {
    bool allowClosed = false,
    bool load = true,
  }) {
    if (!allowClosed && _isClosedOrClose()) {
      return Future<T>.error(StateError('This FirebaseAnalytics was closed.'));
    }
    final Future<T> result = _tail.then((_) async {
      if (load) {
        await (_loading ??= _load());
        if (_refused) {
          // The next call asks again: the other client may be closed by then.
          _loading = null;
        }
      }
      if ((_closed || _superseded) && !allowClosed) {
        throw StateError('This FirebaseAnalytics was closed.');
      }
      if (load && _refused && !allowClosed) {
        throw analyticsException(
          AnalyticsErrorCode.clientInUse,
          'Another FirebaseAnalytics client is in use for this app, measurement id and store. Only one at a '
          'time reads and writes the stored queue: close the other one first, or give this one another store.',
        );
      }
      return action();
    });
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _load() async {
    if (!await _take()) {
      // Another client is in use on this queue; or a call made before the close comes to its turn when a
      // later client has the store. Nothing is read, and nothing is written: not the state either
      // (unreadable: [_saveState] then writes nothing, and nothing is collected; see there).
      _stateUnreadable = true;
      _state = AnalyticsState();
      _refused = !isClosed;
      return;
    }
    _refused = false;
    _stateUnreadable = false;
    // Before the first read: from here on the client before writes nothing more, and what it is writing lands
    // before this one reads.
    await _stored.settled;
    // Twice: a read that fails once (a file another program holds for a moment) does not cost the run.
    if (!await _readState(attempts: 2)) {
      _state = AnalyticsState();
    }
    await _loadQueue();
  }

  /// Reads the stored state into [_state], at most [attempts] times; false when it cannot be read, which
  /// [_stateUnreadable] and [_stateReadFailed] then say, and a [StoreReadFailed] reports. [_state] is then
  /// left as it is.
  Future<bool> _readState({required int attempts}) async {
    final DateTime now = _clock();
    Type? readError;
    for (int attempt = 0; attempt < attempts; attempt++) {
      readError = null;
      AnalyticsState? state;
      try {
        state = AnalyticsState.decode(await store.read(_stateKey), _warn, now);
      } on Object catch (error) {
        readError = error.runtimeType;
      }
      if (state != null) {
        _state = state;
        _stateUnreadable = false;
        _stateReadFailed = false;
        return true;
      }
    }
    _stateUnreadable = true;
    _stateReadFailed = true;
    _warn(StoreReadFailed(item: StoredItem.state, errorType: readError));
    return false;
  }

  /// Whether the stored state is known. When the load could not read it, reads it once more: when that
  /// works, what the app changed meanwhile is applied to it and the stored queue is read under it.
  Future<bool> _readAgain() async {
    if (!_stateUnreadable) {
      return true;
    }
    if (!_stateReadFailed || !await _readState(attempts: 1)) {
      return false;
    }
    if (_unreadConsent case final ConsentState consent?) {
      _state.consent = _withConsent(_state.consent, consent);
    }
    if (_unreadUserIdSet) {
      _state.userId = _unreadUserId;
    }
    // The three touch different parts of the state: only the order within each list matters.
    for (final void Function(AnalyticsState) change
        in _unreadProperties.followedBy(_unreadDefaults)) {
      try {
        change(_state);
      } on FirebaseAnalyticsException {
        // A limit the stored state leaves no room for; the stored values stay.
      }
    }
    _forgetUnreadChanges();
    // Nothing was queued while the state was unread; what the load read was read against no client id.
    _queue.clear();
    await _loadQueue();
    return true;
  }

  /// The app made a choice that may be written over a state that still cannot be read: from here on the
  /// state in memory is the state, with the collection switch at [collectionEnabled]. Does nothing when
  /// the state is known, or unread because another client owns the store.
  ///
  /// True when it did: the caller then drops the queue, since the stored events belong to a client id
  /// nobody can read.
  bool _decideUnread({required bool collectionEnabled}) {
    if (!_stateUnreadable || !_stateReadFailed) {
      return false;
    }
    _stateUnreadable = false;
    _stateReadFailed = false;
    _forgetUnreadChanges();
    _state.collectionEnabled = collectionEnabled;
    return true;
  }

  /// Whether what the app changes now is also kept for the state a later read may find ([_readAgain]).
  bool get _keepsUnreadChanges => _stateUnreadable && _stateReadFailed;

  void _forgetUnreadChanges() {
    _unreadConsent = null;
    _unreadUserIdSet = false;
    _unreadUserId = null;
    _unreadProperties.clear();
    _unreadDefaults.clear();
  }

  /// [consent] with the consents of [given] that are set.
  static ConsentState _withConsent(ConsentState consent, ConsentState given) =>
      consent.copyWith(
        adUserData: given.adUserData,
        adPersonalization: given.adPersonalization,
        analyticsStorage: given.analyticsStorage,
        adStorage: given.adStorage,
      );

  /// Applies [change] to the state. While the stored state is unread, [change] is also kept in [kept]
  /// (the list of the part of the state it changes), for the state a later read may find ([_readAgain]).
  ///
  /// A list is never cut from its start: that would bring back a stored value the app removed. Once it
  /// is full, its changes become the one [whole] makes, which puts the values of this run in place of the
  /// stored ones; later changes follow it.
  void _change(
    List<void Function(AnalyticsState)> kept,
    void Function(AnalyticsState) change,
    void Function(AnalyticsState) Function() whole,
  ) {
    change(_state);
    if (!_keepsUnreadChanges) {
      return;
    }
    if (kept.length < _maxUnreadChanges) {
      kept.add(change);
      return;
    }
    final void Function(AnalyticsState) all = whole();
    kept
      ..clear()
      ..add(all);
  }

  /// A change that puts the user properties as they are now in place of those of a state.
  void Function(AnalyticsState) _keepProperties() {
    final Map<String, String> mine = Map<String, String>.of(
      _state.userProperties,
    );
    return (AnalyticsState state) => state.userProperties
      ..clear()
      ..addAll(mine);
  }

  /// A change that puts the default parameters as they are now in place of those of a state.
  void Function(AnalyticsState) _keepDefaults() {
    final Map<String, Object> mine = Map<String, Object>.of(
      _state.defaultParameters,
    );
    return (AnalyticsState state) =>
        state.defaultParameters = Map<String, Object>.of(mine);
  }

  /// The second part of a load: the stored queue, read under the client id of [_state].
  Future<void> _loadQueue() async {
    final DateTime now = _clock();
    if (_stored.dropped.isNotEmpty) {
      // A drop that could not be written: its events are not read, and the next save removes them.
      _dropStored = true;
      _markQueueDirty();
    }
    final List<QueuedEvent> legacy = await _readQueue(
      _legacyQueueKey,
      now,
      readUser: false,
    );
    if (_legacyQueueRead) {
      _markQueueDirty();
    }
    final List<QueuedEvent> current = await _readQueue(
      _queueKey,
      now,
      readUser: true,
    );
    // An event is sent only under the client id it was logged under. One that names another id (a reset
    // whose drop another writer undid, another isolate on the same store), or none (the queue of an earlier
    // version, which is all of the legacy key; a state that is gone), is dropped: nobody can say whose it was.
    final int stored = legacy.length + current.length;
    final String? clientId = _state.clientId;
    current.removeWhere(
      (QueuedEvent e) => e.client == null || e.client != clientId,
    );
    if (stored != current.length) {
      _warn(StoredEventsDropped(stored - current.length));
      _markQueueDirty();
    }
    _queue.addAll(current);
    while (_queue.length > options.maxQueuedEvents) {
      _queue.removeAt(0);
    }
    if (!_collecting && _queue.isNotEmpty) {
      _queue.clear();
      _markQueueDirty();
    }
    if (_queue.isNotEmpty) {
      _scheduleSend();
    }
  }

  /// The events stored under [key]; [readUser] reads the user of each.
  Future<List<QueuedEvent>> _readQueue(
    String key,
    DateTime now, {
    required bool readUser,
  }) async {
    final List<QueuedEvent> events = <QueuedEvent>[];
    if (_stored.dropped.contains(key)) {
      return events;
    }
    String? text;
    try {
      text = await store.read(key);
    } on Object catch (error) {
      _warn(
        StoreReadFailed(item: StoredItem.queue, errorType: error.runtimeType),
      );
    }
    if (text == null) {
      return events;
    }
    if (!readUser) {
      _legacyQueueRead = true;
    }
    int dropped = 0;
    try {
      final Object? json = jsonDecode(text);
      if (json is List) {
        for (final Object? item in json) {
          final QueuedEvent? event = QueuedEvent.fromJson(
            item,
            now,
            readUser: readUser,
          );
          if (event == null) {
            dropped++;
          } else {
            events.add(event);
          }
        }
      } else {
        dropped++;
      }
    } on FormatException {
      dropped++;
    }
    if (dropped > 0) {
      _warn(StoredEventsDropped(dropped));
    }
    return events;
  }

  Future<String> _clientId() async {
    final String? existing = _state.clientId;
    if (existing != null) {
      return existing;
    }
    final String created = ClientIdentity.generate(_random, _clock());
    _state.clientId = created;
    await _saveState();
    return created;
  }

  /// The user signed in now (see [QueuedEvent.user]): the uid of the client's provider, an empty string when
  /// nobody is signed in or there is no provider, null when the provider throws ([UserUnreadable]).
  ///
  /// A provider with users must answer the uid of the user whose token it gives: one that answers null
  /// while it gives a token has its events sent as those of nobody, without the token.
  String? _currentUser() {
    final AnalyticsEventUser user = _eventUser;
    _noteUser(user);
    return user.uid;
  }

  void _noteUser(AnalyticsEventUser user) {
    final Type? error = user.errorType;
    if (error != null && !_userUnreadableReported) {
      _warn(UserUnreadable(error));
    }
    _userUnreadableReported = error != null;
  }

  /// The user whose token a request of [event] carries: its uid, or an empty string for none (the events
  /// of nobody, or of a user not known).
  static String _tokenUserOf(QueuedEvent event) => event.user ?? '';

  /// Which queued events can be sent now. Over a transport that carries ID tokens, those of nobody (or of a
  /// user not known), without a token, and those of the user signed in; those of another user wait until
  /// that user signs in again or they expire. Over another transport, all.
  bool Function(QueuedEvent) _sendableNow() {
    if (!_sender.carriesIdToken) {
      return (QueuedEvent _) => true;
    }
    final String? signedIn = _currentUser();
    return (QueuedEvent event) {
      final String user = _tokenUserOf(event);
      return user.isEmpty || user == signedIn;
    };
  }

  EventContext _context() => EventContext(
    userId: _state.userId,
    userProperties: Map<String, String>.unmodifiable(_state.userProperties),
    consent: _state.consent.toRequest(),
    adStorage: _state.consent.adStorage,
  );

  /// The engagement since the previous event, in milliseconds: the time the app was active, at least 1 and
  /// at most the session timeout. With [peek] false the count starts again from [now].
  int _engagementMs(DateTime now, {required bool peek}) {
    final DateTime? since = _activeSince;
    final int micros =
        _engagedMicros +
        (since == null ? 0 : max(0, now.difference(since).inMicroseconds));
    if (!peek) {
      _engagedMicros = 0;
      if (_active) {
        _activeSince = now;
      }
    }
    return min(max(micros ~/ 1000, 1), options.sessionTimeout.inMilliseconds);
  }

  /// The engagement, in milliseconds, since the client was created or the app last became active, when
  /// that was after [lastEventMicros] (the previous event, null when there was none); 0 otherwise. While the
  /// app is inactive it is the time from then until the app went inactive.
  int _engagementSinceResume(DateTime now, int? lastEventMicros) {
    if (lastEventMicros != null &&
        _resumedAt.microsecondsSinceEpoch <= lastEventMicros) {
      return 0;
    }
    final int micros = _active
        ? max(0, now.difference(_resumedAt).inMicroseconds)
        : _lastStretchMicros;
    return micros ~/ 1000;
  }

  void _enqueue(QueuedEvent event) {
    _queue.add(event);
    if (_queue.length > options.maxQueuedEvents) {
      _queue.removeAt(0);
      if (!_warnedQueueFull) {
        _warnedQueueFull = true;
        _warn(QueueOverflow(options.maxQueuedEvents));
      }
    }
    _markQueueDirty();
  }

  void _dropQueue() {
    _queue.clear();
    _queueGeneration++;
    _batchTimer?.cancel();
    _batchTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _failures = 0;
    for (final _Aside aside in _aside.values) {
      aside.stop();
    }
    _aside.clear();
    if (_ownsStored) {
      _dropStored = true;
      _stored.dropped.addAll(<String>[_queueKey, _legacyQueueKey]);
    }
    _markQueueDirty();
  }

  void _markQueueDirty() {
    _queueDirty = true;
    _queueSaveTimer ??= Timer(_queueSaveDelay, () {
      _queueSaveTimer = null;
      unawaited(_locked(_saveQueueNow, allowClosed: true).catchError((_) {}));
    });
  }

  Future<void> _saveQueueNow() async {
    if (!_queueDirty) {
      return;
    }
    // An unreadable state is left as it is, and so is the queue, unless it was dropped.
    if (_stateUnreadable && !_dropStored) {
      return;
    }
    _queueDirty = false;
    if (!_ownsStored) {
      if (!isClosed && !_warnedNotOwner) {
        _warnedNotOwner = true;
        _warn(
          const StoreWriteFailed(item: StoredItem.queue, errorType: StateError),
        );
      }
      return;
    }
    final String? text = _queue.isEmpty
        ? null
        : jsonEncode(<Object>[for (final QueuedEvent e in _queue) e.toJson()]);
    final bool dropStored = _dropStored;
    final bool legacyRead = _legacyQueueRead;
    // Both keys as one: a client that takes over reads neither or both as this one leaves them.
    final bool saved = await _stored.write(() async {
      final bool saved = await _writeQueue(_queueKey, text);
      if (dropStored || (saved && legacyRead)) {
        // After the new key: a crash in between leaves both, and the next run reads both.
        return await _writeQueue(_legacyQueueKey, null) && saved;
      }
      return saved;
    });
    if (saved) {
      _legacyQueueRead = false;
      _dropStored = false;
    } else {
      _queueDirty = true;
    }
  }

  /// Only from [_saveQueueNow], in the order of [_StoredQueue.write].
  Future<bool> _writeQueue(String key, String? text) async {
    try {
      await store.write(key, text);
      _stored.dropped.remove(key);
      return true;
    } on Object catch (error) {
      _warn(
        StoreWriteFailed(item: StoredItem.queue, errorType: error.runtimeType),
      );
      return false;
    }
  }

  Future<void> _saveState() async {
    // A client that does not own the stored queue writes no state: it would write over the owner's (an
    // opt-out, a reset). Defence in depth, twice: [_locked] already refuses the calls of such a client
    // before they come here, and a load that was refused marks the state unreadable. No path that reaches
    // this line with either set for that reason is known, so no test fails without them
    // (test/queue_ownership_test.dart pins the outcome: the owner's state stays as it was).
    if (_stateUnreadable || _superseded) {
      return;
    }
    final String text = _state.encode();
    await _stored.write(() async {
      try {
        await store.write(_stateKey, text);
      } on Object catch (error) {
        _warn(
          StoreWriteFailed(
            item: StoredItem.state,
            errorType: error.runtimeType,
          ),
        );
      }
      return true;
    });
  }

  void _scheduleSend() {
    if (_closed || _retryTimer != null) {
      return;
    }
    if (_queue.where(_sendableNow()).where(_isNotAside).length >=
        ProtocolLimits.maxEventsPerRequest) {
      _batchTimer?.cancel();
      _batchTimer = null;
      unawaited(_send());
      return;
    }
    _batchTimer ??= Timer(options.batchDelay, () {
      _batchTimer = null;
      unawaited(_send());
    });
  }

  /// Sends batches until the queue is empty or a request fails in a way worth retrying; a failure schedules
  /// the next attempt with exponential backoff and jitter.
  Future<void> _send() {
    final Future<void>? running = _sending;
    if (running != null) {
      _sendAgain = true;
      return running;
    }
    final Future<void> run = _sendLoop()
        .catchError((Object error) {
          // Sends run from timers; nothing may escape as an unhandled error.
          _warn(SendingStopped(error.runtimeType));
        })
        .whenComplete(() => _sending = null);
    _sending = run;
    return run;
  }

  Future<void> _sendLoop() async {
    do {
      _sendAgain = false;
      while (true) {
        final _Batch? batch = await _locked(_nextBatch, allowClosed: true);
        if (batch == null) {
          break;
        }
        // The transport may need more than one request for a batch; each request's events leave the queue
        // once it is delivered, and the first that fails stops the rest.
        final EncodedBatch encoded = _sender.requests(batch.outgoing);
        if (encoded.dropped.isNotEmpty) {
          // Events that no request can carry (too large, or an encoding that throws) leave the queue now,
          // so they cannot hold back the events behind them.
          await _locked(() async {
            if (batch.generation != _queueGeneration) {
              return;
            }
            for (final DroppedEvent dropped in encoded.dropped) {
              if (_queue.remove(dropped.event)) {
                _warn(dropped.warning);
              }
            }
            _markQueueDirty();
          }, allowClosed: true);
        }
        for (final OutgoingRequest request in encoded.requests) {
          bool otherUser = false;
          final SendOutcome outcome = await _sender.send(
            request,
            // Asked just before the request leaves, after the tokens were read: a switch turned off, a
            // consent denied, a queue dropped or a close meanwhile stops it, and so does a token that is not
            // that of the batch's user.
            stillWanted: (String? tokenUser) => _locked(() async {
              if (_closed ||
                  !_collecting ||
                  batch.generation != _queueGeneration) {
                return false;
              }
              if (batch.outgoing.withIdToken &&
                  !_mayCarry(batch.user, tokenUser)) {
                otherUser = true;
                if (_currentUser() == batch.user) {
                  _warn(const IdTokenOfAnotherUser());
                }
                return false;
              }
              return true;
            }, allowClosed: true),
          );
          final bool keepGoing = await _locked(() async {
            if (outcome == SendOutcome.skipped && !otherUser) {
              return false;
            }
            if (_sender.carriesIdToken &&
                (otherUser || outcome == SendOutcome.refused)) {
              // Of this user alone: a relay that wants a user refuses the events of nobody, and a token that
              // is not this user's says nothing about the others.
              _setAside(batch);
              return true;
            }
            if (otherUser ||
                outcome == SendOutcome.retry ||
                outcome == SendOutcome.refused) {
              _failures++;
              if (!_closed) {
                _scheduleRetry();
              }
              return false;
            }
            _aside.remove(batch.user)?.stop();
            _failures = 0;
            if (batch.generation == _queueGeneration) {
              for (final QueuedEvent event in request.events) {
                _queue.remove(event);
              }
              _markQueueDirty();
            }
            return true;
          }, allowClosed: true);
          if (!keepGoing) {
            return;
          }
        }
      }
    } while (_sendAgain);
  }

  /// Whether a request of the events of [user] may leave now, with the ID token of [tokenUser]: [user] is
  /// still signed in, and the token, when one could be read, was [user]'s at once after it was read (A, then
  /// B, then A again does not send A's events with B's token).
  bool _mayCarry(String user, String? tokenUser) =>
      _currentUser() == user &&
      (tokenUser == TokenUser.none || tokenUser == user);

  void _scheduleRetry() {
    _retryTimer?.cancel();
    _retryTimer = Timer(_backoff(_failures), () {
      _retryTimer = null;
      unawaited(_send());
    });
  }

  /// Leaves the events of the user of [batch] out until their next attempt.
  void _setAside(_Batch batch) {
    if (batch.generation != _queueGeneration) {
      return;
    }
    final _Aside aside = _aside.putIfAbsent(batch.user, _Aside.new)
      ..stop()
      ..waiting = true;
    aside.attempts++;
    if (_closed) {
      return;
    }
    aside.timer = Timer(_backoff(aside.attempts), () {
      aside.stop();
      unawaited(_send());
    });
  }

  bool _isNotAside(QueuedEvent event) =>
      !_sender.carriesIdToken ||
      !(_aside[_tokenUserOf(event)]?.waiting ?? false);

  Duration _backoff(int failures) {
    final int exponent = min(max(failures - 1, 0), 16);
    final int ceiling = min(
      _maxRetry.inMilliseconds,
      _firstRetry.inMilliseconds * (1 << exponent),
    );
    // Half fixed, half random: spread retries without ever retrying at once.
    final int delay = ceiling ~/ 2 + _random.nextInt(ceiling ~/ 2 + 1);
    return Duration(milliseconds: delay);
  }

  /// The next request: the oldest events that share a user context, up to the event and size limits. Events
  /// too old to be dated correctly are dropped first.
  ///
  /// The events of a user set aside are left out.
  Future<_Batch?> _nextBatch() async {
    if (_closed || !_collecting) {
      return null;
    }
    final int oldest =
        _clock().microsecondsSinceEpoch - _sendableAge.inMicroseconds;
    final int before = _queue.length;
    _queue.removeWhere((QueuedEvent e) => e.timestampMicros < oldest);
    if (_queue.length != before) {
      _warn(EventsExpired(before - _queue.length));
      _markQueueDirty();
    }
    if (_queue.isEmpty) {
      return null;
    }
    final String clientId = await _clientId();
    // Over a transport that carries ID tokens, a request holds the events of one user.
    final bool perUser = _sender.carriesIdToken;
    final bool Function(QueuedEvent) isSendable = _sendableNow();
    final List<QueuedEvent> sendable = _queue.where(isSendable).toList();
    final int held = _queue.length - sendable.length;
    if (held > _heldReported) {
      _warn(EventsHeldForUser(held));
    }
    _heldReported = held;
    sendable.retainWhere(_isNotAside);
    // An event read from the store was never size-checked; one that cannot fit a request alone is dropped.
    while (sendable.isNotEmpty &&
        encodedSize(_requestBody(clientId, <QueuedEvent>[sendable.first])) >=
            ProtocolLimits.maxBodyBytes) {
      _queue.remove(sendable.removeAt(0));
      _markQueueDirty();
      _warn(const StoredEventTooLarge());
    }
    if (sendable.isEmpty) {
      return null;
    }
    final QueuedEvent first = sendable.first;
    final EventContext context = first.context;
    final String user = perUser ? _tokenUserOf(first) : '';
    final List<QueuedEvent> events = <QueuedEvent>[];
    final int baseSize = encodedSize(
      _requestBody(clientId, const <QueuedEvent>[], context),
    );
    int size = baseSize;
    for (final QueuedEvent event in sendable) {
      if (events.length == ProtocolLimits.maxEventsPerRequest ||
          event.context != context ||
          (perUser && _tokenUserOf(event) != user)) {
        break;
      }
      final int eventSize =
          encodedSize(event.toRequest()) + (events.isEmpty ? 0 : 1);
      if (events.isNotEmpty &&
          size + eventSize >= ProtocolLimits.maxBodyBytes) {
        break;
      }
      events.add(event);
      size += eventSize;
    }
    final List<int> body = utf8.encode(
      jsonEncode(_requestBody(clientId, events, context)),
    );
    return _Batch(
      OutgoingBatch(
        clientId: clientId,
        events: events,
        json: body,
        consent: _state.consent,
        withIdToken: user.isNotEmpty,
      ),
      _queueGeneration,
      user,
    );
  }

  Map<String, Object> _requestBody(
    String clientId,
    List<QueuedEvent> events, [
    EventContext? context,
  ]) {
    final EventContext ctx =
        context ?? (events.isEmpty ? _context() : events.first.context);
    return <String, Object>{
      ...ClientIdentity.bodyFields(clientId),
      'user_id': ?ctx.userId,
      if (ctx.userProperties.isNotEmpty)
        'user_properties': <String, Object>{
          for (final MapEntry<String, String> e in ctx.userProperties.entries)
            e.key: <String, String>{'value': e.value},
        },
      'consent': ?ctx.consent,
      'device': ?device?.toRequest(),
      'user_location': ?userLocation?.toRequest(),
      'events': <Object>[for (final QueuedEvent e in events) e.toRequest()],
    };
  }

  /// The number of events waiting to be sent.
  @visibleForTesting
  Future<int> get queuedEventCount => _locked(() async => _queue.length);
}

/// What the clients of this process know about one stored queue, per store object: kept in memory, so a drop
/// that the store refused still holds for the clients created later.
class _StoredQueue {
  _StoredQueue._();

  static final Expando<Map<String, _StoredQueue>> _ofStores =
      Expando<Map<String, _StoredQueue>>();

  static _StoredQueue of(AnalyticsStore store, String prefix) =>
      (_ofStores[store] ??= <String, _StoredQueue>{})[prefix] ??=
          _StoredQueue._();

  /// The claim of the client that read the queue last, which alone writes it. Not the client itself: this
  /// lives as long as the store.
  _StoreClaim? owner;

  int nextEpoch = 0;

  /// The writes asked for so far; completes when they have all landed or failed.
  Future<void> settled = Future<void>.value();

  /// Runs [action] after the writes before it. A client checks that it may write before it calls this, not
  /// after: one that takes over waits for [settled] before it reads.
  Future<bool> write(Future<bool> Function() action) {
    final Future<bool> result = settled.then((_) => action());
    settled = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// The keys whose content was dropped and is not yet overwritten or removed: nobody reads them.
  final Set<String> dropped = <String>{};
}

/// One client's right to a stored queue.
class _StoreClaim {
  _StoreClaim(this.epoch);

  /// Grows with each client created for the queue.
  final int epoch;

  /// Whether the client is closed or closing.
  bool dead = false;

  /// Completes when the calls made on the client before its close have run. Never fails.
  Future<void> released = Future<void>.value();
}

/// A user whose requests fail for a reason of their own.
class _Aside {
  int attempts = 0;

  /// Whether the next attempt is not due yet.
  bool waiting = false;
  Timer? timer;

  void stop() {
    waiting = false;
    timer?.cancel();
    timer = null;
  }
}

class _Batch {
  _Batch(this.outgoing, this.generation, this.user);

  final OutgoingBatch outgoing;
  final int generation;

  /// The user whose events the batch holds: a uid, or an empty string for those sent without a token.
  final String user;
}
