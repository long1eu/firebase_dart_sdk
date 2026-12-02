import 'package:secure_flow_store/src/linux/libsecret_bindings.dart';
import 'package:secure_flow_store/src/secret_store.dart';

/// A [SecretStore] in the Secret Service of Linux (GNOME Keyring, KDE
/// Wallet, KeePassXC), through libsecret.
///
/// Each secret is an item of the default collection (`login`) with the
/// schema [service] and the string attributes `service` = [service] and
/// `account` = the account name; its label is `<service> <account>`, which
/// is what a keyring manager such as Seahorse shows.
///
/// libsecret (`libsecret-1.so.0`) is loaded at the first call; a system
/// without it fails that call with a [SecretStoreError] for `dlopen`. The
/// calls are the synchronous ones of libsecret: they block the isolate while
/// the Secret Service answers over D-Bus. Without a D-Bus session bus or a
/// Secret Service on it, they fail with a `GError` of the D-Bus or GIO
/// domain; with a locked collection and no prompter they fail with
/// `secret-error` code 2 (`SECRET_ERROR_IS_LOCKED`) or wait for the prompt.
///
/// libsecret itself reports no error for an item it cannot reach: a read
/// returns no secret, and a delete skips a locked item. So this store checks,
/// without a prompt and over a Secret Service connection of its own, after
/// every delete and after a read that found nothing: the default collection,
/// every locked collection that lists no items (KeePassXC hides them), and a
/// search of every collection, locked ones included. What it finds is the
/// [SecretStoreError.outcome] of the failure; see `deleteVerified` and
/// `checkEmptyRead` in `check_rules.dart` for the order and the rules. In
/// short:
///
/// * a delete completes only when the default collection is unlocked, no
///   locked collection hides its items, and no item matches; every check
///   that fails or cannot be made is [SecretStoreOutcome.unverified], and so
///   is every delete where libsecret may use its file backend (a Flatpak, a
///   snap, `SECRET_BACKEND` set);
/// * a read that found nothing fails when a collection that may hold the item
///   is locked or a locked item matches; a check that fails is
///   [SecretStoreOutcome.unverified], except where libsecret may use its
///   file backend, where the read stays "no secret".
///
/// Not seen: an item in a KeePassXC database that is not open, or whose
/// group is not exposed to the Secret Service.
class LibsecretSecretStore implements SecretStore {
  /// A store for the items of [service].
  LibsecretSecretStore({required this.service});

  /// The schema name and the `service` attribute of the items.
  final String service;

  LibsecretBindings? _bindings;

  LibsecretBindings get _api => _bindings ??= LibsecretBindings.load(service);

  @override
  Future<String?> read(String account) =>
      Future<String?>(() => _api.lookup(service, account));

  @override
  Future<void> write(String account, String secret) => Future<void>(
    () => _api.store(service, account, '$service $account', secret),
  );

  @override
  Future<void> delete(String account) =>
      Future<void>(() => _api.clear(service, account));
}
