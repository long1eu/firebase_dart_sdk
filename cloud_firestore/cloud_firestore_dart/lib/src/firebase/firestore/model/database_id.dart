// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

/// Identifies a Firestore database by its project and database ID.
///
/// Instances compare by project ID, then by database ID.
class DatabaseId implements Comparable<DatabaseId> {
  const DatabaseId._(this.projectId, this.databaseId);

  /// Returns the ID of the default database of [projectId].
  factory DatabaseId.forProject(String projectId) {
    return DatabaseId.forDatabase(projectId, defaultDatabaseId);
  }

  /// Returns the ID of the database named [databaseId] in [projectId].
  factory DatabaseId.forDatabase(String projectId, String databaseId) {
    return DatabaseId._(projectId, databaseId);
  }

  /// The ID of the database that every project has (`(default)`), used when no database is named.
  static const String defaultDatabaseId = '(default)';

  /// The Google Cloud project ID, as in `firebase_options`; the first part of the ordering and of resource names.
  final String projectId;

  /// The database name inside the project, or [defaultDatabaseId]; the second part of the ordering and of resource
  /// names.
  final String databaseId;

  @override
  int compareTo(DatabaseId other) {
    final int cmp = projectId.compareTo(other.projectId);
    return cmp != 0 ? cmp : databaseId.compareTo(other.databaseId);
  }

  @override
  String toString() => 'DatabaseId($projectId, $databaseId)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DatabaseId &&
          runtimeType == other.runtimeType &&
          projectId == other.projectId &&
          databaseId == other.databaseId;

  @override
  int get hashCode => projectId.hashCode ^ databaseId.hashCode;
}
