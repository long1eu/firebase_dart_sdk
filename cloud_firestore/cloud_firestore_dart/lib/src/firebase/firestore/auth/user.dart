// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:firebase_app_dart/internal.dart';

/// Simple wrapper around a nullable UID. Mostly exists to make code more
/// readable and for use as a key in maps (since keys cannot be null).
class User {
  /// Creates a user with the given [uid], or the unauthenticated user when [uid] is null.
  const User([this.uid]);

  /// The user that is not signed in; its [uid] is null.
  static const User unauthenticated = User();

  // Porting note: no GOOGLE_CREDENTIALS or FIRST_PARTY on Android, see Token
  // for more details.
  /// The ID of the signed-in user, or null for the unauthenticated user; the cache keeps data per uid.
  final String? uid;

  /// => Whether a user is signed in, which is the case when [uid] is set.
  bool get isAuthenticated => uid != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is User && runtimeType == other.runtimeType && uid == other.uid;

  @override
  int get hashCode => uid.hashCode;

  @override
  String toString() {
    return (ToStringHelper(runtimeType)..add('uid', uid)).toString();
  }
}
