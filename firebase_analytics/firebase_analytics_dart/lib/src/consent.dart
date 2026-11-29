import 'package:meta/meta.dart';

/// Whether the user gave one consent.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard) branch.
enum ConsentStatus {
  /// The user agreed.
  granted,

  /// The user refused.
  denied,
}

/// The consent the user gave, as set through `FirebaseAnalytics.setConsent` and read back with
/// `FirebaseAnalytics.getConsent`.
///
/// A null field means the consent was never set.
@immutable
final class ConsentState {
  /// A state with the given consents; none is set by default.
  const ConsentState({
    this.adUserData,
    this.adPersonalization,
    this.analyticsStorage,
    this.adStorage,
  });

  /// Whether user data may be sent to Google for advertising.
  final ConsentStatus? adUserData;

  /// Whether personalised advertising may be used.
  final ConsentStatus? adPersonalization;

  /// Whether the client may keep and send analytics data. While [ConsentStatus.denied], nothing is queued or
  /// sent.
  final ConsentStatus? analyticsStorage;

  /// Whether advertising identifiers may be stored. The client collects none. The Measurement Protocol has
  /// no field for it, so over the relay and direct transports it is kept and changes nothing; the gtag
  /// transport sends it in `gcs` and `gcd`.
  final ConsentStatus? adStorage;

  /// A copy with the given consents replaced. A null argument keeps the current value; a consent cannot be
  /// cleared once it was set.
  ConsentState copyWith({
    ConsentStatus? adUserData,
    ConsentStatus? adPersonalization,
    ConsentStatus? analyticsStorage,
    ConsentStatus? adStorage,
  }) => ConsentState(
    adUserData: adUserData ?? this.adUserData,
    adPersonalization: adPersonalization ?? this.adPersonalization,
    analyticsStorage: analyticsStorage ?? this.analyticsStorage,
    adStorage: adStorage ?? this.adStorage,
  );

  @override
  bool operator ==(Object other) =>
      other is ConsentState &&
      other.adUserData == adUserData &&
      other.adPersonalization == adPersonalization &&
      other.analyticsStorage == analyticsStorage &&
      other.adStorage == adStorage;

  @override
  int get hashCode =>
      Object.hash(adUserData, adPersonalization, analyticsStorage, adStorage);

  @override
  String toString() =>
      'ConsentState(adUserData: ${adUserData?.name}, adPersonalization: ${adPersonalization?.name}, '
      'analyticsStorage: ${analyticsStorage?.name}, adStorage: ${adStorage?.name})';
}

/// How [ConsentStatus] and [ConsentState] are sent and stored. Not exported.
extension ConsentWire on ConsentStatus {
  /// The value of the Measurement Protocol `consent` field.
  String get wire => this == ConsentStatus.granted ? 'GRANTED' : 'DENIED';
}

/// How a [ConsentState] is sent and stored. Not exported.
extension ConsentCodec on ConsentState {
  /// The `consent` field of a request, or null when neither advertising consent was set: without the field,
  /// Google Analytics keeps the consent it already has for the client.
  // Source: protocol §6.
  Map<String, String>? toRequest() {
    if (adUserData == null && adPersonalization == null) {
      return null;
    }
    return <String, String>{
      'ad_user_data': ?adUserData?.wire,
      'ad_personalization': ?adPersonalization?.wire,
    };
  }

  /// The stored form: a boolean for each consent that was set.
  Map<String, Object> toJson() => <String, Object>{
    'adUserData': ?_flag(adUserData),
    'adPersonalization': ?_flag(adPersonalization),
    'analyticsStorage': ?_flag(analyticsStorage),
    'adStorage': ?_flag(adStorage),
  };

  static bool? _flag(ConsentStatus? status) =>
      status == null ? null : status == ConsentStatus.granted;
}

/// Whether [json] is a consent map as [ConsentCodec.toJson] writes it.
bool isWellFormedConsent(Object? json) =>
    json is Map &&
    json.entries.every(
      (MapEntry<Object?, Object?> e) =>
          const <String>{
            'adUserData',
            'adPersonalization',
            'analyticsStorage',
            'adStorage',
          }.contains(e.key) &&
          e.value is bool,
    );

/// Reads the stored form; a field that is not a boolean is left unset.
ConsentState consentFromJson(Object? json) {
  if (json is! Map) {
    return const ConsentState();
  }
  ConsentStatus? status(String key) => switch (json[key]) {
    true => ConsentStatus.granted,
    false => ConsentStatus.denied,
    _ => null,
  };
  return ConsentState(
    adUserData: status('adUserData'),
    adPersonalization: status('adPersonalization'),
    analyticsStorage: status('analyticsStorage'),
    adStorage: status('adStorage'),
  );
}
