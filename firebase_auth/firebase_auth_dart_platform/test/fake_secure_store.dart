// The native side of the flutter_secure_storage plugin, for the tests of the
// default storage: a fake of the plugin's method channel, with the real
// flutter_secure_storage and SecureAuthStorage in front of it.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// The method channel of the flutter_secure_storage plugin.
const MethodChannel secureStoreChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

/// The native side of the plugin: values by key, the calls it received, and
/// failures to inject (thrown at every call until removed).
class FakeSecureStore {
  final Map<String, String> values = <String, String>{};
  final List<String> calls = <String>[];

  /// Failures by method, for every key.
  final Map<String, Exception> failures = <String, Exception>{};

  /// Failures of a read of one session key (whatever the namespace).
  final Map<String, Exception> readFailures = <String, Exception>{};

  /// Failures of a write of one session key (whatever the namespace): the
  /// probe, which has its own key, still succeeds.
  final Map<String, Exception> writeFailures = <String, Exception>{};

  /// Failures of a delete of one session key (whatever the namespace).
  final Map<String, Exception> deleteFailures = <String, Exception>{};

  /// What a read of one session key returns instead of the stored value.
  final Map<String, String> readOverride = <String, String>{};

  /// A delete of a session answers as done and removes nothing: what Android
  /// does when the process dies before the queued write lands. The probe's
  /// entry is still deleted.
  bool loseDeletes = false;

  /// A write of a session answers as done and stores nothing (as
  /// [loseDeletes]).
  bool loseWrites = false;

  /// Called with the method and the session key of each call, before it is
  /// answered.
  void Function(String method, String sessionKey)? onCall;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    final Map<Object?, Object?> args = call.arguments as Map<Object?, Object?>;
    final String key = args['key']! as String;
    final String sessionKey = key.substring(key.indexOf('/') + 1);
    onCall?.call(call.method, sessionKey);
    final Exception? failure =
        failures[call.method] ??
        switch (call.method) {
          'read' => readFailures[sessionKey],
          'write' => writeFailures[sessionKey],
          'delete' => deleteFailures[sessionKey],
          _ => null,
        };
    if (failure != null) {
      throw failure;
    }
    final bool probe = sessionKey.startsWith('.');
    switch (call.method) {
      case 'read':
        final String? stored = values[key];
        return stored == null ? null : readOverride[sessionKey] ?? stored;
      case 'write':
        if (probe || !loseWrites) {
          values[key] = args['value']! as String;
        }
        return null;
      case 'delete':
        if (probe || !loseDeletes) {
          values.remove(key);
        }
        return null;
    }
    throw MissingPluginException(call.method);
  }

  /// The value stored for the session key [key], whatever the namespace.
  String? valueOf(String key) {
    for (final MapEntry<String, String> entry in values.entries) {
      if (entry.key.endsWith('/$key')) {
        return entry.value;
      }
    }
    return null;
  }

  /// Stores [value] for the session key [key] in the namespace of Android and
  /// iOS, which is also the one of a test (no desktop platform override).
  void seed(String key, String value) =>
      values['firebase_auth_secure_storage:sandbox/$key'] = value;
}

/// What the marker file at [path] says: its JSON object, or null when there
/// is no file. Read as it is, not through the marker.
Map<String, Object?>? marksIn(String path) {
  final File file = File(path);
  return file.existsSync()
      ? jsonDecode(file.readAsStringSync()) as Map<String, Object?>
      : null;
}

/// Whether the tests cannot make a directory read-only: no chmod on Windows,
/// and root writes to a read-only directory.
final bool noReadOnly =
    Platform.isWindows || Platform.environment['USER'] == 'root';

/// `chmod [mode] [path]`.
void chmod(String mode, String path) {
  final ProcessResult result = Process.runSync('chmod', <String>[mode, path]);
  if (result.exitCode != 0) {
    throw StateError('chmod $mode $path: ${result.stderr}');
  }
}
