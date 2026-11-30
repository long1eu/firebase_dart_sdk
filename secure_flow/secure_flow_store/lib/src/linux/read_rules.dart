import 'package:secure_flow_store/src/failure.dart';
import 'package:secure_flow_store/src/secret_store.dart';

/// What a search of the items of an account found, without unlocking.
enum ItemSearch {
  /// No item matches.
  none,

  /// At least one matching item is locked.
  locked,

  /// Items match, and none of them is locked.
  unlocked,
}

/// `SECRET_ERROR_IS_LOCKED`.
const int _secretErrorIsLocked = 2;

/// The answer to a libsecret lookup that returned no secret and no error.
///
/// libsecret answers so when the item is in a collection that stays locked
/// (no prompter, a dismissed prompt). So:
///
/// * [search] (every collection, no prompt) finds a locked matching item:
///   locked (`secret-error` 2).
/// * It finds only unlocked matching items (unlocked since the lookup):
///   [lookupAgain], once.
/// * [defaultLocked] says the default collection is locked (a keyring
///   loaded locked from disk may show no items): locked.
/// * Otherwise: null, "no secret".
///
/// A question that throws fails the read: it never answers "no secret" on a
/// question it could not ask. A question that returns null (this libsecret
/// cannot ask it) is skipped.
String? resolveEmptyLookup({
  required ItemSearch? Function() search,
  required bool? Function() defaultLocked,
  required String? Function() lookupAgain,
}) {
  final ItemSearch? items = search();
  if (items == ItemSearch.locked) {
    throw const SecretStoreError(
      function: 'secret_password_lookup_sync',
      domain: 'secret-error',
      status: _secretErrorIsLocked,
      message:
          'no secret was read and a matching item is in a locked collection',
    );
  }
  if (items == ItemSearch.unlocked) {
    return lookupAgain();
  }
  if (defaultLocked() ?? false) {
    throw const SecretStoreError(
      function: 'secret_password_lookup_sync',
      domain: 'secret-error',
      status: _secretErrorIsLocked,
      message:
          'no secret was found and the default collection is locked: it may '
          'hold one',
    );
  }
  return null;
}

/// [error] of a libsecret call, as a [SecretStoreError] of
/// [secretServiceAbsent] when it is unreachable and [absent] says that
/// nothing owns `org.freedesktop.secrets` on the session bus and no service
/// can be started for it; [error] itself otherwise (also when [absent]
/// cannot tell, null). [absent] is asked only for an unreachable error.
SecretStoreError explainUnreachable(
  SecretStoreError error,
  bool? Function() absent,
) {
  if (classifySecretStoreFailure(error, platform: 'linux') !=
          SecretStoreFailure.unreachable ||
      !(absent() ?? false)) {
    return error;
  }
  return SecretStoreError(
    function: secretServiceAbsent,
    message:
        'nothing owns org.freedesktop.secrets on the session bus and no '
        'service can be started for it (${error.function}: ${error.message})',
  );
}
