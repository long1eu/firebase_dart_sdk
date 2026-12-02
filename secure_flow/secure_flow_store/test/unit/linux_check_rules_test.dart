import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:secure_flow_store/src/linux/check_rules.dart';
import 'package:test/test.dart';

/// A Secret Service in memory with libsecret's blind spots: a clear skips
/// locked items and reports nothing, a lookup does not see them, and a
/// collection that `hidesWhenLocked` (KeePassXC) shows neither its items nor
/// a match while it is locked.
class _Keyring implements SecretServiceQuestions {
  _Keyring(this.collections);

  final List<_Collection> collections;

  /// The questions asked, in order.
  final List<String> asked = <String>[];

  /// The attributes of the searches.
  final List<Map<String, String>> searched = <Map<String, String>>[];

  /// Thrown by the question of that name while set.
  final Map<String, Exception> failures = <String, Exception>{};

  /// The questions this libsecret cannot ask (they answer null).
  final Set<String> missing = <String>{};

  /// Run after the question of that name was answered, once.
  final Map<String, void Function()> after = <String, void Function()>{};

  _Collection? get _default =>
      collections.where((_Collection c) => c.isDefault).firstOrNull;

  /// `secret_password_clear_sync`: deletes the unlocked items only.
  void clear(String item) {
    for (final _Collection c in collections) {
      if (!c.locked) {
        c.items.remove(item);
      }
    }
  }

  /// `secret_password_lookup_sync`: unlocked items only.
  bool lookup(String item) =>
      collections.any((_Collection c) => !c.locked && c.items.contains(item));

  T? _answer<T>(String name, T Function() answer) {
    asked.add(name);
    final Exception? failure = failures[name];
    if (failure != null) {
      throw failure;
    }
    if (missing.contains(name)) {
      return null;
    }
    final T result = answer();
    after.remove(name)?.call();
    return result;
  }

  @override
  DefaultCollection? defaultCollection() => _answer('default', () {
    final _Collection? c = _default;
    if (c == null) {
      return DefaultCollection.missing;
    }
    return c.locked ? DefaultCollection.locked : DefaultCollection.unlocked;
  });

  @override
  bool? lockedCollectionHidesItems() => _answer(
    'hidden',
    () => collections.any(
      (_Collection c) => c.locked && (c.hidesWhenLocked || c.items.isEmpty),
    ),
  );

  @override
  ItemSearch? search(Map<String, String> attributes) => _answer('search', () {
    searched.add(attributes);
    final String item = '${attributes['service']}/${attributes['account']}';
    ItemSearch found = ItemSearch.none;
    for (final _Collection c in collections) {
      if (!c.items.contains(item) || (c.locked && c.hidesWhenLocked)) {
        continue;
      }
      if (c.locked) {
        return ItemSearch.locked;
      }
      found = ItemSearch.unlocked;
    }
    return found;
  });
}

class _Collection {
  _Collection({
    this.isDefault = false,
    this.locked = false,
    this.hidesWhenLocked = false,
    Set<String>? items,
  }) : items = items ?? <String>{};

  final bool isDefault;
  bool locked;
  final bool hidesWhenLocked;
  final Set<String> items;
}

const String _item = 'svc/acct';
const Map<String, String> _attributes = <String, String>{
  'service': 'svc',
  'account': 'acct',
};

const SecretStoreError _noBus = SecretStoreError(
  function: 'secret_service_open_sync',
  domain: 'g-io-error-quark',
  status: 1,
  message: 'Could not connect: No such file or directory',
);

void main() {
  late _Keyring keyring;
  late _Collection login;

  setUp(() {
    login = _Collection(isDefault: true, items: <String>{_item});
    keyring = _Keyring(<_Collection>[
      login,
      _Collection(items: <String>{'other/item'}),
    ]);
  });

  void delete({bool fileBackendPossible = false}) => deleteVerified(
    clear: () => keyring.clear(_item),
    fileBackendPossible: fileBackendPossible,
    questions: keyring,
    attributes: _attributes,
  );

  String? read({bool fileBackendPossible = false}) {
    if (keyring.lookup(_item)) {
      return 'value';
    }
    checkEmptyRead(
      fileBackendPossible: fileBackendPossible,
      questions: keyring,
      attributes: _attributes,
    );
    return null;
  }

  /// The outcome of the [SecretStoreError] that [call] throws, after checking
  /// that it is never classified as unavailable on any platform.
  SecretStoreOutcome outcomeOf(void Function() call) {
    try {
      call();
    } on SecretStoreError catch (e) {
      for (final String platform in <String>['linux', 'macOS', 'windows']) {
        expect(
          classifySecretStoreFailure(e, platform: platform),
          isNot(SecretStoreFailure.unavailable),
        );
      }
      expect(e.outcome, isNotNull);
      return e.outcome!;
    }
    fail('no SecretStoreError was thrown');
  }

  group('delete', () {
    test('unlocked: completes and the item is gone (control)', () {
      delete();
      expect(login.items, isEmpty);
      expect(keyring.asked, <String>[
        'default',
        'hidden',
        'search',
        'default',
        'hidden',
      ]);
    });

    test('no item at all: completes', () {
      login.items.clear();
      delete();
    });

    test('the published bug: locked default, the item stays, it throws', () {
      login.locked = true;
      expect(outcomeOf(delete), SecretStoreOutcome.mayBeLocked);
      expect(login.items, contains(_item));
      // After an unlock the session would be back: it must not have
      // completed.
      login.locked = false;
      expect(read(), 'value');
    });

    test('locked item in another collection, default unlocked', () {
      keyring.collections.add(
        _Collection(locked: true, items: <String>{_item}),
      );
      expect(outcomeOf(delete), SecretStoreOutcome.lockedItem);
      expect(login.items, isEmpty);
      expect(keyring.collections.last.items, contains(_item));
    });

    test('KeePassXC: a locked database that hides its items', () {
      keyring.collections.add(
        _Collection(
          locked: true,
          hidesWhenLocked: true,
          items: <String>{_item},
        ),
      );
      expect(outcomeOf(delete), SecretStoreOutcome.mayBeLocked);
    });

    test('an empty locked collection fails too (fail closed)', () {
      keyring.collections.add(_Collection(locked: true));
      expect(outcomeOf(delete), SecretStoreOutcome.mayBeLocked);
    });

    test('an unlocked item still there', () {
      // A provider that answers the delete and keeps the item.
      void deleteVerifiedKeeping() => deleteVerified(
        clear: () {},
        fileBackendPossible: false,
        questions: keyring,
        attributes: _attributes,
      );
      expect(outcomeOf(deleteVerifiedKeeping), SecretStoreOutcome.stillThere);
    });

    test('the default collection is locked during the search', () {
      keyring.after['search'] = () => login.locked = true;
      expect(outcomeOf(delete), SecretStoreOutcome.mayBeLocked);
    });

    test('another collection hides its items after the search', () {
      final _Collection other = _Collection(
        hidesWhenLocked: true,
        items: <String>{'x'},
      );
      keyring.collections.add(other);
      keyring.after['search'] = () => other.locked = true;
      expect(outcomeOf(delete), SecretStoreOutcome.mayBeLocked);
    });

    test('no default collection: unverified', () {
      keyring.collections.remove(login);
      expect(outcomeOf(delete), SecretStoreOutcome.unverified);
    });

    for (final String question in <String>['default', 'hidden', 'search']) {
      test('$question fails: unverified, never its own error', () {
        keyring.failures[question] = _noBus;
        expect(outcomeOf(delete), SecretStoreOutcome.unverified);
      });

      test('$question cannot be asked: unverified', () {
        keyring.missing.add(question);
        expect(outcomeOf(delete), SecretStoreOutcome.unverified);
      });
    }

    test('file backend possible: cleared, then unverified, nothing asked', () {
      expect(
        outcomeOf(() => delete(fileBackendPossible: true)),
        SecretStoreOutcome.unverified,
      );
      expect(login.items, isEmpty);
      expect(keyring.asked, isEmpty);
    });

    test('what clear throws is passed on, nothing asked', () {
      expect(
        () => deleteVerified(
          clear: () => throw _noBus,
          fileBackendPossible: false,
          questions: keyring,
          attributes: _attributes,
        ),
        throwsA(same(_noBus)),
      );
      expect(keyring.asked, isEmpty);
    });

    test('the search has service and account, not xdg:schema', () {
      delete();
      expect(keyring.searched.single, _attributes);
    });

    test('the error names the clear, and the class follows the outcome', () {
      login.locked = true;
      try {
        delete();
        fail('completed');
      } on SecretStoreError catch (e) {
        expect(e.function, 'secret_password_clear_sync');
        expect(e.domain, 'secret-error');
        expect(e.status, 2);
        expect(
          classifySecretStoreFailure(e, platform: 'linux'),
          SecretStoreFailure.locked,
        );
        expect('$e', contains('(mayBeLocked)'));
      }
    });
  });

  group('read that finds nothing', () {
    test('unlocked and empty: null (control)', () {
      login.items.clear();
      expect(read(), isNull);
      expect(keyring.asked, <String>['default', 'hidden', 'search']);
    });

    test('found: no question is asked', () {
      expect(read(), 'value');
      expect(keyring.asked, isEmpty);
    });

    test('locked default collection: mayBeLocked', () {
      login.locked = true;
      expect(outcomeOf(read), SecretStoreOutcome.mayBeLocked);
    });

    test('locked item in another collection, default unlocked', () {
      login.items.clear();
      keyring.collections.add(
        _Collection(locked: true, items: <String>{_item}),
      );
      expect(outcomeOf(read), SecretStoreOutcome.lockedItem);
    });

    test('KeePassXC: a locked database that hides its items', () {
      login.items.clear();
      keyring.collections.add(
        _Collection(
          locked: true,
          hidesWhenLocked: true,
          items: <String>{_item},
        ),
      );
      expect(outcomeOf(read), SecretStoreOutcome.mayBeLocked);
    });

    test('an unlocked match of another schema is no secret', () {
      // The lookup filters by schema and misses it; the search does not.
      expect(
        () => checkEmptyRead(
          fileBackendPossible: false,
          questions: keyring,
          attributes: _attributes,
        ),
        returnsNormally,
      );
    });

    for (final String question in <String>['default', 'hidden', 'search']) {
      test('$question fails: unverified; in a sandbox, null', () {
        login.items.clear();
        keyring.failures[question] = _noBus;
        expect(outcomeOf(read), SecretStoreOutcome.unverified);
        expect(read(fileBackendPossible: true), isNull);
      });

      test('$question cannot be asked: unverified; in a sandbox, null', () {
        login.items.clear();
        keyring.missing.add(question);
        expect(outcomeOf(read), SecretStoreOutcome.unverified);
        expect(read(fileBackendPossible: true), isNull);
      });
    }

    test('in a sandbox a locked collection found first still fails', () {
      login.locked = true;
      keyring.failures['search'] = _noBus;
      expect(
        outcomeOf(() => read(fileBackendPossible: true)),
        SecretStoreOutcome.mayBeLocked,
      );
    });

    test('the error names the lookup', () {
      login.locked = true;
      try {
        read();
        fail('completed');
      } on SecretStoreError catch (e) {
        expect(e.function, 'secret_password_lookup_sync');
      }
    });
  });

  group('mayUseFileBackend', () {
    test('a desktop session: no', () {
      expect(
        mayUseFileBackend(
          environment: <String, String>{'HOME': '/home/u'},
          flatpakInfoExists: false,
        ),
        isFalse,
      );
    });

    test('a Flatpak, a snap, or SECRET_BACKEND with any value: yes', () {
      expect(
        mayUseFileBackend(
          environment: <String, String>{},
          flatpakInfoExists: true,
        ),
        isTrue,
      );
      expect(
        mayUseFileBackend(
          environment: <String, String>{'SNAP_NAME': 'tool'},
          flatpakInfoExists: false,
        ),
        isTrue,
      );
      for (final String value in <String>['file', 'service', '']) {
        expect(
          mayUseFileBackend(
            environment: <String, String>{'SECRET_BACKEND': value},
            flatpakInfoExists: false,
          ),
          isTrue,
        );
      }
    });
  });

  group('classifySecretStoreFailure of an outcome', () {
    test('locked or unreachable on every platform, never unavailable', () {
      for (final SecretStoreOutcome outcome in SecretStoreOutcome.values) {
        final SecretStoreError error = outcomeError('dlopen', outcome, 'm');
        for (final String platform in <String>['linux', 'macOS', 'windows']) {
          expect(
            classifySecretStoreFailure(error, platform: platform),
            switch (outcome) {
              SecretStoreOutcome.lockedItem ||
              SecretStoreOutcome.mayBeLocked => SecretStoreFailure.locked,
              SecretStoreOutcome.stillThere ||
              SecretStoreOutcome.unverified => SecretStoreFailure.unreachable,
            },
          );
        }
      }
    });

    test('without an outcome, the old rules (control)', () {
      expect(
        classifySecretStoreFailure(_noBus, platform: 'linux'),
        SecretStoreFailure.unavailable,
      );
    });
  });
}
