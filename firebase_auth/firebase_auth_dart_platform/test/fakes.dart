// Helpers shared by the unit tests.

import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

/// The `writeIf` of a fake [ObservableAuthStorage]: the fake's own `read`, then its own `write`. Not one step
/// (a fake has no other tab that could write in between), so a fake sees the read and the write of an update as
/// two calls.
Future<({bool written, String? existing})> writeIfByReadThenWrite(
  AuthStorage storage,
  String key,
  String value,
  bool Function(String? existing) replaces,
) async {
  final String? existing = await storage.read(key);
  if (!replaces(existing)) {
    return (written: false, existing: existing);
  }
  await storage.write(key, value);
  return (written: true, existing: existing);
}
