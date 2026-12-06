import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:meta/meta.dart';

/// Whom an event belongs to: the Firebase user signed in at one moment, nobody, or not known.
///
/// For integrations that wait for something between their caller's call and `FirebaseAnalytics.logEvent`:
/// they read [AnalyticsEventUser.of] before the first await, with the provider they gave the client, so that a
/// sign-in meanwhile does not take the event over, and pass it as `user`. An app has no use for it: the client reads the user itself, when it
/// is called.
@immutable
final class AnalyticsEventUser {
  const AnalyticsEventUser._(this.uid, [this.errorType]);

  /// The user [provider] answers for now; [unknown] when it cannot tell. Never throws. [provider] is read when
  /// this is called: pass the provider of the client the event goes to (the `authProvider` it was created
  /// with, or else that of its app), never that of an app the client does not read. A `FirebaseApp` as the
  /// provider is nobody: the app is its own provider when none was set.
  ///
  /// The label never chooses a token: the token of a request is always that of the client's own provider,
  /// and it is sent only when that provider answers this uid before and after it gives the token.
  factory AnalyticsEventUser.of(AuthTokenProvider Function() provider) {
    try {
      final AuthTokenProvider read = provider();
      // The app is its own provider when none was set: nobody can be signed in.
      return AnalyticsEventUser._(read is FirebaseApp ? '' : read.uid ?? '');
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
