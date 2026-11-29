// File created by
// Lung Razvan <long1eu>
// on 25/11/2019

import 'dart:async';

import 'package:firebase_app_dart/internal.dart';
import 'package:rxdart/rxdart.dart';

/// The services a `FirebaseApp` needs from the platform it runs on: storage, connectivity and
/// background events, and the auth and App Check token providers.
///
/// Pass the values to the constructor, or subclass it and override the members you can supply, and
/// give the instance as `dependencies:` to `FirebaseApp.withOptions`. The app reads each member
/// **once**, when it is created. Every member has a default:
///
/// | Member | Default | Who reads it |
/// | --- | --- | --- |
/// | [onNetworkConnectedChange], [isNetworkConnected] | always connected | Firestore, Realtime Database and Remote Config realtime: `true` retries at once |
/// | [onBackgroundChange], [isInBackground] | never in the background | Remote Config realtime: `true` closes the stream, `false` reopens it |
/// | [storage] | this object, in memory | `FirebaseApp.setAutomaticDataCollectionEnabled` |
/// | [authProvider] | none: requests carry no token | Firestore, Storage, Realtime Database, Analytics, Error Reporting |
/// | [appCheckProvider] | none: no App Check header | Firestore, `FirebaseUserAuth`, Storage, Realtime Database, Analytics, Error Reporting |
/// | [headersBuilder] | none | nobody in this repository |
///
/// ```dart
/// import 'dart:async';
///
/// import 'package:firebase_app_dart/firebase_app_dart.dart';
/// import 'package:firebase_app_dart/platform_dependencies.dart';
///
/// void main() {
///   // Fed by a connectivity plugin, for example `connectivity_plus`.
///   final StreamController<bool> connectivity = StreamController<bool>();
///   FirebaseApp.withOptions(
///     const FirebaseOptions(
///       apiKey: '<YOUR_API_KEY>',
///       appId: '1:1234567890:dart:example',
///       projectId: 'my-project',
///     ),
///     dependencies: PlatformDependencies(
///       onNetworkConnectedChange: connectivity.stream,
///     ),
///   );
///   connectivity.add(false); // the device went offline
/// }
/// ```
class PlatformDependencies extends LocalStorage {
  /// Creates the dependencies. Each parameter left out keeps its default: an in-memory
  /// [LocalStorage], always connected, never in the background, and no token providers.
  ///
  /// [onNetworkConnectedChange] and [onBackgroundChange] are listened to once, by the app, when it
  /// is created; [isNetworkConnected] and [isInBackground] are the values before their first event.
  PlatformDependencies({
    Stream<bool>? onNetworkConnectedChange,
    bool isNetworkConnected = true,
    Stream<bool>? onBackgroundChange,
    bool isInBackground = false,
    LocalStorage? storage,
    AuthTokenProvider? authProvider,
    AppCheckTokenProvider? appCheckProvider,
  }) : _onNetworkConnectedChange = onNetworkConnectedChange,
       _isNetworkConnected = isNetworkConnected,
       _onBackgroundChange = onBackgroundChange,
       _isInBackground = isInBackground,
       _storage = storage,
       _authProvider = authProvider,
       _appCheckProvider = appCheckProvider;

  final Stream<bool>? _onNetworkConnectedChange;
  final bool _isNetworkConnected;
  final Stream<bool>? _onBackgroundChange;
  final bool _isInBackground;
  final LocalStorage? _storage;
  final AuthTokenProvider? _authProvider;
  final AppCheckTokenProvider? _appCheckProvider;

  final Map<String, String> _map = <String, String>{};

  /// Emits `true` when the device has a network connection and `false` when it lost it; null (the
  /// default) when the dependencies give no connectivity events.
  ///
  /// The app listens to it once, when it is created, and the stream need not replay: the value
  /// before its first event is [isNetworkConnected]. Firestore restarts the streams that failed at
  /// every `true`, without waiting for their backoff, and the first event switches off the
  /// built-in connectivity detector of `cloud_firestore_dart` for good.
  ///
  /// When it is null, the app reads the deprecated [onNetworkConnected] instead.
  Stream<bool>? get onNetworkConnectedChange => _onNetworkConnectedChange;

  /// Whether the device has a network connection before [onNetworkConnectedChange] emits. Default
  /// `true`.
  bool get isNetworkConnected => _isNetworkConnected;

  /// Emits `true` when the app goes to the background and `false` when it comes back; null (the
  /// default) when the dependencies give no lifecycle events.
  ///
  /// The app listens to it once, when it is created; the value before its first event is
  /// [isInBackground]. When it is null, the app reads the deprecated [onBackgroundChanged]
  /// instead.
  Stream<bool>? get onBackgroundChange => _onBackgroundChange;

  /// Whether the app is in the background before [onBackgroundChange] emits. Default `false`.
  bool get isInBackground => _isInBackground;

  /// Emits `true` when the app goes to the background and `false` when it comes back.
  ///
  /// Read by the app only when [onBackgroundChange] is null. The default returns a new subject
  /// seeded with [isInBackground] on every call.
  @Deprecated(
    'Use onBackgroundChange and isInBackground; removed in the next breaking release.',
  )
  BehaviorSubject<bool> get onBackgroundChanged {
    return BehaviorSubject<bool>.seeded(isInBackground);
  }

  /// Emits `true` when the device has a network connection and `false` when it lost it.
  ///
  /// Read by the app only when [onNetworkConnectedChange] is null. The default returns a new
  /// subject seeded with [isNetworkConnected] on every call; an override returns the same subject
  /// every time (a field).
  @Deprecated(
    'Use onNetworkConnectedChange and isNetworkConnected; removed in the next breaking release.',
  )
  BehaviorSubject<bool> get onNetworkConnected {
    return BehaviorSubject<bool>.seeded(isNetworkConnected);
  }

  /// Extra headers for the requests of Firebase services. Default null.
  ///
  /// Kept from the original project: no service of this repository calls it.
  HeaderBuilder? get headersBuilder => null;

  /// Key/value storage that survives a restart of the app: the `storage` given to the
  /// constructor, else this object, which keeps the values in memory ([get] and [set]).
  ///
  /// `FirebaseApp` keeps the data collection setting in it. Firebase Auth sessions are not kept
  /// here: `FirebaseUserAuth` has an `AuthStorage` of its own.
  LocalStorage get storage => _storage ?? this;

  /// The source of the token that Firestore sends with each request: the `authProvider` given to
  /// the constructor, else null (requests carry no token, and the security rules see no user).
  ///
  /// You can also leave it null and set `FirebaseApp.authProvider` later, before the Firestore
  /// instance is created; `FirebaseUserAuth.forApp` of `package:firebase_auth_providers_dart` does
  /// that.
  AuthTokenProvider? get authProvider => _authProvider;

  /// Firestore sends the token of this provider in the `x-firebase-appcheck` header of every
  /// request: the `appCheckProvider` given to the constructor, else null (no App Check header is
  /// sent).
  ///
  /// Firestore, `FirebaseUserAuth` and the Realtime Database read it once, when they are created: set
  /// it before. The other services read it at each request.
  AppCheckTokenProvider? get appCheckProvider => _appCheckProvider;

  /// The value stored in memory under [key], or null.
  @override
  String? get(String key) {
    return _map[key];
  }

  /// Stores [value] in memory under [key]; null removes it.
  @override
  Future<void> set(String key, String? value) async {
    if (value == null) {
      _map.remove(key);
    } else {
      _map[key] = value;
    }
  }
}

/// Key/value storage of strings, the type of [PlatformDependencies.storage].
///
/// [get] is synchronous: an implementation on top of an asynchronous store loads the values before
/// the app is created.
///
/// ```dart
/// import 'package:firebase_app_dart/platform_dependencies.dart';
///
/// class MapStorage extends LocalStorage {
///   final Map<String, String> values = <String, String>{};
///
///   @override
///   String? get(String key) => values[key];
///
///   @override
///   Future<void> set(String key, String? value) async {
///     if (value == null) {
///       values.remove(key);
///     } else {
///       values[key] = value;
///     }
///   }
/// }
/// ```
abstract class LocalStorage {
  /// Constructor for subclasses.
  LocalStorage();

  /// Gets the values at [key], or null if none found.
  String? get(String key);

  /// Saves the value at [key].
  ///
  /// When a null value is provided the implementation should remove the value.
  Future<void> set(String key, String? value);
}

/// Returns extra headers for a request (see [PlatformDependencies.headersBuilder], which no
/// service of this repository calls).
typedef HeaderBuilder = Future<Map<String, String>> Function();
