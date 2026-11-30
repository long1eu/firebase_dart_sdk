// Fakes of the secure store's backing: the OS secret store, shared_preferences
// and the probe, sharing one log so that tests can check the order of calls.

import 'package:google_sign_in_dart/src/secure_session_store.dart';
import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A secret store in memory.
final class FakeSecretStore implements SecretStore {
  FakeSecretStore(this.log);

  final List<String> log;
  final Map<String, String> values = <String, String>{};
  bool failRead = false;
  bool failWrite = false;
  bool failDelete = false;

  /// [read] answers a value other than the one stored.
  bool readBackDiffers = false;

  static const SecretStoreError _error = SecretStoreError(
    function: 'fake',
    message: 'the fake store fails',
  );

  @override
  Future<String?> read(String account) async {
    log.add('secret.read');
    if (failRead) {
      throw _error;
    }
    final String? value = values[account];
    return readBackDiffers && value != null ? '$value ' : value;
  }

  @override
  Future<void> write(String account, String secret) async {
    log.add('secret.write');
    if (failWrite) {
      throw _error;
    }
    values[account] = secret;
  }

  @override
  Future<void> delete(String account) async {
    log.add('secret.delete');
    if (failDelete) {
      throw _error;
    }
    values.remove(account);
  }
}

/// shared_preferences in memory. Its writes can fail as the plugin's do
/// (false) or throw.
final class FakePreferences implements SharedPreferences {
  FakePreferences(this.log);

  final List<String> log;
  final Map<String, String> values = <String, String>{};
  bool failSet = false;
  bool failRemove = false;

  static String _field(String key) => key.substring(key.lastIndexOf('__') + 2);

  @override
  String? getString(String key) => values[key];

  @override
  Future<bool> setString(String key, String value) async {
    log.add('prefs.set ${_field(key)}=$value');
    if (failSet) {
      return false;
    }
    values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    log.add('prefs.remove ${_field(key)}');
    if (failRemove) {
      return false;
    }
    values.remove(key);
    return true;
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('FakePreferences: ${invocation.memberName}');
}

/// What the probe of a run answers: an availability, or a throw.
sealed class ProbeAnswer {
  const ProbeAnswer();
}

final class Probes extends ProbeAnswer {
  const Probes(this.availability);
  final SecretStoreAvailability availability;

  @override
  String toString() => availability.name;
}

final class ProbeThrows extends ProbeAnswer {
  const ProbeThrows(this.error);
  final Object error;

  @override
  String toString() => 'the probe throws ${error.runtimeType}';
}

const ProbeAnswer available = Probes(SecretStoreAvailability.available);
const ProbeAnswer unavailable = Probes(SecretStoreAvailability.unavailable);
const ProbeAnswer locked = Probes(SecretStoreAvailability.locked);
const ProbeAnswer unreachable = Probes(SecretStoreAvailability.unreachable);

/// One user's machine across runs of the app: the secret store and the
/// preferences outlive each [run].
final class Machine {
  Machine({this.clientId = '1234-abc.apps.googleusercontent.com'});

  final String clientId;
  final List<String> log = <String>[];
  late final FakeSecretStore secrets = FakeSecretStore(log);
  late final FakePreferences preferences = FakePreferences(log);

  static const String namespace = 'ns0123456789abcd';

  String get account => '$namespace/$clientId';

  /// How many probes ran, in every run.
  int probes = 0;

  /// A new run of the app whose probe answers [probe]; [migrateLegacy] as on
  /// macOS and Windows.
  SecureSessionStore run(ProbeAnswer probe, {bool migrateLegacy = false}) =>
      SecureSessionStore(
        clientId: clientId,
        namespace: namespace,
        preferences: preferences,
        secrets: secrets,
        probe: () async {
          probes++;
          log.add('probe');
          return switch (probe) {
            Probes(availability: SecretStoreAvailability.available) =>
              const SecretStoreProbe.available(),
            Probes(:final SecretStoreAvailability availability) =>
              SecretStoreProbe.failed(
                availability: availability,
                operation: 'write',
                error: const SecretStoreError(
                  function: 'fake',
                  message: 'probe',
                ),
              ),
            ProbeThrows(:final Object error) => Error.throwWithStackTrace(
              error,
              StackTrace.current,
            ),
          };
        },
        migrateLegacy: migrateLegacy,
      );

  /// The secret store's calls of [log].
  List<String> get secretOps =>
      log.where((String e) => e.startsWith('secret.')).toList();

  String? get mark =>
      preferences.values['DataStorage___${clientId}__secureSession'];

  String? get stored => secrets.values[account];
}
