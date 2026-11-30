import 'package:secure_flow_store/src/secret_store.dart';

/// What a search for an item, in every collection and locked or not, found.
enum ItemSearch {
  /// No item matches.
  none,

  /// Items match, and none of them is locked.
  unlocked,

  /// An item that matches is locked.
  locked,
}

/// The state of the default collection of the Secret Service.
enum DefaultCollection {
  /// It is there and unlocked.
  unlocked,

  /// It is there and locked.
  locked,

  /// The Secret Service names none. A service whose database is closed may
  /// do that, so it does not prove that nothing is stored.
  missing,
}

/// Deletes an item with [clear], and completes only when it is verified that
/// no such item is left.
///
/// The answer of [clear] (`secret_password_clear_sync`) is not looked at: it
/// is FALSE, without an error, both for an item that does not exist and for a
/// locked one, which it leaves in place, and TRUE when it deleted one copy
/// and left a locked one. So after it, whatever it returned, the default
/// collection is asked for and the item is searched, both without a prompt.
/// The default collection is asked for twice, before and after the search: a
/// provider that hides the items of a locked collection (KeePassXC) may lock
/// it in between. An item that became visible after [clear] is found.
///
/// Throws a [SecretStoreError]:
///
/// * `secret-error` 2 (locked) when an item that matches is locked, or the
///   default collection is;
/// * `g-io-error-quark` 15 (unreachable) when an unlocked match is still
///   there, when there is no default collection, and when a question fails
///   or cannot be asked (null: libsecret lacks the functions for it). An
///   error of a question is never passed on as it is: it might be classified
///   as unavailable, and [clear] did reach the store.
///
/// What [clear] itself throws is passed on.
void deleteVerified({
  required bool Function() clear,
  required DefaultCollection? Function() defaultCollection,
  required ItemSearch? Function() search,
}) {
  clear();
  _requireUnlocked(_ask(defaultCollection));
  switch (_ask(search)) {
    case ItemSearch.none:
      break;
    case ItemSearch.locked:
      throw _locked('an item that matches is locked and was not deleted');
    case ItemSearch.unlocked:
      throw _unverified('an item that matches is still there');
  }
  _requireUnlocked(_ask(defaultCollection));
}

void _requireUnlocked(DefaultCollection collection) {
  switch (collection) {
    case DefaultCollection.unlocked:
      return;
    case DefaultCollection.locked:
      throw _locked(
        'the default collection is locked: the item may be in it still',
      );
    case DefaultCollection.missing:
      throw _unverified('the Secret Service has no default collection');
  }
}

T _ask<T extends Object>(T? Function() question) {
  final T? answer;
  try {
    answer = question();
  } on Exception catch (e) {
    throw _unverified('$e');
  }
  if (answer == null) {
    throw _unverified('this libsecret lacks the functions to ask');
  }
  return answer;
}

SecretStoreError _locked(String message) => SecretStoreError(
  function: 'secret_password_clear_sync',
  domain: 'secret-error',
  // SECRET_ERROR_IS_LOCKED.
  status: 2,
  message: message,
);

SecretStoreError _unverified(String message) => SecretStoreError(
  function: 'secret_password_clear_sync',
  domain: 'g-io-error-quark',
  // G_IO_ERROR_NOT_SUPPORTED.
  status: 15,
  message: 'the delete could not be verified: $message',
);
