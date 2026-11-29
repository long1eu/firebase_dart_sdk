// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

part of 'field_value.dart';

/// A wrapper for reference values in Firestore.
class ReferenceValue extends FieldValue {
  /// Creates a reference to the document [key] of the database [databaseId].
  const ReferenceValue(this.databaseId, this.key);

  /// Creates a reference to the document [key] of the database [databaseId].
  factory ReferenceValue.valueOf(DatabaseId databaseId, DocumentKey key) {
    return ReferenceValue(databaseId, key);
  }

  /// The database the referenced document belongs to.
  final DatabaseId databaseId;

  /// The key of the referenced document.
  final DocumentKey key;

  @override
  int get typeOrder => FieldValue.typeOrderReference;

  @override
  DocumentKey get value => key;

  @override
  int compareTo(FieldValue other) {
    if (other is ReferenceValue) {
      final int cmp = databaseId.compareTo(other.databaseId);
      return cmp != 0 ? cmp : key.compareTo(other.key);
    } else {
      return defaultCompareTo(other);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReferenceValue &&
          runtimeType == other.runtimeType &&
          databaseId == other.databaseId &&
          key == other.key;

  @override
  int get hashCode => databaseId.hashCode ^ key.hashCode;
}
