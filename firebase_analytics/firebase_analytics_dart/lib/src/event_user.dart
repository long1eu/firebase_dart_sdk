import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:meta/meta.dart';

/// Whom an event belongs to: the Firebase user signed in at one moment, nobody, or not known.
///
/// For integrations that wait for something between their caller's call and `FirebaseAnalytics.logEvent`:
/// they read [AnalyticsEventUser.signedIn] before the first await, so that a sign-in meanwhile does not take
/// the event over, and pass it as `user`. An app has no use for it: the client reads the user itself, when it
/// is called.
@immutable
final class AnalyticsEventUser {
  const AnalyticsEventUser._(this.uid, [this.errorType]);

  /// The user signed in on [app] now; [unknown] when its auth provider cannot tell. Never throws.
  factory AnalyticsEventUser.signedIn(FirebaseApp app) {
    try {
      final AuthTokenProvider provider = app.authProvider;
      // The app is its own provider when none was set: nobody can be signed in.
      return AnalyticsEventUser._(
        identical(provider, app) ? '' : provider.uid ?? '',
      );
    } on Object catch (error) {
      return AnalyticsEventUser._(null, error.runtimeType);
    }
  }

  /// A user not known: the event goes without an ID token.
  static const AnalyticsEventUser unknown = AnalyticsEventUser._(null);

  /// The uid, an empty string for nobody, or null when not known. Personal data, hence not in [toString].
  @internal
  final String? uid;

  /// The type of what the provider threw, when it did.
  @internal
  final Type? errorType;

  @override
  String toString() => 'AnalyticsEventUser';
}
