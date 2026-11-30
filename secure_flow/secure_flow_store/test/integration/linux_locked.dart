import 'dart:io';

import 'package:secure_flow_store/secure_flow_store.dart';

const String _service = 'secure_flow_store_locked';
const String _account = 'locked/account';
const String _login = '/org/freedesktop/secrets/collection/login';
const String _session = '/org/freedesktop/secrets/collection/session';

/// Run by linux_locked_test.dart inside a session bus of its own with a
/// login keyring:
///
/// * `lock`: stores an item, locks the login collection over D-Bus and
///   prints what a read, the probe and a write then see.
/// * `nondefault`: stores an item in the login collection, makes the
///   in-memory `session` collection the default, locks the login collection
///   and prints what a read sees: the item is locked in a collection that is
///   not the default.
/// * `check`: prints what a read sees, and what the Secret Service's own
///   search by attributes returns (unlocked and locked items).
Future<void> main(List<String> args) async {
  final SecretStore store = SecretStore.platform(service: _service);
  switch (args.single) {
    case 'check':
      print('after=${await _read(store)}');
      print('search=${await _searchItems()}');
    case 'lock':
      await store.write(_account, 'value');
      print('before=${await _read(store)}');
      print('lock=${await _call('Lock', <String>["['$_login']"])}');
      print('search=${await _searchItems()}');
      print('read=${await _read(store)}');
      final SecretStoreProbe probe = await probeSecretStore(
        store,
        accountPrefix: 'locked/.probe',
      );
      print('probe=${probe.availability.name}');
      try {
        await store.write(_account, 'other');
        print('write=ok');
      } on SecretStoreError catch (e) {
        print('write=${classifySecretStoreFailure(e).name} $e');
      }
    case 'nondefault':
      await store.write(_account, 'value');
      print('before=${await _read(store)}');
      print('alias=${await _call('SetAlias', <String>['default', _session])}');
      print('lock=${await _call('Lock', <String>["['$_login']"])}');
      print('search=${await _searchItems()}');
      print('read=${await _read(store)}');
  }
}

/// The value, `null`, or the class of the failure.
Future<String> _read(SecretStore store) async {
  try {
    return '${await store.read(_account)}';
  } on SecretStoreError catch (e) {
    return '${classifySecretStoreFailure(e).name} ($e)';
  }
}

/// `<exit code> <output>` of a method of org.freedesktop.Secret.Service.
Future<String> _call(String method, List<String> arguments) async {
  final ProcessResult result = await Process.run('gdbus', <String>[
    'call',
    '--session',
    '--dest',
    'org.freedesktop.secrets',
    '--object-path',
    '/org/freedesktop/secrets',
    '--method',
    'org.freedesktop.Secret.Service.$method',
    ...arguments,
  ]);
  return '${result.exitCode} ${result.stdout}${result.stderr}'.trim();
}

/// What SearchItems of the Secret Service returns for the attributes of
/// the item: `(unlocked items, locked items)`.
Future<String> _searchItems() => _call('SearchItems', <String>[
  "{'service': '$_service', 'account': '$_account'}",
]);
