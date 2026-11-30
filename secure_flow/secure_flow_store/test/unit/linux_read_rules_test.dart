import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:secure_flow_store/src/linux/read_rules.dart';
import 'package:test/test.dart';

const SecretStoreError _timeout = SecretStoreError(
  function: 'secret_service_search_sync',
  domain: 'g-dbus-error-quark',
  status: 12,
  message: 'timeout',
);

void main() {
  group('a lookup that found nothing', () {
    String? resolve({
      ItemSearch? Function()? search,
      bool? Function()? defaultLocked,
      String? Function()? again,
    }) => resolveEmptyLookup(
      search: search ?? () => ItemSearch.none,
      defaultLocked: defaultLocked ?? () => false,
      lookupAgain: again ?? () => fail('looked up again'),
    );

    SecretStoreFailure failureOf(void Function() call) {
      try {
        call();
      } on SecretStoreError catch (e) {
        return classifySecretStoreFailure(e, platform: 'linux');
      }
      fail('no error');
    }

    test('no item, default collection unlocked: no secret', () {
      expect(resolve(), isNull);
    });

    test('a locked item in any collection: locked', () {
      expect(
        failureOf(() => resolve(search: () => ItemSearch.locked)),
        SecretStoreFailure.locked,
      );
    });

    test('a locked item while the default collection is unlocked: locked', () {
      // The item is in a locked collection that is not the default one.
      expect(
        failureOf(
          () => resolve(
            search: () => ItemSearch.locked,
            defaultLocked: () => false,
          ),
        ),
        SecretStoreFailure.locked,
      );
    });

    test('no item visible, default collection locked: locked', () {
      expect(
        failureOf(() => resolve(defaultLocked: () => true)),
        SecretStoreFailure.locked,
      );
    });

    test('an item unlocked since the lookup is read again', () {
      expect(
        resolve(search: () => ItemSearch.unlocked, again: () => 'value'),
        'value',
      );
    });

    test('a failed search fails the read, it does not answer null', () {
      expect(
        () => resolve(search: () => throw _timeout),
        throwsA(same(_timeout)),
      );
    });

    test('a failed default check fails the read, it does not answer null', () {
      expect(
        () => resolve(defaultLocked: () => throw _timeout),
        throwsA(same(_timeout)),
      );
    });

    test('questions this libsecret cannot ask are skipped', () {
      expect(resolve(search: () => null, defaultLocked: () => null), isNull);
      expect(
        failureOf(() => resolve(search: () => null, defaultLocked: () => true)),
        SecretStoreFailure.locked,
      );
    });
  });

  group('an unreachable Secret Service', () {
    const SecretStoreError serviceUnknown = SecretStoreError(
      function: 'secret_password_lookup_sync',
      domain: 'g-dbus-error-quark',
      status: 2,
      message: 'The name org.freedesktop.secrets was not provided',
    );

    test('nothing owns or can start the name: unavailable', () {
      final SecretStoreError explained = explainUnreachable(
        serviceUnknown,
        () => true,
      );
      expect(explained.function, secretServiceAbsent);
      expect(
        classifySecretStoreFailure(explained, platform: 'linux'),
        SecretStoreFailure.unavailable,
      );
    });

    test('an owner, or one that can be started: still unreachable', () {
      expect(
        explainUnreachable(serviceUnknown, () => false),
        same(serviceUnknown),
      );
    });

    test('when the bus cannot tell: still unreachable', () {
      expect(
        explainUnreachable(serviceUnknown, () => null),
        same(serviceUnknown),
      );
    });

    test('other failures are not asked about', () {
      const SecretStoreError locked = SecretStoreError(
        function: 'secret_password_store_sync',
        domain: 'secret-error',
        status: 2,
        message: 'locked',
      );
      expect(
        explainUnreachable(locked, () => fail('asked the bus')),
        same(locked),
      );
    });
  });
}
