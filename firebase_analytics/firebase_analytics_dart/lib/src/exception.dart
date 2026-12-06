import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:meta/meta.dart';

/// The codes of [FirebaseAnalyticsException], as a typed value.
///
/// [FirebaseAnalyticsException.kind] gives the one of an exception.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum AnalyticsErrorCode {
  /// The event name is empty, too long, or has characters or a start that the protocol does not allow.
  invalidEventName('invalid-event-name'),

  /// The name, or its prefix, is reserved by the protocol or set by the client itself.
  reservedName('reserved-name'),

  /// A parameter name or value breaks a rule.
  invalidParameter('invalid-parameter'),

  /// An event would carry more parameters than it may.
  tooManyParameters('too-many-parameters'),

  /// The user property name or value breaks a rule.
  invalidUserProperty('invalid-user-property'),

  /// Setting the property would pass the limit of user properties.
  tooManyUserProperties('too-many-user-properties'),

  /// The user id is empty or too long.
  invalidUserId('invalid-user-id'),

  /// The event alone would not fit in one request body.
  eventTooLarge('event-too-large'),

  /// `close` was asked to drop the queue and could not remove it from the store.
  queueNotDropped('queue-not-dropped'),

  /// Another client is in use for the same app, measurement id and store; this one reads and writes nothing
  /// until that one is closed.
  clientInUse('client-in-use'),

  /// A code that this version does not know; only [fromCode] returns it.
  unknown('unknown');

  const AnalyticsErrorCode(this.code);

  /// The string form, as in [FirebaseAnalyticsException.code].
  final String code;

  /// The value for [code], or [unknown] when there is none.
  static AnalyticsErrorCode fromCode(String code) {
    for (final AnalyticsErrorCode value in values) {
      if (value.code == code) {
        return value;
      }
    }
    return unknown;
  }
}

/// Thrown when an event, a parameter, a user property or a user id breaks a rule of the Measurement Protocol.
///
/// It extends [FirebaseException] with the [plugin] `firebase_analytics`, so `on FirebaseException catch (e)`
/// catches it too. Branch on [kind]; [message] is for people.
///
/// The native SDKs drop such an event and log it. This client throws instead, before anything is queued:
/// the Measurement Protocol accepts invalid data with a 2xx answer and never reports it, so a mistake would
/// otherwise stay hidden until someone looks at a report.
///
/// | Code | Meaning |
/// | --- | --- |
/// | `invalid-event-name` | the name is empty, too long, or has characters other than letters, digits and `_`, or does not start with a letter |
/// | `reserved-name` | the event, parameter or user property name, or its prefix, is reserved by the protocol or set by the client itself |
/// | `invalid-parameter` | a parameter name or value breaks a rule: its length, its type, a number that is not finite, an `items` entry |
/// | `too-many-parameters` | more parameters than `AnalyticsLimits.maxParametersPerEvent`, default parameters included (the client adds two of its own beyond that) |
/// | `invalid-user-property` | the user property name or value breaks a rule |
/// | `too-many-user-properties` | setting the property would pass the limit of user properties |
/// | `invalid-user-id` | the user id is empty or too long |
/// | `event-too-large` | the event alone would not fit in one request body |
/// | `queue-not-dropped` | not a rule: `close` was asked to drop the queue and could not remove it from the store |
/// | `client-in-use` | not a rule: another client is in use for the same app, measurement id and store; this one reads and writes nothing until that one is closed |
///
/// Delivery problems (no network, an answer of 5xx) are not thrown: events stay queued and are sent later.
class FirebaseAnalyticsException extends FirebaseException {
  /// Only the package creates them, with [analyticsException]. The string [code] is [kind]'s.
  FirebaseAnalyticsException._({
    required this.kind,
    required String message,
    super.stackTrace,
  }) : super(plugin: 'firebase_analytics', code: kind.code, message: message);

  /// Which rule was broken. Match on it; the string [code] is the same value for code that handles any
  /// [FirebaseException].
  final AnalyticsErrorCode kind;

  /// The same as [kind], under the name the other packages of this SDK give it.
  AnalyticsErrorCode get errorCode => kind;

  @override
  String toString() => '[$plugin/$code] $message';
}

/// Creates a [FirebaseAnalyticsException] of [kind] with a [message]. Not exported.
@internal
FirebaseAnalyticsException analyticsException(
  AnalyticsErrorCode kind,
  String message, {
  StackTrace? stackTrace,
}) => FirebaseAnalyticsException._(
  kind: kind,
  message: message,
  stackTrace: stackTrace,
);
