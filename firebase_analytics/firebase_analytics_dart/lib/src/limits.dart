import 'package:meta/meta.dart';

// The limits and reserved names of the GA4 Measurement Protocol, with their sources in
// docs/analytics_protocol.md (section numbers in the `// Source` lines below). Change a value here only with a source.

/// The Measurement Protocol limits an app checks its own values against before logging them.
///
/// Each value comes from Google's documentation of the protocol, which can change them. Where two pages
/// disagree, the stricter value is used. The client enforces all of them and throws a
/// `FirebaseAnalyticsException` for a value outside.
// The repository's docs/analytics_protocol.md names the page and date of each value.
abstract final class AnalyticsLimits {
  /// Parameters one event can carry from you: those of `logEvent` plus the default parameters.
  ///
  /// The request allows 25 parameters per event; the client adds `session_id` and `engagement_time_msec` to
  /// each, which leaves this many.
  // Source: protocol §4, less the two client parameters.
  static const int maxParametersPerEvent =
      ProtocolLimits.maxParametersPerRequestEvent - 2;

  /// User properties of one user.
  // Source: protocol §4.
  static const int maxUserProperties = 25;

  /// Characters of an event name.
  // Source: protocol §4.
  static const int maxEventNameLength = 40;

  /// Characters of a parameter name, item parameters included.
  // Source: protocol §4.
  static const int maxParameterNameLength = 40;

  /// Characters of a string parameter value, item parameter values included.
  // Source: protocol §4.
  static const int maxParameterValueLength = 100;

  /// Characters of a user property name.
  // Source: protocol §4.
  static const int maxUserPropertyNameLength = 24;

  /// Characters of a user property value.
  // Source: protocol §4.
  static const int maxUserPropertyValueLength = 36;

  /// Characters of a user id.
  // Source: protocol §4.
  static const int maxUserIdLength = 256;
}

/// The limits of the request itself, which the client keeps and an app does not meet.
@internal
abstract final class ProtocolLimits {
  /// Events in one request.
  // Source: protocol §4.
  static const int maxEventsPerRequest = 25;

  /// Bytes of UTF-8 JSON in one request body, which stays below it. The documentation says "less than 130kB", but
  /// strict validation refuses less: of the sizes tried, it accepted 128,084 bytes and refused 128,358.
  // Measured on the validation server with ASCII view_item_list bodies; /mp/collect and gtag were not measured.
  static const int maxBodyBytes = 128000;

  /// Parameters of one event on the wire, the two session parameters the client adds included.
  // Source: protocol §4.
  static const int maxParametersPerRequestEvent = 25;

  /// Custom parameters of one item, beyond the documented item parameters.
  // Source: protocol §4.
  static const int maxCustomItemParameters = 10;

  /// How far back an event can be dated.
  // Source: protocol §3.
  static const Duration maxEventAge = Duration(hours: 72);
}

/// Event names the Measurement Protocol reserves, plus `ad_impression`, `in_app_purchase` and
/// `screen_view`, which it allows only for app streams.
// Source: protocol §4.
const Set<String> reservedEventNames = <String>{
  'ad_activeview',
  'ad_click',
  'ad_exposure',
  'ad_query',
  'ad_reward',
  'adunit_exposure',
  'app_clear_data',
  'app_exception',
  'app_install',
  'app_remove',
  'app_store_refund',
  'app_update',
  'app_upgrade',
  'dynamic_link_app_open',
  'dynamic_link_app_update',
  'dynamic_link_first_open',
  'error',
  'firebase_campaign',
  'firebase_in_app_message_action',
  'firebase_in_app_message_dismiss',
  'firebase_in_app_message_impression',
  'first_open',
  'first_visit',
  'notification_dismiss',
  'notification_foreground',
  'notification_open',
  'notification_receive',
  'notification_send',
  'os_update',
  'session_start',
  'user_engagement',
  // Allowed for app streams only; the client sends to a web stream.
  'ad_impression',
  'in_app_purchase',
  'screen_view',
};

/// Prefixes an event name cannot start with: those of parameter names that an event name can contain, as
/// the Android SDK documents for event names.
// Source: protocol §4.
const List<String> reservedEventPrefixes = <String>[
  '_',
  'firebase_',
  'google_',
  'ga_',
];

/// Parameter names the protocol reserves.
// Source: protocol §4.
const Set<String> reservedParameterNames = <String>{'firebase_conversion'};

/// Parameters the client sets on every event itself; an event or a default parameter cannot set them.
const Set<String> clientParameterNames = <String>{
  'session_id',
  'engagement_time_msec',
};

/// Prefixes a parameter name cannot start with.
// Source: protocol §4.
const List<String> reservedParameterPrefixes = <String>[
  '_',
  'firebase_',
  'ga_',
  'google_',
  'gtag.',
];

/// User property names the protocol reserves.
// Source: protocol §4.
const Set<String> reservedUserPropertyNames = <String>{
  'first_open_time',
  'first_visit_time',
  'last_deep_link_referrer',
  'user_id',
  'first_open_after_install',
};

/// Prefixes a user property name cannot start with.
// Source: protocol §4.
const List<String> reservedUserPropertyPrefixes = <String>[
  '_',
  'firebase_',
  'ga_',
  'google_',
];

/// The item parameters of GA4's recommended events. Any other item key is a custom parameter, of which an
/// item may carry [ProtocolLimits.maxCustomItemParameters].
const Set<String> documentedItemParameters = <String>{
  'item_id',
  'item_name',
  'affiliation',
  'coupon',
  'discount',
  'index',
  'item_brand',
  'item_category',
  'item_category2',
  'item_category3',
  'item_category4',
  'item_category5',
  'item_list_id',
  'item_list_name',
  'item_variant',
  'location_id',
  'price',
  'quantity',
  'creative_name',
  'creative_slot',
  'promotion_id',
  'promotion_name',
};
