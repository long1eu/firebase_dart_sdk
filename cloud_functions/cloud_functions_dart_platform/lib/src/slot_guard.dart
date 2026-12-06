// Copies of this file (same code; doc comments may differ):
//   firebase_analytics/firebase_analytics_dart_platform/lib/src/slot_guard.dart
//   firebase_storage/firebase_storage_dart_platform/lib/src/slot_guard.dart
// A fix here must be made in each copy.

import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:http/http.dart' as http;

/// The HTTP client of one client of this package, which reads the token
/// providers of its `firebase_app_dart` app at each request.
///
/// It remembers the providers in the slots of [app] and their hosts
/// (`authProviderHost`, `appCheckProviderHost`) when the client is made, and
/// refuses a request, with a [StateError] and without sending anything, once
/// both of these hold:
/// - the FlutterFire app the client was made for is gone: [incarnation] is
///   no longer current;
/// - a slot of [app] holds another provider or another host than then.
///
/// That is the client of an earlier FlutterFire app of the name, still held
/// (an upload, a batch of events) on an app that is kept, after another
/// package put a provider made for a later app of the name on it: its request
/// would carry the token of that app's user. While the FlutterFire app of the
/// client is current, a provider installed since (by another package, for
/// the same app) is used.
///
/// The token was already read when a request is refused: the provider of the
/// later app may have been asked for one, which is not sent.
class SlotGuardClient extends http.BaseClient {
  /// A guard of the requests of a client made on [app] for the FlutterFire
  /// app that [incarnation] stands for, sent through `inner`. [close] closes
  /// `inner` only when [ownsInner].
  SlotGuardClient(
    this._inner, {
    required this.app,
    required this.incarnation,
    required this.ownsInner,
  }) : _name = app.name,
       _auth = app.authProvider,
       _authHost = app.authProviderHost,
       _appCheck = app.appCheckProvider,
       _appCheckHost = app.appCheckProviderHost;

  /// The `firebase_app_dart` app of the client.
  final dart_app.FirebaseApp app;

  /// What `incarnationOf` answered for the FlutterFire app of the client.
  final Object? incarnation;

  /// Whether [close] closes the HTTP client that requests go through.
  final bool ownsInner;

  final http.Client _inner;
  final String _name;
  final dart_app.AuthTokenProvider _auth;
  final dart_app.FirebaseAppHost? _authHost;
  final dart_app.AppCheckTokenProvider? _appCheck;
  final dart_app.FirebaseAppHost? _appCheckHost;

  /// Whether a request of the client may go out now. Never throws.
  bool get allowed {
    final Object? incarnation = this.incarnation;
    // Null: the default app outside the web, which is never created again.
    if (incarnation is! dart_app.FirebaseAppHost) {
      return true;
    }
    try {
      if (incarnation.isCurrent) {
        return true;
      }
      return identical(app.authProvider, _auth) &&
          identical(app.authProviderHost, _authHost) &&
          identical(app.appCheckProvider, _appCheck) &&
          identical(app.appCheckProviderHost, _appCheckHost);
    } on Object {
      return false;
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (!allowed) {
      // An error of the future, not a throw: the caller has timers running.
      return Future<http.StreamedResponse>.error(
        StateError(
          'This client was made for a Firebase app "$_name" that was '
          'deleted since, and the token providers of its firebase_app_dart '
          'app were replaced for another app of the name: the request was '
          'not sent.',
        ),
      );
    }
    return _inner.send(request);
  }

  @override
  void close() {
    if (ownsInner) {
      _inner.close();
    }
  }
}
