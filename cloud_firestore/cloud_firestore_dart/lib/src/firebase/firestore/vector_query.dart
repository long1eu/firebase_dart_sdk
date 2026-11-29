// Copyright 2024 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
library;

import 'package:cloud_firestore_dart/src/firebase/firestore/distance_measure.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/query_document_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_query_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_value.dart';

/// The maximum number of nearest neighbours a vector query may request.
const int maxVectorQueryLimit = 1000;

/// The maximum number of dimensions of a query vector.
const int maxVectorQueryDimensions = 2048;

/// A query that finds the documents whose vector field is closest to a given
/// query vector. Create one with [Query.findNearest].
///
/// Vector queries are always executed on the server: they fail with an
/// `unavailable` error when the client is offline. Results are ordered by
/// distance, nearest first.
///
/// ```dart
/// final VectorQuerySnapshot nearest = await firestore
///     .collection('items')
///     .where('category', isEqualTo: 'shoes')
///     .findNearest(
///       'embedding',
///       <double>[0.1, 0.2, 0.3],
///       5,
///       DistanceMeasure.cosine,
///       distanceResultField: 'distance',
///     )
///     .get();
/// for (final QueryDocumentSnapshot<Object?> doc in nearest) {
///   print('${doc.id}: ${doc.get('distance')}');
/// }
/// ```
///
/// The filters of the query run first; documents without a vector in the
/// field are skipped. The local cache is not used and not updated, and there
/// is no listener for a vector query. On a real database the field needs a
/// vector index, which you create with the Google Cloud tools.
///
/// The JS client SDK has no `findNearest` on a classic query (there it is a
/// pipeline stage); this follows the Android SDK.
class VectorQuery<T> {
  /// Validates the arguments and creates the query.
  VectorQuery._(
    this.query,
    this.vectorField,
    this.queryVector,
    this.limit,
    this.distanceMeasure, {
    this.distanceResultField,
    this.distanceThreshold,
  }) {
    if (limit <= 0 || limit > maxVectorQueryLimit) {
      throw ArgumentError(
        'Invalid vector query: limit must be a positive integer of no more than $maxVectorQueryLimit, but was $limit.',
      );
    }
    if (queryVector.length == 0) {
      throw ArgumentError(
        'Invalid vector query: the query vector must not be empty.',
      );
    }
    if (queryVector.length > maxVectorQueryDimensions) {
      throw ArgumentError(
        'Invalid vector query: the query vector must have no more than $maxVectorQueryDimensions dimensions, but had ${queryVector.length}.',
      );
    }
    final String? resultField = distanceResultField;
    if (resultField != null && resultField.isEmpty) {
      throw ArgumentError(
        'Invalid vector query: distanceResultField must not be empty.',
      );
    }
    final double? threshold = distanceThreshold;
    if (threshold != null && threshold.isNaN) {
      throw ArgumentError(
        'Invalid vector query: distanceThreshold must not be NaN.',
      );
    }
  }

  /// The query whose results are searched: its filters select the
  /// candidates.
  final Query<T> query;

  /// The field holding the vectors to search.
  final FieldPath vectorField;

  /// The vector to find the nearest neighbours of, with between 1 and 2048
  /// dimensions.
  final VectorValue queryVector;

  /// The maximum number of results, between 1 and 1000.
  final int limit;

  /// How the distance between vectors is measured.
  final DistanceMeasure distanceMeasure;

  /// If set, the computed distance is written to this field of each result
  /// (only in the results, not in the stored documents). Read it with
  /// `doc.get(field)`.
  final String? distanceResultField;

  /// If set, only documents within this distance of [queryVector] are
  /// returned.
  ///
  /// For [DistanceMeasure.euclidean] and [DistanceMeasure.cosine] these are
  /// documents whose distance is at most the threshold. For
  /// [DistanceMeasure.dotProduct], a similarity where larger is closer, they
  /// are documents whose value is at least the threshold.
  final double? distanceThreshold;

  /// Executes the query on the server and returns the nearest documents,
  /// nearest first.
  ///
  /// The returned future fails with a [FirestoreException]: with code
  /// `unavailable` when the client is offline, with `failedPrecondition` when
  /// the instance was terminated, and with the code of any other error of the
  /// backend. It is not retried.
  Future<VectorQuerySnapshot<T>> get() async {
    final List<Document> docs = await query.firestore.client.runVectorQuery(
      query.query,
      this,
    );
    return VectorQuerySnapshotInternal.create<T>(
      this,
      docs
          .map(
            (Document doc) => QueryDocumentSnapshotInternal.fromDocument<T>(
              query.firestore,
              doc,
              fromCache: false,
              hasPendingWrites: false,
              converter: query.converter,
            ),
          )
          .toList(growable: false),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VectorQuery &&
          query == other.query &&
          vectorField == other.vectorField &&
          queryVector == other.queryVector &&
          limit == other.limit &&
          distanceMeasure == other.distanceMeasure &&
          distanceResultField == other.distanceResultField &&
          distanceThreshold == other.distanceThreshold;

  @override
  int get hashCode => Object.hash(
    query,
    vectorField,
    queryVector,
    limit,
    distanceMeasure,
    distanceResultField,
    distanceThreshold,
  );
}

/// Members of [VectorQuery] for the SDK itself. Not exported by the public libraries.
extension VectorQueryInternal<T> on VectorQuery<T> {
  /// Validates the arguments and creates the query.
  static VectorQuery<T> create<T>(
    Query<T> query,
    FieldPath vectorField,
    VectorValue queryVector,
    int limit,
    DistanceMeasure distanceMeasure, {
    String? distanceResultField,
    double? distanceThreshold,
  }) => VectorQuery<T>._(
    query,
    vectorField,
    queryVector,
    limit,
    distanceMeasure,
    distanceResultField: distanceResultField,
    distanceThreshold: distanceThreshold,
  );
}
