// What a transaction handler returns. JS: `api/Reference_impl.ts` (`runTransaction`, `undefined` to abort);
// Android: `Transaction.java` (`Result`, `success`, `abort`); FlutterFire: `transaction.dart`.
library;

import 'package:meta/meta.dart';

/// The answer of a `TransactionHandler`: write a new value with [Transaction.success], or stop with
/// [Transaction.abort].
///
/// The two answers are [TransactionSuccess] and [TransactionAbort], so a test can `switch` over a
/// handler's answer. Adding a subtype is a breaking change and ships only in a major release.
///
/// ```dart
/// final TransactionResult result = await db.ref('counters/likes').runTransaction(
///   (Object? current) => Transaction.success(((current as num?) ?? 0) + 1),
/// );
/// ```
@immutable
sealed class Transaction {
  const Transaction._();

  /// Commits [value], and [priority] when given, as the location's new data. Without [priority] the
  /// location keeps its current priority, unless [value] is a map with a `.priority` key
  /// (`DatabaseReference.set` removes it). The value follows the rules of `DatabaseReference.set`; it may
  /// hold `ServerValue` placeholders. An invalid value or priority throws neither here nor at
  /// `runTransaction`: the transaction aborts and its Future fails with the [ArgumentError].
  const factory Transaction.success(Object? value, {Object? priority}) =
      TransactionSuccess;

  /// Stops the transaction with no write: the `TransactionResult` has `committed` false and the snapshot
  /// the handler last saw.
  const factory Transaction.abort() = TransactionAbort;
}

/// The [Transaction.success] answer: commit [value] and [priority].
final class TransactionSuccess extends Transaction {
  /// The same as [Transaction.success].
  const TransactionSuccess(this.value, {this.priority}) : super._();

  /// The value to commit; it may hold `ServerValue` placeholders.
  final Object? value;

  /// The priority to commit; null keeps the location's current priority.
  final Object? priority;
}

/// The [Transaction.abort] answer: stop with no write.
final class TransactionAbort extends Transaction {
  /// The same as [Transaction.abort].
  const TransactionAbort() : super._();
}

/// The client's view of a [Transaction]. Not exported.
@internal
extension TransactionInternals on Transaction {
  /// Whether the handler aborted.
  bool get aborted => this is TransactionAbort;

  /// The value to commit; null when [aborted].
  Object? get value => switch (this) {
    TransactionSuccess(:final Object? value) => value,
    TransactionAbort() => null,
  };

  /// The priority to commit, or null to keep none.
  Object? get priority => switch (this) {
    TransactionSuccess(:final Object? priority) => priority,
    TransactionAbort() => null,
  };
}
