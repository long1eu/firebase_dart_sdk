// The FirebaseAuth that firebase_auth has cached for an app name, found without creating anything. The identity
// of the app of a provider is AppIdentity of _flutterfire_app_binding. Not exported.

import 'package:firebase_auth/firebase_auth.dart' as flutterfire;
import 'package:firebase_core/firebase_core.dart' as flutterfire;
import 'package:flutter/foundation.dart' show visibleForTesting;

/// What [AuthLookup.find] learned of the `FirebaseAuth` that firebase_auth keeps for a name.
enum AuthLookupKind {
  /// firebase_auth returned the object it keeps for the name: [AuthLookupAnswer.auth].
  found,

  /// firebase_auth keeps none for the name, and did not make one.
  absent,

  /// firebase_auth did something else than the two answers it is known to give. Nothing is concluded from it.
  unknown,
}

/// An answer of [AuthLookup.find].
final class AuthLookupAnswer {
  const AuthLookupAnswer._(this.kind, [this.auth]);

  /// What was learned.
  final AuthLookupKind kind;

  /// The object firebase_auth keeps for the name, when [kind] is [AuthLookupKind.found].
  final flutterfire.FirebaseAuth? auth;
}

/// Asks firebase_auth for the `FirebaseAuth` it keeps for an app name, without letting it create one.
///
/// `FirebaseAuth.instanceFor(app: app)` reads `app.name` once to look in its cache, and returns the object it
/// finds there; otherwise it makes a new one, and the constructor reads `app.name` again (firebase_auth 5.0.0 to
/// 7.x, read in their source). The app given here answers the first read and throws at the second, before
/// anything is stored. The answer is classified by what the app was asked:
///
/// * an object returned after exactly one read of `name`, nothing else asked: [AuthLookupKind.found];
/// * the throw of the second read of `name`, nothing else asked: [AuthLookupKind.absent];
/// * anything else: [AuthLookupKind.unknown], from which nothing is concluded.
///
/// Before the first lookup, once per instance, the lookup runs twice under [reservedName], a name no app can
/// have. Both answers must be [AuthLookupKind.absent]; otherwise this version of firebase_auth does not behave
/// as read, and every later lookup answers [AuthLookupKind.unknown] without asking it.
final class AuthLookup {
  /// A lookup through [instanceFor], by default `FirebaseAuth.instanceFor`. Tests pass other shapes.
  AuthLookup([
    flutterfire.FirebaseAuth Function(flutterfire.FirebaseApp app)? instanceFor,
  ]) : _instanceFor = instanceFor ?? _plugin;

  static flutterfire.FirebaseAuth _plugin(flutterfire.FirebaseApp app) =>
      flutterfire.FirebaseAuth.instanceFor(app: app);

  /// The lookup of firebase_auth, with the check of its shape done once per process.
  static final AuthLookup plugin = AuthLookup();

  /// The name of the check of the shape. firebase_core cannot have an app of that name: it holds a NUL.
  static const String reservedName =
      '\u0000cloud_firestore_dart_flutterfire: no app has this name';

  final flutterfire.FirebaseAuth Function(flutterfire.FirebaseApp app)
  _instanceFor;

  bool? _works;

  /// Whether the check of the shape passed (it runs on the first call).
  bool get works => _works ??=
      _ask(reservedName).kind == AuthLookupKind.absent &&
      _ask(reservedName).kind == AuthLookupKind.absent;

  /// The `FirebaseAuth` that firebase_auth keeps for [name]; see the class documentation.
  AuthLookupAnswer find(String name) =>
      works ? _ask(name) : const AuthLookupAnswer._(AuthLookupKind.unknown);

  AuthLookupAnswer _ask(String name) {
    final _ProbeApp probe = _ProbeApp(name);
    final Object? result;
    try {
      result = _instanceFor(probe);
    } on Object catch (error) {
      if (identical(error, probe.stop) &&
          probe.nameReads == 2 &&
          !probe.otherTouched) {
        return const AuthLookupAnswer._(AuthLookupKind.absent);
      }
      return const AuthLookupAnswer._(AuthLookupKind.unknown);
    }
    if (result is flutterfire.FirebaseAuth &&
        probe.nameReads == 1 &&
        !probe.otherTouched) {
      return AuthLookupAnswer._(AuthLookupKind.found, result);
    }
    return const AuthLookupAnswer._(AuthLookupKind.unknown);
  }

  /// Forgets the check of the shape of [plugin], so that the next lookup runs it again.
  @visibleForTesting
  static void resetPluginCheck() => plugin._works = null;
}

/// An app that answers `name` once, and throws at everything after it. It records what it was asked.
final class _ProbeApp implements flutterfire.FirebaseApp {
  _ProbeApp(this._name);

  final String _name;

  /// The error thrown at the second read of `name` and at any other member.
  final StateError stop = StateError(
    'cloud_firestore_dart_flutterfire: the lookup of a FirebaseAuth must not create one.',
  );

  int nameReads = 0;
  bool otherTouched = false;

  @override
  String get name {
    nameReads++;
    if (nameReads > 1) {
      throw stop;
    }
    return _name;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    otherTouched = true;
    throw stop;
  }
}
