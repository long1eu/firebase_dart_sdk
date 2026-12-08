// Copyright 2026 Google LLC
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

import 'package:cloud_firestore_dart/src/firebase/firestore/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/aggregate_field.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/aggregate_query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart'
    as core;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/user_data.dart'
    show UserDataParseAccumulator, UserDataParseContext, UserDataSource;
import 'package:cloud_firestore_dart/src/firebase/firestore/distance_measure.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/document_reference.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/field_value.dart'
    show FieldValue, FieldValueInternal;
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart'
    as model;
import 'package:cloud_firestore_dart/src/firebase/firestore/model/resource_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/expression.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/pipeline.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/query_to_pipeline.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/stage.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_value.dart';
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/index.dart'
    as pb;
import 'package:meta/meta.dart';

/// The sources of a pipeline: what the [PipelineSource] of
/// `package:cloud_firestore_dart/pipelines.dart` and the one of
/// `package:cloud_firestore_dart/lite_pipelines.dart` have in common. [P] is
/// the pipeline type the sources start.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
abstract class BasePipelineSource<P extends BasePipeline<P>> {
  /// A source for pipelines. Use `firestore.pipeline()` instead.
  @internal
  BasePipelineSource();

  /// The database the pipelines run against.
  @internal
  DatabaseId get modelDatabaseId;

  /// The pipeline made of the single stage [stage].
  @internal
  P start(Stage stage);

  /// The path of [collection] if it is a collection reference of this
  /// library (after checking that it is of this database), otherwise null.
  @internal
  String? collectionReferencePath(Object collection);

  /// The path of [document] if it is a document reference of this library
  /// (after checking that it is of this database), otherwise null.
  @internal
  String? documentReferencePath(Object document);

  /// Reads the documents of one collection: a slash-separated path
  /// (`String`) or a [CollectionReference].
  ///
  /// With [forceIndex] the server uses the index with that name.
  P collection(
    Object collection, {
    String? forceIndex,
    Map<String, Object?>? rawOptions,
  }) {
    final String path = collection is String
        ? collection
        : collectionReferencePath(collection) ??
              (throw ArgumentError(
                'collection() takes a path or a CollectionReference, but '
                'got: $collection',
              ));
    final ResourcePath resourcePath = _parsePath(path, 'collection');
    if (resourcePath.length.isEven) {
      throw ArgumentError(
        'Invalid collection path ($path). A collection path must have an '
        'odd number of segments.',
      );
    }
    return start(
      Stage(
        'collection',
        args: <pb.Value Function(PipelineEncoder)>[
          (_) => relativeReferenceValue(resourcePath.canonicalString),
        ],
        options: _forceIndex(forceIndex),
        rawOptions: rawOptions,
      ),
    );
  }

  /// Reads the documents of every collection with the id [collectionId],
  /// wherever it is in the database.
  P collectionGroup(
    String collectionId, {
    String? forceIndex,
    Map<String, Object?>? rawOptions,
  }) {
    if (collectionId.isEmpty || collectionId.contains('/')) {
      throw ArgumentError(
        "Invalid collection id '$collectionId'. A collection id must not be "
        "empty and must not contain '/'.",
      );
    }
    return start(
      Stage(
        'collection_group',
        args: <pb.Value Function(PipelineEncoder)>[
          (_) => pb.Value()..referenceValue = '',
          (_) => stringValue(collectionId),
        ],
        options: _forceIndex(forceIndex),
        rawOptions: rawOptions,
      ),
    );
  }

  /// Reads every document of the database.
  P database({Map<String, Object?>? rawOptions}) {
    return start(Stage('database', rawOptions: rawOptions));
  }

  /// Reads the given documents: slash-separated paths (`String`) or
  /// [DocumentReference]s.
  P documents(List<Object> documents, {Map<String, Object?>? rawOptions}) {
    if (documents.isEmpty) {
      throw ArgumentError('documents() needs at least one document.');
    }
    final List<String> paths = <String>[];
    for (final Object document in documents) {
      final String path = document is String
          ? document
          : documentReferencePath(document) ??
                (throw ArgumentError(
                  'documents() takes paths and DocumentReferences, but got: '
                  '$document',
                ));
      final ResourcePath resourcePath = _parsePath(path, 'documents');
      if (resourcePath.length.isOdd) {
        throw ArgumentError(
          'Invalid document path ($path). A document path must have an even '
          'number of segments.',
        );
      }
      if (paths.contains(resourcePath.canonicalString)) {
        // As the JS SDK's DocumentsSource.
        throw ArgumentError(
          'Duplicate document paths are not allowed in documents(): $path',
        );
      }
      paths.add(resourcePath.canonicalString);
    }
    return start(
      Stage(
        'documents',
        args: <pb.Value Function(PipelineEncoder)>[
          for (final String path in paths) (_) => relativeReferenceValue(path),
        ],
        rawOptions: rawOptions,
      ),
    );
  }

  /// Uses the given maps as the input, without reading the database. Values
  /// may be [Expression]s, also inside nested maps and lists.
  P literals(
    List<Map<String, Object?>> documents, {
    Map<String, Object?>? rawOptions,
  }) {
    for (final Map<String, Object?> document in documents) {
      _validateLiteral(
        document,
        UserDataParseAccumulator(UserDataSource.argument).rootContext,
      );
    }
    final List<Map<String, Expression>> encoded = documents
        .map(
          (Map<String, Object?> document) => <String, Expression>{
            for (final MapEntry<String, Object?> entry in document.entries)
              entry.key: toExpression(entry.value),
          },
        )
        .toList(growable: false);
    return start(
      Stage(
        'literals',
        args: <pb.Value Function(PipelineEncoder)>[
          for (final Map<String, Expression> document in encoded)
            (PipelineEncoder encoder) => encodeExpressionMap(encoder, document),
        ],
        rawOptions: rawOptions,
      ),
    );
  }

  /// Rejects, with the path of the field, what Android's `LiteralsSource`
  /// and JS's `encodeLiteralDocument` reject in a literal document: an empty
  /// field name at any depth, and a `FieldValue` sentinel.
  static void _validateLiteral(Object? value, UserDataParseContext context) {
    if (value is Map) {
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        final Object? key = entry.key;
        // toExpression rejects keys that are not strings.
        if (key is String) {
          _validateLiteral(entry.value, context.childContextForSegment(key));
        }
      }
    } else if (value is List) {
      for (int i = 0; i < value.length; i++) {
        _validateLiteral(value[i], context.childContextForArrayIndex(i));
      }
    } else if (value is FieldValue) {
      throw context.createError(
        '${value.methodName}() can only be used with set() and update()',
      );
    }
  }

  /// Reads the documents of the subcollection [path] of the document that an
  /// enclosing pipeline is processing.
  ///
  /// The returned pipeline cannot be executed on its own; use it as a
  /// subquery, with [Pipeline.toArrayExpression] or
  /// [Pipeline.toScalarExpression]:
  ///
  /// ```dart
  /// firestore.pipeline().collection('books').addFields([
  ///   firestore.pipeline().subcollection('reviews')
  ///       .select(['stars']).toArrayExpression().as('stars'),
  /// ]);
  /// ```
  P subcollection(String path, {Map<String, Object?>? rawOptions}) {
    final ResourcePath resourcePath = _parsePath(path, 'subcollection');
    if (resourcePath.length.isEven) {
      throw ArgumentError(
        'Invalid subcollection path ($path). A collection path must have '
        'an odd number of segments.',
      );
    }
    return start(
      Stage(
        'subcollection',
        args: <pb.Value Function(PipelineEncoder)>[
          (_) => stringValue(resourcePath.canonicalString),
        ],
        rawOptions: rawOptions,
      ),
    );
  }

  /// The pipeline of the classic [query], see `createFrom`.
  @internal
  P fromCoreQuery(core.Query query) => queryToPipeline(this, query);

  /// The pipeline of a classic aggregation over [query], see
  /// `createFromAggregateQuery`.
  @internal
  P fromAggregation(
    core.Query query,
    List<AggregateField> aggregateFields,
    Map<String, AggregateField>? aliases,
  ) {
    final Map<String, AggregateField> fields =
        aliases ??
        <String, AggregateField>{
          for (final AggregateField field in aggregateFields)
            field.alias: field,
        };
    AggregateFunction convert(AggregateField aggregate) {
      if (aggregate is CountAggregateField) {
        return AggregateFunction('count');
      }
      final Field field = Field(
        model.FieldPath.fromServerFormat(aggregate.fieldPath),
      );
      return aggregate is SumAggregateField ? field.sum() : field.average();
    }

    return fromCoreQuery(query).aggregate(<AliasedAggregate>[
      for (final MapEntry<String, AggregateField> entry in fields.entries)
        // The server reads an alias as a field path; this keeps a name with
        // dots or other special characters one field.
        convert(
          entry.value,
        ).as(model.FieldPath.fromSingleSegment(entry.key).canonicalString),
    ]);
  }

  static Map<String, pb.Value Function(PipelineEncoder)> _forceIndex(
    String? forceIndex,
  ) {
    return <String, pb.Value Function(PipelineEncoder)>{
      if (forceIndex != null) 'force_index': (_) => stringValue(forceIndex),
    };
  }

  /// Resolves the `collection` argument of the `insert` and `upsert` stages
  /// to a path relative to the database root.
  @internal
  String collectionPath(Object collection, String method) {
    final String path = collection is String
        ? collection
        : collectionReferencePath(collection) ??
              (throw ArgumentError(
                '$method() takes a path or a CollectionReference as the '
                'collection, but got: $collection',
              ));
    final ResourcePath resourcePath = _parsePath(path, method);
    if (resourcePath.length.isEven) {
      throw ArgumentError(
        'Invalid collection path ($path). A collection path must have an '
        'odd number of segments.',
      );
    }
    return resourcePath.canonicalString;
  }

  static ResourcePath _parsePath(String path, String method) {
    if (path.contains('//')) {
      throw ArgumentError(
        'Invalid path ($path). Paths must not contain // in them.',
      );
    }
    final ResourcePath resourcePath = ResourcePath.fromString(path);
    if (resourcePath.isEmpty) {
      throw ArgumentError('$method() needs a non-empty path.');
    }
    return resourcePath;
  }

  /// Fails if [other] is not the database of this source; [type] names the
  /// argument that is checked.
  @internal
  void validateDatabase(DatabaseId other, String type) {
    final DatabaseId own = modelDatabaseId;
    if (other != own) {
      throw ArgumentError(
        'Invalid $type. The project ID '
        '("${other.projectId}") or the database ("${other.databaseId}") '
        'does not match the project ID ("${own.projectId}") and database '
        '("${own.databaseId}") of the target database of this Pipeline.',
      );
    }
  }
}

/// Chooses where a [Pipeline] reads its input from. Get one with
/// `firestore.pipeline()`.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
class PipelineSource extends BasePipelineSource<Pipeline> {
  /// A source for pipelines over the given database. Use `firestore.pipeline()`
  /// instead.
  @internal
  PipelineSource(this._firestore);

  final FirebaseFirestore _firestore;

  @internal
  @override
  DatabaseId get modelDatabaseId => _firestore.modelDatabaseId;

  @internal
  @override
  Pipeline start(Stage stage) => Pipeline(_firestore, <Stage>[stage]);

  @internal
  @override
  String? collectionReferencePath(Object collection) {
    if (collection is! CollectionReference) {
      return null;
    }
    validateDatabase(
      collection.firestore.modelDatabaseId,
      'CollectionReference',
    );
    return collection.path;
  }

  @internal
  @override
  String? documentReferencePath(Object document) {
    if (document is! DocumentReference) {
      return null;
    }
    validateDatabase(document.firestore.modelDatabaseId, 'DocumentReference');
    return document.path;
  }

  /// Creates the pipeline that returns the same documents, in the same
  /// order, as the classic [query].
  Pipeline createFrom(Query<Object?> query) {
    validateDatabase(query.firestore.modelDatabaseId, 'Query');
    return fromCoreQuery(query.query);
  }

  /// Creates the pipeline that computes the aggregations of the classic
  /// [aggregateQuery] (`query.count()`, `query.aggregate(...)`).
  ///
  /// The single result has one field per aggregation, named after the alias
  /// given to `aggregateWithAliases`, or `count`, `sum_<field>` and
  /// `average_<field>` without aliases.
  Pipeline createFromAggregateQuery(AggregateQuery aggregateQuery) {
    validateDatabase(aggregateQuery.query.firestore.modelDatabaseId, 'Query');
    return fromAggregation(
      aggregateQuery.query.query,
      aggregateQuery.aggregateFields,
      aggregateQuery.aliases,
    );
  }

  /// Creates the pipeline that returns the same documents, nearest first, as
  /// the classic vector query [vectorQuery] (`query.findNearest(...)`).
  ///
  /// A `distanceThreshold` becomes a filter that computes the distance again
  /// with the matching distance function.
  Pipeline createFromVectorQuery(VectorQuery vectorQuery) {
    final Field vectorField = Field(vectorQuery.vectorField.internalPath);
    Pipeline pipeline = createFrom(vectorQuery.query).findNearest(
      vectorField,
      vectorQuery.queryVector,
      vectorQuery.distanceMeasure,
      limit: vectorQuery.limit,
      distanceField: vectorQuery.distanceResultField,
    );
    final double? threshold = vectorQuery.distanceThreshold;
    if (threshold != null) {
      final VectorValue vector = vectorQuery.queryVector;
      switch (vectorQuery.distanceMeasure) {
        case DistanceMeasure.euclidean:
          pipeline = pipeline.where(
            vectorField.euclideanDistance(vector).lessThanOrEqual(threshold),
          );
          break;
        case DistanceMeasure.cosine:
          pipeline = pipeline.where(
            vectorField.cosineDistance(vector).lessThanOrEqual(threshold),
          );
          break;
        case DistanceMeasure.dotProduct:
          // A larger dot product means more similar.
          pipeline = pipeline.where(
            vectorField.dotProduct(vector).greaterThanOrEqual(threshold),
          );
          break;
      }
    }
    return pipeline;
  }
}
