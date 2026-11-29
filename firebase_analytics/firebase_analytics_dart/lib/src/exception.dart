import 'package:firebase_app_dart/firebase_app_dart.dart';

/// The codes of [FirebaseAnalyticsException], as a typed value.
///
/// [FirebaseAnalyticsException.errorCode] gives the one of an exception; [unknown] stands for a code this
/// version does not know.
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

  /// A code that this version does not know.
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
/// catches it too. Branch on [errorCode], the typed form of [code]; [message] is for people.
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
/// | `too-many-parameters` | more parameters than an event may carry, default parameters and the two session parameters included |
/// | `invalid-user-property` | the user property name or value breaks a rule |
/// | `too-many-user-properties` | setting the property would pass the limit of user properties |
/// | `invalid-user-id` | the user id is empty or too long |
/// | `event-too-large` | the event alone would not fit in one request body |
///
/// Delivery problems (no network, an answer of 5xx) are not thrown: events stay queued and are sent later.
class FirebaseAnalyticsException extends FirebaseException {
  /// Creates an exception with the [code] (for example `invalid-event-name`) and a [message]. The package
  /// creates them; you need this only in tests.
  const FirebaseAnalyticsException({
    required String code,
    required String message,
    super.stackTrace,
  }) : super(plugin: 'firebase_analytics', code: code, message: message);

  /// The typed form of [code]; [AnalyticsErrorCode.unknown] for a code that is not in the table.
  AnalyticsErrorCode get errorCode => AnalyticsErrorCode.fromCode(code);

  @override
  String toString() => '[$plugin/$code] $message';
}
