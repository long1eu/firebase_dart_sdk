import 'dart:ffi';

import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:secure_flow_store/src/linux/delete_checks.dart';
import 'package:secure_flow_store/src/linux/delete_rules.dart';
import 'package:test/test.dart';

/// What a delete that ended this way says about the item.
enum _End { completed, locked, unreachable }

void main() {
  late List<String> calls;

  setUp(() => calls = <String>[]);

  /// [defaults] answers the first and the second question about the default
  /// collection; an [Exception] as an answer is thrown.
  _End end({
    required bool cleared,
    List<Object?> defaults = const <Object?>[
      DefaultCollection.unlocked,
      DefaultCollection.unlocked,
    ],
    Object? search = ItemSearch.none,
  }) {
    T? answer<T>(Object? value) =>
        value is Exception ? throw value : value as T?;
    final Iterator<Object?> collections = defaults.iterator;
    try {
      deleteVerified(
        clear: () {
          calls.add('clear');
          return cleared;
        },
        defaultCollection: () {
          calls.add('default');
          collections.moveNext();
          return answer<DefaultCollection>(collections.current);
        },
        search: () {
          calls.add('search');
          return answer<ItemSearch>(search);
        },
      );
      return _End.completed;
    } on SecretStoreError catch (e) {
      return switch (classifySecretStoreFailure(e, platform: 'linux')) {
        SecretStoreFailure.locked => _End.locked,
        SecretStoreFailure.unreachable => _End.unreachable,
        final SecretStoreFailure other => fail('$other: $e'),
      };
    }
  }

  for (final bool cleared in <bool>[true, false]) {
    group('clear returned $cleared:', () {
      test('nothing left and the default unlocked: completes, after asking '
          'for both', () {
        expect(end(cleared: cleared), _End.completed);
        expect(calls, <String>['clear', 'default', 'search', 'default']);
      });

      test('a locked match: locked', () {
        expect(end(cleared: cleared, search: ItemSearch.locked), _End.locked);
      });

      test('an unlocked match: unreachable', () {
        expect(
          end(cleared: cleared, search: ItemSearch.unlocked),
          _End.unreachable,
        );
      });

      test('the default collection locked before the search: locked', () {
        expect(
          end(
            cleared: cleared,
            defaults: <Object?>[
              DefaultCollection.locked,
              DefaultCollection.unlocked,
            ],
          ),
          _End.locked,
        );
      });

      test('the default collection locked after the search: locked', () {
        expect(
          end(
            cleared: cleared,
            defaults: <Object?>[
              DefaultCollection.unlocked,
              DefaultCollection.locked,
            ],
          ),
          _End.locked,
        );
      });

      test('no default collection: unreachable', () {
        expect(
          end(
            cleared: cleared,
            defaults: <Object?>[
              DefaultCollection.missing,
              DefaultCollection.unlocked,
            ],
          ),
          _End.unreachable,
        );
      });

      // null: the function is missing. The errors are ones that would be
      // classified as unavailable, or not at all, if they were passed on.
      const List<Exception?> failures = <Exception?>[
        null,
        SecretStoreError(function: 'f', message: 'm'),
        SecretStoreError(
          function: 'f',
          message: 'no bus',
          domain: 'g-io-error-quark',
          status: 1,
        ),
        SecretStoreError(
          function: 'f',
          message: 'cannot autolaunch',
          domain: 'g-io-error-quark',
          status: 0,
        ),
        SecretStoreError(function: 'dlopen', message: 'm'),
        SecretStoreError(
          function: 'f',
          message: 'denied',
          domain: 'g-dbus-error-quark',
          status: 9,
        ),
        FormatException('not UTF-8'),
      ];
      for (final Exception? failure in failures) {
        test('the search fails ($failure): unreachable', () {
          expect(end(cleared: cleared, search: failure), _End.unreachable);
        });

        test('the first default question fails ($failure): unreachable', () {
          expect(
            end(
              cleared: cleared,
              defaults: <Object?>[failure, DefaultCollection.unlocked],
            ),
            _End.unreachable,
          );
        });

        test('the second default question fails ($failure): unreachable', () {
          expect(
            end(
              cleared: cleared,
              defaults: <Object?>[DefaultCollection.unlocked, failure],
            ),
            _End.unreachable,
          );
        });
      }
    });
  }

  test('an error of clear is passed on, and nothing is asked', () {
    const SecretStoreError failure = SecretStoreError(
      function: 'secret_password_clear_sync',
      message: 'm',
    );
    expect(
      () => deleteVerified(
        clear: () => throw failure,
        defaultCollection: () => fail('asked'),
        search: () => fail('asked'),
      ),
      throwsA(same(failure)),
    );
  });

  test('the checks are null on a library that lacks their functions', () {
    // The Dart VM itself: it has none of libsecret's functions.
    expect(DeleteChecks.load(DynamicLibrary.executable(), (_, _) {}), isNull);
  });
}
