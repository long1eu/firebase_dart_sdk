import 'package:flutter/foundation.dart';

/// The texts of the errors a `ProviderAppChannel` makes, in one value: what a person reads when
/// they cancel, when the app cancels, and when the provider is unavailable. None of them may hold
/// a token or a nonce.
@immutable
final class ProviderAppMessages {
  /// Messages for one provider. [appCancelled] has a neutral default.
  const ProviderAppMessages({
    required this.cancelled,
    required this.unavailable,
    this.appCancelled = defaultAppCancelled,
  });

  /// The default of [appCancelled].
  static const String defaultAppCancelled = 'The app cancelled the sign-in.';

  /// The message of the `SecureFlowCancelled` for a cancel by the person.
  final String cancelled;

  /// The message of the `SecureFlowRefused` when the native side reports the provider as
  /// unavailable.
  final String unavailable;

  /// The message of the `SecureFlowCancelled` for a cancel by the app (`cancelPending`, or a run
  /// that gave up).
  final String appCancelled;

  @override
  bool operator ==(Object other) =>
      other is ProviderAppMessages &&
      other.cancelled == cancelled &&
      other.unavailable == unavailable &&
      other.appCancelled == appCancelled;

  @override
  int get hashCode => Object.hash(cancelled, unavailable, appCancelled);

  @override
  String toString() =>
      'ProviderAppMessages(cancelled: $cancelled, unavailable: $unavailable, '
      'appCancelled: $appCancelled)';
}
