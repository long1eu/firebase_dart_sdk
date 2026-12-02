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

/// The questions the Linux store asks the Secret Service, without a prompt,
/// after a delete and after a read that found nothing.
///
/// Each returns null when this libsecret lacks the functions to ask, and
/// throws when the question fails. Implemented over libsecret by
/// `LibsecretChecks`, and by fakes in tests.
abstract interface class SecretServiceQuestions {
  /// The state of the default collection.
  DefaultCollection? defaultCollection();

  /// The items with [attributes] in every collection, locked ones included.
  ItemSearch? search(Map<String, String> attributes);

  /// Whether a collection is locked and lists no items (or its items cannot
  /// be read): KeePassXC hides the items of a locked database, so the search
  /// cannot see them.
  bool? lockedCollectionHidesItems();
}

/// Whether libsecret may keep the secrets in a file of its own instead of
/// the Secret Service: in a Flatpak ([flatpakInfoExists], the file
/// `/.flatpak-info`) or a snap (`SNAP_NAME`), or with `SECRET_BACKEND` set to
/// anything. The questions then ask the Secret Service of the host, which is
/// not the store a delete went to, so they prove nothing.
///
/// This copies libsecret's own choice loosely, and on purpose more broadly:
/// any hint counts.
bool mayUseFileBackend({
  required Map<String, String> environment,
  required bool flatpakInfoExists,
}) =>
    flatpakInfoExists ||
    environment.containsKey('SNAP_NAME') ||
    environment.containsKey('SECRET_BACKEND');

/// Deletes an item with [clear], and completes only when it is verified that
/// no item with [attributes] is left and nothing locked can hide one.
///
/// [clear] (`secret_password_clear_sync`) is called first; what it throws is
/// passed on. Its answer is not looked at: it is FALSE, without an error,
/// both for an item that does not exist and for a locked one, which it leaves
/// in place, and TRUE when it deleted one copy and left a locked one.
///
/// Then, in this order:
///
/// 1. [fileBackendPossible] (see [mayUseFileBackend]): `unverified`.
/// 2. The default collection: locked is `mayBeLocked`, missing is
///    `unverified`.
/// 3. A locked collection that lists no items: `mayBeLocked`.
/// 4. The search: a locked match is `lockedItem`, an unlocked one
///    `stillThere`.
/// 5. Steps 2 and 3 once more: a provider that hides the items of a locked
///    collection may lock it during the search.
///
/// A question that fails or cannot be asked is `unverified`: its error is
/// never passed on as it is, since it might be classified as unavailable.
/// Every failure is a [SecretStoreError] for `secret_password_clear_sync`
/// with an [SecretStoreError.outcome].
void deleteVerified({
  required void Function() clear,
  required bool fileBackendPossible,
  required SecretServiceQuestions questions,
  required Map<String, String> attributes,
}) {
  const String function = 'secret_password_clear_sync';
  clear();
  if (fileBackendPossible) {
    throw outcomeError(
      function,
      SecretStoreOutcome.unverified,
      'libsecret may keep the secrets in a file here (a Flatpak, a snap, or '
      'SECRET_BACKEND set), where a delete cannot be checked',
    );
  }
  T ask<T extends Object>(T? Function() question) {
    final T? answer;
    try {
      answer = question();
    } on Exception catch (e) {
      throw outcomeError(
        function,
        SecretStoreOutcome.unverified,
        'a check failed: $e',
      );
    }
    if (answer == null) {
      throw outcomeError(
        function,
        SecretStoreOutcome.unverified,
        'this libsecret lacks the functions to check',
      );
    }
    return answer;
  }

  void collections() {
    switch (ask(questions.defaultCollection)) {
      case DefaultCollection.unlocked:
        break;
      case DefaultCollection.locked:
        throw outcomeError(
          function,
          SecretStoreOutcome.mayBeLocked,
          'the default collection is locked: the item may be in it still',
        );
      case DefaultCollection.missing:
        throw outcomeError(
          function,
          SecretStoreOutcome.unverified,
          'the Secret Service has no default collection',
        );
    }
    if (ask(questions.lockedCollectionHidesItems)) {
      throw outcomeError(
        function,
        SecretStoreOutcome.mayBeLocked,
        'a locked collection lists no items: the item may be in it still',
      );
    }
  }

  collections();
  switch (ask(() => questions.search(attributes))) {
    case ItemSearch.none:
      break;
    case ItemSearch.locked:
      throw outcomeError(
        function,
        SecretStoreOutcome.lockedItem,
        'an item that matches is locked and was not deleted',
      );
    case ItemSearch.unlocked:
      throw outcomeError(
        function,
        SecretStoreOutcome.stillThere,
        'an item that matches is still there',
      );
  }
  collections();
}

/// Decides a read that found no item with [attributes]: returns when that
/// means "no secret", throws a [SecretStoreError] for
/// `secret_password_lookup_sync` with an [SecretStoreError.outcome] when an
/// item may be hidden. libsecret returns no secret and no error for an item
/// it cannot unlock (no prompter, a dismissed prompt, a locked collection
/// loaded from disk).
///
/// * The default collection is locked, or a locked collection lists no
///   items: `mayBeLocked`.
/// * The search finds a locked match (in any collection): `lockedItem`.
/// * A question fails or cannot be asked: `unverified`, except when
///   [fileBackendPossible] (see [mayUseFileBackend]): there the questions may
///   go to a Secret Service that is not the store, or to none, and the read
///   stays "no secret" as before.
///
/// An unlocked match of another schema does not count: the read filters by
/// schema, the search does not.
void checkEmptyRead({
  required bool fileBackendPossible,
  required SecretServiceQuestions questions,
  required Map<String, String> attributes,
}) {
  const String function = 'secret_password_lookup_sync';
  // Each answer is acted on before the next question, so that a failure
  // later cannot hide a locked collection found earlier.
  bool answered<T extends Object>(
    T? Function() question,
    bool Function(T) hides,
  ) {
    final T? answer;
    try {
      answer = question();
    } on Exception catch (e) {
      if (fileBackendPossible) {
        return false;
      }
      throw outcomeError(
        function,
        SecretStoreOutcome.unverified,
        'no secret was found, and a check whether one is hidden failed: $e',
      );
    }
    if (answer == null) {
      if (fileBackendPossible) {
        return false;
      }
      throw outcomeError(
        function,
        SecretStoreOutcome.unverified,
        'no secret was found, and this libsecret lacks the functions to '
        'check whether one is hidden',
      );
    }
    return hides(answer);
  }

  if (answered(
        questions.defaultCollection,
        (DefaultCollection c) => c == DefaultCollection.locked,
      ) ||
      answered(questions.lockedCollectionHidesItems, (bool hidden) => hidden)) {
    throw outcomeError(
      function,
      SecretStoreOutcome.mayBeLocked,
      'no secret was found and a collection is locked: it may hold one',
    );
  }
  if (answered(
    () => questions.search(attributes),
    (ItemSearch s) => s == ItemSearch.locked,
  )) {
    throw outcomeError(
      function,
      SecretStoreOutcome.lockedItem,
      'no secret was read, and a locked item matches',
    );
  }
}

/// The error of a check: `secret-error` 2 (`SECRET_ERROR_IS_LOCKED`) for
/// [SecretStoreOutcome.lockedItem] and [SecretStoreOutcome.mayBeLocked],
/// `g-io-error-quark` 15 (`G_IO_ERROR_NOT_SUPPORTED`) for the others. Neither
/// is ever classified as unavailable.
SecretStoreError outcomeError(
  String function,
  SecretStoreOutcome outcome,
  String message,
) {
  final bool locked =
      outcome == SecretStoreOutcome.lockedItem ||
      outcome == SecretStoreOutcome.mayBeLocked;
  return SecretStoreError(
    function: function,
    domain: locked ? 'secret-error' : 'g-io-error-quark',
    status: locked ? 2 : 15,
    message: message,
    outcome: outcome,
  );
}
