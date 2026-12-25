import 'package:meta/meta.dart';

/// What `FirebaseAnalytics` cannot throw: a problem with the store, the queue or the delivery. The client
/// goes on; the events involved stay queued or are dropped as each type says.
///
/// Pass `onWarning` to the constructor to receive them. Match on the type:
///
/// ```dart
/// void onWarning(AnalyticsWarning warning) => switch (warning) {
///   RequestRejected(:final statusCode) => report('dropped: HTTP $statusCode'),
///   StoreWriteFailed() || StoreReadFailed() => report('store: $warning'),
///   _ => log(warning.message),
/// };
/// ```
///
/// No message or field carries the API secret, a token or an event's content.
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class AnalyticsWarning {
  const AnalyticsWarning();

  /// What happened, for people.
  String get message;

  @override
  String toString() => 'Analytics: $message';
}

/// The part of the stored data an [AnalyticsWarning] is about.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard) branch.
enum StoredItem {
  /// The client id, the user, consent, the collection switch and the session.
  state,

  /// The events waiting to be sent.
  queue,
}

/// A part of the stored state that was not valid and was repaired.
enum StoredStateField {
  /// The client id; a new one is made.
  clientId,

  /// The user id; dropped.
  userId,

  /// A user property; dropped.
  userProperty,

  /// The default parameters; dropped.
  defaultParameters,

  /// The session; a new one starts.
  session,
}

/// The store could not be read. For [StoredItem.state], after a second try at the start, that may hide an
/// opt-out: nothing is collected, sent or saved, and the store is left as it is, until a later read works
/// (`setAnalyticsCollectionEnabled`, `setConsent` and `resetAnalyticsData` each try one) or the app sets the
/// user's choice again with `setAnalyticsCollectionEnabled`. `setConsent` with `analyticsStorage` and
/// `resetAnalyticsData` then write a new state with collection off; any other `setConsent` changes nothing.
/// Reported again for each read that fails. For [StoredItem.queue], its events are not sent in this run;
/// collection goes on, since the state, which holds the switch and the consent, was read.
final class StoreReadFailed extends AnalyticsWarning {
  /// The read of [item] failed with an error of [errorType]; null when it returned text that cannot be used.
  const StoreReadFailed({required this.item, this.errorType});

  /// What could not be read.
  final StoredItem item;

  /// The runtime type of the error, never its message (which may quote more than it should); null when the
  /// text was not valid.
  final Type? errorType;

  @override
  String get message => switch (item) {
    StoredItem.state =>
      'the stored state could not be read${_of(errorType)}, so it may hold an opt-out. Nothing is collected, '
          'sent or saved until a later read works or setAnalyticsCollectionEnabled sets the choice again; '
          'setConsent with analyticsStorage and resetAnalyticsData start a new state with collection off.',
    StoredItem.queue =>
      'the stored queue could not be read${_of(errorType)}; its events are not sent in this run.',
  };
}

/// The store failed to save; the data stays in memory and the write is tried again with the next change.
final class StoreWriteFailed extends AnalyticsWarning {
  /// The save of [item] failed with an error of [errorType].
  const StoreWriteFailed({required this.item, required this.errorType});

  /// What could not be saved.
  final StoredItem item;

  /// The runtime type of the error, never its message.
  final Type errorType;

  @override
  String get message => switch (item) {
    StoredItem.state => 'the state could not be saved${_of(errorType)}.',
    StoredItem.queue => 'the queue could not be saved${_of(errorType)}.',
  };
}

/// A value of the stored state was not valid and was repaired.
final class StoredStateRepaired extends AnalyticsWarning {
  /// The [field] was not valid.
  const StoredStateRepaired(this.field);

  /// What was repaired.
  final StoredStateField field;

  @override
  String get message => switch (field) {
    StoredStateField.clientId =>
      'the stored client id is not valid; a new one is made.',
    StoredStateField.userId =>
      'the stored user id is not valid; it was dropped.',
    StoredStateField.userProperty =>
      'a stored user property is not valid; it was dropped.',
    StoredStateField.defaultParameters =>
      'the stored default parameters are not valid; they were dropped.',
    StoredStateField.session =>
      'the stored session is not valid; a new one starts.',
  };
}

/// Stored events were dropped: they could not be read, or they do not name the client id of the stored
/// state. The second is the case of every event that an earlier version of this package had queued, on the
/// first run after the upgrade, and of events that another writer on the same store left there.
final class StoredEventsDropped extends AnalyticsWarning {
  /// [count] stored events were dropped.
  const StoredEventsDropped(this.count);

  /// How many events.
  final int count;

  @override
  String get message =>
      '$count stored events could not be read, or were not stored under '
      'the current client id, and were dropped.';
}

/// A stored event was too large for one request and was dropped.
final class StoredEventTooLarge extends AnalyticsWarning {
  /// A stored event was dropped.
  const StoredEventTooLarge();

  @override
  String get message => 'a stored event too large for one request was dropped.';
}

/// The transport could not encode a queued event, and the event was dropped, so it does not hold back the
/// events queued after it. The other events of its batch are sent.
final class EventNotEncoded extends AnalyticsWarning {
  /// The event [eventName] could not be encoded: the encoding threw an error of [errorType].
  const EventNotEncoded({required this.eventName, required this.errorType});

  /// The name of the event, which the client checked when it was logged; never its parameters.
  final String eventName;

  /// The runtime type of the error, never its message (which may quote the event).
  final Type errorType;

  @override
  String get message =>
      'the event "$eventName" could not be encoded${_of(errorType)} and was dropped; the other events are '
      'sent.';
}

/// More events were waiting than `AnalyticsOptions.maxQueuedEvents`; the oldest are dropped. Reported once
/// per client.
final class QueueOverflow extends AnalyticsWarning {
  /// The queue passed [maxQueuedEvents].
  const QueueOverflow(this.maxQueuedEvents);

  /// The limit that was passed.
  final int maxQueuedEvents;

  @override
  String get message =>
      'more than $maxQueuedEvents events are waiting to be sent; the oldest are dropped.';
}

/// Events were too old to be dated correctly and were dropped.
final class EventsExpired extends AnalyticsWarning {
  /// [count] events were dropped.
  const EventsExpired(this.count);

  /// How many events.
  final int count;

  @override
  String get message =>
      '$count events older than 72 hours were dropped; the Measurement Protocol would date them 72 hours '
      'ago.';
}

/// A request did not finish in time; its events stay queued.
final class RequestTimedOut extends AnalyticsWarning {
  /// The request ran past [timeout].
  const RequestTimedOut(this.timeout);

  /// The time that was allowed.
  final Duration timeout;

  @override
  String get message =>
      'the request did not finish within ${timeout.inSeconds} s; its events stay queued and are sent later.';
}

/// A request failed before an answer (network, TLS, a thrown error); its events stay queued.
final class RequestFailed extends AnalyticsWarning {
  /// The request failed with an error of [errorType].
  const RequestFailed(this.errorType);

  /// The runtime type of the error, never its message: the message of an HTTP client error can quote the
  /// URL, which holds the API secret of a direct request.
  final Type errorType;

  @override
  String get message =>
      'sending failed${_of(errorType)}; the events stay queued and are sent later.';
}

/// The endpoint answered 401 or 403: a relay refused the caller, for example for an expired token. The
/// events stay queued until a later attempt is accepted.
final class EndpointRefused extends AnalyticsWarning {
  /// The endpoint answered [statusCode].
  const EndpointRefused(this.statusCode);

  /// The HTTP status.
  final int statusCode;

  @override
  String get message =>
      'the endpoint refused the caller (HTTP $statusCode); the events stay queued and are sent when a later '
      'attempt is accepted.';
}

/// The endpoint answered 408, 429 or 5xx; the events stay queued.
final class EndpointUnavailable extends AnalyticsWarning {
  /// The endpoint answered [statusCode].
  const EndpointUnavailable(this.statusCode);

  /// The HTTP status.
  final int statusCode;

  @override
  String get message =>
      'the endpoint answered HTTP $statusCode; the events stay queued and are sent later.';
}

/// The endpoint refused a request for good (a 4xx other than 401, 403, 408 and 429, or a redirect); its
/// events were dropped, since a refused request is not retried.
final class RequestRejected extends AnalyticsWarning {
  /// The endpoint answered [statusCode] to a request of [bodyBytes] bytes.
  const RequestRejected({required this.statusCode, required this.bodyBytes});

  /// The HTTP status.
  final int statusCode;

  /// The size of the request body.
  final int bodyBytes;

  @override
  String get message =>
      'the endpoint answered HTTP $statusCode; the events of a request of $bodyBytes bytes were dropped, '
      'since a refused request is not retried.';
}

/// The ID token of the signed-in user could not be read; the request went without it.
final class IdTokenUnavailable extends AnalyticsWarning {
  /// Reading the token failed with an error of [errorType].
  const IdTokenUnavailable(this.errorType);

  /// The runtime type of the error, never its message.
  final Type errorType;

  @override
  String get message =>
      'the ID token could not be read${_of(errorType)}; sending without it.';
}

/// Queued events of a Firebase user other than the one signed in now wait until that user signs in again,
/// or until they are too old to send: a relay request carries the ID token of the user signed in, and the
/// events of one user never go with another user's token.
final class EventsHeldForUser extends AnalyticsWarning {
  /// [count] events wait.
  const EventsHeldForUser(this.count);

  /// How many events wait.
  final int count;

  @override
  String get message =>
      '$count queued events belong to another user than the one signed in and wait until that user '
      'signs in again.';
}

/// The app's auth provider gave an ID token that is not of the user its uid names (the `sub` of the token is
/// another, or the uid could not be read when the token came). The request was not sent; the events of that
/// user stay queued and are tried again later, and those of the others go on.
final class IdTokenOfAnotherUser extends AnalyticsWarning {
  /// The token was not of the user the events belong to.
  const IdTokenOfAnotherUser();

  @override
  String get message =>
      'the ID token is not of the user that the auth provider names (its uid); the events of that user stay '
      'queued and are tried again later.';
}

/// The uid of the app's auth provider could not be read. Until it can, the events logged go without an ID
/// token, and the queued events of a user wait.
final class UserUnreadable extends AnalyticsWarning {
  /// Reading the uid threw an error of [errorType].
  const UserUnreadable(this.errorType);

  /// The runtime type of the error, never its message.
  final Type errorType;

  @override
  String get message =>
      'the signed-in user could not be read${_of(errorType)}; events go without an ID token until it can.';
}

/// The sending loop stopped on an unexpected error; the events stay queued.
final class SendingStopped extends AnalyticsWarning {
  /// Sending stopped with an error of [errorType].
  const SendingStopped(this.errorType);

  /// The runtime type of the error, never its message.
  final Type errorType;

  @override
  String get message =>
      'sending stopped${_of(errorType)}; the events stay queued.';
}

String _of(Type? type) => type == null ? '' : ' ($type)';

/// The handler type of `FirebaseAnalytics`'s `onWarning`.
typedef AnalyticsWarningHandler = void Function(AnalyticsWarning warning);

/// Calls [handler] so that a handler that throws is ignored rather than escaping from a timer.
@internal
AnalyticsWarningHandler safeWarningHandler(AnalyticsWarningHandler handler) =>
    (AnalyticsWarning warning) {
      try {
        handler(warning);
      } on Object {
        // The warning is lost; the client goes on.
      }
    };
