import 'dart:convert';
import 'dart:math';

import 'package:meta/meta.dart';

import 'client_identity.dart';
import 'consent.dart';
import 'validation.dart';
import 'warning.dart';

/// The state that survives a restart, except the queue.
@internal
class AnalyticsState {
  AnalyticsState({
    this.clientId,
    this.userId,
    Map<String, String>? userProperties,
    Map<String, Object>? defaultParameters,
    this.consent = const ConsentState(),
    this.collectionEnabled,
    this.sessionId,
    this.lastEventMicros,
    this.sessionCount = 0,
    this.engagement,
  }) : userProperties = userProperties ?? <String, String>{},
       defaultParameters = defaultParameters ?? <String, Object>{};

  String? clientId;
  String? userId;
  Map<String, String> userProperties;
  Map<String, Object> defaultParameters;
  ConsentState consent;

  /// The persisted collection switch; null means the constructor's default applies.
  bool? collectionEnabled;

  /// The id of the current session: its start time in Unix seconds.
  int? sessionId;

  /// The time of the last event logged, in Unix microseconds.
  int? lastEventMicros;

  /// The number of sessions this client started: 0 for a client that never logged an event, 1 during its
  /// first session. A state written before the field existed reads as 1 when it holds a session, 0
  /// otherwise, so an existing installation is never taken for a new one.
  int sessionCount;

  /// How far the current session has come towards being engaged; null when not known: a state written
  /// before the field existed, or one whose field could not be read. The events of such a session are sent
  /// as engaged, as they were before the client had a rule.
  SessionEngagement? engagement;

  String encode() => jsonEncode(<String, Object>{
    'v': 1,
    'clientId': ?clientId,
    'userId': ?userId,
    if (userProperties.isNotEmpty) 'userProperties': userProperties,
    if (defaultParameters.isNotEmpty) 'defaultParameters': defaultParameters,
    'consent': consent.toJson(),
    'collectionEnabled': ?collectionEnabled,
    'sessionId': ?sessionId,
    'lastEventMicros': ?lastEventMicros,
    if (sessionCount > 0) 'sessionCount': sessionCount,
    'engagement': ?engagement?.toJson(),
  });

  /// Reads a stored state, or returns null when it cannot be read at all, or when the collection switch or
  /// a consent is stored in a form that cannot be trusted: the caller must then not collect, since the user
  /// may have opted out (design rule 7, fail closed). The store is untrusted: any other field that does not
  /// pass the checks of the public methods is dropped, and [warn] is told. [now] bounds the stored times.
  static AnalyticsState? decode(
    String? text,
    void Function(AnalyticsWarning) warn,
    DateTime now,
  ) {
    if (text == null) {
      return AnalyticsState();
    }
    Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return null;
    }
    if (json is! Map) {
      return null;
    }
    final Object? enabled = json['collectionEnabled'];
    final Object? consent = json['consent'];
    if ((enabled != null && enabled is! bool) ||
        (consent != null && !isWellFormedConsent(consent))) {
      return null;
    }
    final AnalyticsState state = AnalyticsState();
    final Object? clientId = json['clientId'];
    if (clientId is String && ClientIdentity.isValid(clientId)) {
      state.clientId = clientId;
    } else if (clientId != null) {
      warn(const StoredStateRepaired(StoredStateField.clientId));
    }
    final Object? userId = json['userId'];
    if (userId is String) {
      try {
        checkUserId(userId);
        state.userId = userId;
      } on Object {
        warn(const StoredStateRepaired(StoredStateField.userId));
      }
    }
    final Object? properties = json['userProperties'];
    if (properties is Map) {
      properties.forEach((Object? name, Object? value) {
        if (name is String && value is String) {
          try {
            checkStoredUserProperty(name, value);
            state.userProperties[name] = value;
            return;
          } on Object {
            // Reported below.
          }
        }
        warn(const StoredStateRepaired(StoredStateField.userProperty));
      });
    }
    final Object? defaults = json['defaultParameters'];
    if (defaults is Map) {
      try {
        state.defaultParameters = normalizeParameters(
          defaults.cast<String, Object?>(),
        );
      } on Object {
        warn(const StoredStateRepaired(StoredStateField.defaultParameters));
      }
    }
    state.consent = consentFromJson(consent);
    if (enabled is bool) {
      state.collectionEnabled = enabled;
    }
    final Object? sessionId = json['sessionId'];
    final Object? last = json['lastEventMicros'];
    final int latestMicros = now.add(_clockSlack).microsecondsSinceEpoch;
    if (isStoredCount(sessionId, latestMicros ~/ 1000000) &&
        isStoredCount(last, latestMicros)) {
      state.sessionId = sessionId! as int;
      state.lastEventMicros = last! as int;
    } else if (sessionId != null || last != null) {
      warn(const StoredStateRepaired(StoredStateField.session));
    }
    final Object? count = json['sessionCount'];
    if (isStoredCount(count, maxSessionCount)) {
      state.sessionCount = count! as int;
    } else {
      if (count != null) {
        warn(const StoredStateRepaired(StoredStateField.session));
      }
      // Missing in a state written before the field existed: a stored session means the client is not new.
      state.sessionCount = sessionId != null ? 1 : 0;
    }
    final Object? engagement = json['engagement'];
    if (engagement != null) {
      state.engagement = SessionEngagement.fromJson(engagement);
      if (state.engagement == null) {
        warn(const StoredStateRepaired(StoredStateField.session));
      }
    }
    return state;
  }
}

/// What a request says about the user: the same for every event in it.
@internal
@immutable
class EventContext {
  const EventContext({
    this.userId,
    this.userProperties = const <String, String>{},
    this.consent,
    this.adStorage,
    this.knowsAdStorage = true,
  });

  final String? userId;
  final Map<String, String> userProperties;

  /// The `consent` field of a Measurement Protocol request (`ad_user_data`, `ad_personalization`): a
  /// consent missing from it was never set when the event was logged.
  final Map<String, String>? consent;

  /// The `ad_storage` consent when the event was logged; null when never set, or when not known (see
  /// [knowsAdStorage]). The Measurement Protocol has no field for it; the gtag encoding sends it in `gcs`
  /// and `gcd`.
  final ConsentStatus? adStorage;

  /// Whether [adStorage] was recorded: false for an event queued before the client kept it, for one queued
  /// by the first version of the gtag transport while `ad_storage` was never set (that version left `a` out
  /// then), or for one whose stored value could not be read. The gtag encoding then uses the consent in
  /// force when the batch is built.
  final bool knowsAdStorage;

  /// The stored form. `a` is `true`, `false`, or `null` for an `ad_storage` never set; it is left out only
  /// when [knowsAdStorage] is false, which is how an event queued by an earlier version reads.
  Map<String, Object?> toJson() => <String, Object?>{
    'u': ?userId,
    if (userProperties.isNotEmpty) 'p': userProperties,
    'c': ?consent,
    if (knowsAdStorage)
      'a': adStorage == null ? null : adStorage == ConsentStatus.granted,
  };

  static EventContext? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final Object? userId = json['u'];
    final Object? properties = json['p'] ?? const <String, String>{};
    final Object? consent = json['c'];
    // Absent in an event queued before the field existed; a value that is not a boolean or null is not
    // trusted. Either way the consent is unknown, and the event is still sent.
    final Object? adStorage = json['a'];
    final bool knowsAdStorage =
        json.containsKey('a') && (adStorage == null || adStorage is bool);
    if (userId != null && userId is! String) {
      return null;
    }
    if (properties is! Map || (consent != null && consent is! Map)) {
      return null;
    }
    try {
      checkUserId(userId as String?);
      final Map<String, String> checked = <String, String>{};
      for (final MapEntry<Object?, Object?> entry in properties.entries) {
        final Object? name = entry.key;
        final Object? value = entry.value;
        if (name is! String || value is! String) {
          return null;
        }
        checkStoredUserProperty(name, value);
        checked[name] = value;
      }
      Map<String, String>? checkedConsent;
      if (consent is Map) {
        checkedConsent = <String, String>{};
        for (final MapEntry<Object?, Object?> entry in consent.entries) {
          if ((entry.key != 'ad_user_data' &&
                  entry.key != 'ad_personalization') ||
              (entry.value != 'GRANTED' && entry.value != 'DENIED')) {
            return null;
          }
          checkedConsent[entry.key as String] = entry.value as String;
        }
      }
      return EventContext(
        userId: userId,
        userProperties: checked,
        consent: checkedConsent,
        adStorage: !knowsAdStorage
            ? null
            : switch (adStorage) {
                true => ConsentStatus.granted,
                false => ConsentStatus.denied,
                _ => null,
              },
        knowsAdStorage: knowsAdStorage,
      );
    } on Object {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is EventContext &&
      other.userId == userId &&
      _mapEquals(other.userProperties, userProperties) &&
      _mapEquals(other.consent, consent) &&
      other.adStorage == adStorage &&
      other.knowsAdStorage == knowsAdStorage;

  @override
  int get hashCode => Object.hash(
    userId,
    Object.hashAllUnordered(
      userProperties.entries.map(
        (MapEntry<String, String> e) => '${e.key}=${e.value}',
      ),
    ),
    consent == null
        ? null
        : Object.hashAllUnordered(
            consent!.entries.map(
              (MapEntry<String, String> e) => '${e.key}=${e.value}',
            ),
          ),
    adStorage,
    knowsAdStorage,
  );
}

bool _mapEquals(Map<String, String>? a, Map<String, String>? b) {
  if (a == null || b == null) {
    return a == b;
  }
  if (a.length != b.length) {
    return false;
  }
  for (final MapEntry<String, String> entry in a.entries) {
    if (b[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}

/// An event waiting to be sent, with everything its request needs.
@internal
@immutable
class QueuedEvent {
  const QueuedEvent({
    required this.name,
    required this.parameters,
    required this.timestampMicros,
    required this.context,
    this.session = const SessionFacts(),
    this.user,
    this.client,
  });

  final String name;

  /// The parameters as sent: default parameters merged in and the session parameters added.
  final Map<String, Object> parameters;

  /// When the event was logged, in Unix microseconds.
  final int timestampMicros;
  final EventContext context;

  /// Where the event stands in its session, as the client counted when it was logged.
  final SessionFacts session;

  /// The Firebase user signed in when the event was logged: the uid that the client's own provider answered
  /// (the `authProvider` it was created with, or else that of its app), an empty string for nobody, or null
  /// when not known (an event stored by an earlier version, or a uid that could not be read). Only an event
  /// with a uid is sent with an ID token, and only that user's.
  final String? user;

  /// The client id the event was logged under; null when not known (an event stored by an earlier version).
  /// An event is sent only under this id, and one without is not sent. Stored, never part of a request.
  final String? client;

  /// The event as it appears in the `events` array of a Measurement Protocol request.
  Map<String, Object> toRequest() => <String, Object>{
    'name': name,
    'params': <String, Object>{
      for (final MapEntry<String, Object> e in parameters.entries)
        e.key: measurementProtocolValue(e.value),
    },
    'timestamp_micros': timestampMicros,
  };

  Map<String, Object> toJson() => <String, Object>{
    'n': name,
    'p': parameters,
    't': timestampMicros,
    'x': context.toJson(),
    if (!session.isUnknown) 's': session.toJson(),
    'au': ?user,
    'ci': ?client,
  };

  /// Reads a stored event, or returns null when it does not pass the checks of `logEvent`, or when its
  /// time is later than [now] (with a day of slack for clocks). Its [user] and [client] are read only with
  /// [readUser]; one that is not a string is not known.
  static QueuedEvent? fromJson(
    Object? json,
    DateTime now, {
    bool readUser = true,
  }) {
    if (json is! Map) {
      return null;
    }
    final Object? name = json['n'];
    final Object? parameters = json['p'];
    final Object? timestamp = json['t'];
    final EventContext? context = EventContext.fromJson(json['x']);
    final SessionFacts facts = SessionFacts.fromJson(json['s']);
    final int latestMicros = now.add(_clockSlack).microsecondsSinceEpoch;
    if (name is! String ||
        parameters is! Map ||
        !isStoredCount(timestamp, latestMicros) ||
        context == null) {
      return null;
    }
    try {
      checkEventName(name);
      final Map<String, Object?> user = <String, Object?>{};
      final Map<String, Object> session = <String, Object>{};
      for (final MapEntry<Object?, Object?> entry in parameters.entries) {
        final Object? key = entry.key;
        if (key is! String) {
          return null;
        }
        if (key == 'session_id' || key == 'engagement_time_msec') {
          final Object? value = entry.value;
          final int max = key == 'session_id'
              ? latestMicros ~/ 1000000
              : const Duration(days: 1).inMilliseconds;
          if (!isStoredCount(value, max)) {
            return null;
          }
          session[key] = value! as int;
        } else {
          user[key] = entry.value;
        }
      }
      final Map<String, Object> checked = normalizeParameters(user);
      checkParameterCount(checked.length);
      return QueuedEvent(
        name: name,
        parameters: <String, Object>{...checked, ...session},
        timestampMicros: timestamp! as int,
        context: context,
        session: facts,
        user: switch (json['au']) {
          final String user when readUser => user,
          _ => null,
        },
        client: switch (json['ci']) {
          final String client when readUser && client.isNotEmpty => client,
          _ => null,
        },
      );
    } on Object {
      return null;
    }
  }
}

/// Where an event stands in its session: what gtag.js marks with `sct`, `seg`, `_ss`, `_nsi` and `_fv`.
/// The Measurement Protocol has no fields for these and does not send them.
@internal
@immutable
class SessionFacts {
  const SessionFacts({
    this.number,
    this.sessionStart = false,
    this.firstVisit = false,
    this.engaged,
  });

  /// The number of the session for this client, from 1; null for an event queued before the client counted
  /// sessions.
  final int? number;

  /// Whether the event is the first of its session.
  final bool sessionStart;

  /// Whether the event is the first the client ever logged.
  final bool firstVisit;

  /// Whether the session counted as engaged with this event (see [SessionEngagement]); null when not known:
  /// an event queued before the client had the rule, or logged in a session whose stored progress could not
  /// be read.
  final bool? engaged;

  /// Whether nothing is known: an event queued before the client counted sessions.
  bool get isUnknown =>
      number == null && !sessionStart && !firstVisit && engaged == null;

  Map<String, Object> toJson() => <String, Object>{
    'n': ?number,
    if (sessionStart) 's': true,
    if (firstVisit) 'f': true,
    'e': ?engaged,
  };

  /// Reads the stored form. Absent, or in a form that cannot be trusted, it is [isUnknown]: the event is
  /// still sent, as an event of an earlier version is.
  static SessionFacts fromJson(Object? json) {
    if (json is! Map) {
      return const SessionFacts();
    }
    final Object? number = json['n'];
    final Object? start = json['s'] ?? false;
    final Object? first = json['f'] ?? false;
    final Object? engaged = json['e'];
    if ((number != null && !isStoredCount(number, maxSessionCount)) ||
        start is! bool ||
        first is! bool ||
        (engaged != null && engaged is! bool)) {
      return const SessionFacts();
    }
    return SessionFacts(
      number: number as int?,
      sessionStart: start,
      firstVisit: first,
      engaged: engaged as bool?,
    );
  }
}

/// How far a session has come towards being engaged, approximating the rule of Google Analytics 4: a
/// session is engaged once its engagement time reaches 10 seconds, once it has a second page or screen
/// view, or once it has a key event. The client knows one key event, `purchase`, the only one Google
/// Analytics marked in the capture (docs/analytics_gtag.md, section 3); the key events a property marks
/// are not known to the client.
@internal
@immutable
class SessionEngagement {
  const SessionEngagement({
    this.engagementMs = 0,
    this.views = 0,
    this.keyEvent = false,
  });

  /// The engagement time that makes a session engaged.
  static const int engagedAfterMs = 10000;

  /// The events that count as page or screen views.
  static const Set<String> viewEvents = <String>{'page_view', 'screen_view'};

  /// The events that count as key events.
  static const Set<String> keyEvents = <String>{'purchase'};

  /// The engagement time of the session so far, in ms, kept up to [engagedAfterMs].
  final int engagementMs;

  /// The page and screen views of the session so far, kept up to 2.
  final int views;

  /// Whether the session had a key event.
  final bool keyEvent;

  bool get engaged => keyEvent || views >= 2 || engagementMs >= engagedAfterMs;

  /// The session after an event [name] with [engagementMs] of engagement.
  SessionEngagement after(String name, int engagementMs) => SessionEngagement(
    engagementMs: min(this.engagementMs + max(engagementMs, 0), engagedAfterMs),
    views: min(views + (viewEvents.contains(name) ? 1 : 0), 2),
    keyEvent: keyEvent || keyEvents.contains(name),
  );

  Map<String, Object> toJson() => <String, Object>{
    'ms': engagementMs,
    'v': views,
    if (keyEvent) 'k': true,
  };

  /// Reads the stored form, or returns null when it cannot be trusted.
  static SessionEngagement? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final Object? ms = json['ms'];
    final Object? views = json['v'];
    final Object? key = json['k'] ?? false;
    bool inRange(Object? value, int max) =>
        value is num &&
        value.isFinite &&
        value is int &&
        value >= 0 &&
        value <= max;
    if (!inRange(ms, engagedAfterMs) || !inRange(views, 2) || key is! bool) {
      return null;
    }
    return SessionEngagement(
      engagementMs: ms! as int,
      views: views! as int,
      keyEvent: key,
    );
  }
}

/// The largest session count read back from a store: far beyond any real one, and exact on every platform.
@internal
const int maxSessionCount = 0x7fffffff;

/// How far ahead of the clock a stored time may be: clocks are corrected, and a time further ahead was not
/// written by this client.
const Duration _clockSlack = Duration(days: 1);

/// Whether [value], read from a store, is a positive integer no larger than [max]. A JSON number such as
/// `1e999` is infinite on the web and passes `is int` there, so finiteness is checked first (design rule 9).
@internal
bool isStoredCount(Object? value, int max) =>
    value is num && value.isFinite && value is int && value > 0 && value <= max;
