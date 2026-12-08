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

import 'package:cloud_firestore_dart/src/firebase/firestore/lite/aggregate.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/document_reference.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/firestore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/transaction.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/explain_options.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/expression.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/pipeline.dart'
    show BasePipeline, PipelineIndexMode;
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/pipeline_result.dart'
    show
        BasePipelineResult,
        BasePipelineSnapshot,
        PipelineExplainStats,
        decodePipelineRows;
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/pipeline_source.dart'
    show BasePipelineSource;
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/stage.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/timestamp.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:meta/meta.dart';

/// Adds [pipeline] to the Firestore Lite [FirebaseFirestore]. Importing
/// `package:cloud_firestore_dart/lite_pipelines.dart` makes it available.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
extension FirestorePipelines on FirebaseFirestore {
  /// Starts a pipeline over this database: choose a source with the returned
  /// [PipelineSource], add stages and call `execute()`.
  ///
  /// ```dart
  /// final snapshot = await firestore
  ///     .pipeline()
  ///     .collection('books')
  ///     .where(field('rating').greaterThan(4))
  ///     .execute();
  /// ```
  ///
  /// Pipelines need a Firestore **Enterprise edition** database.
  PipelineSource pipeline() => PipelineSource(this);
}

/// Chooses where a Firestore Lite [Pipeline] reads its input from. Get one
/// with `firestore.pipeline()`.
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
}

/// A query made of an ordered list of stages, executed by the server, for
/// Firestore Lite.
///
/// It has the stages and expressions of the `Pipeline` of
/// `package:cloud_firestore_dart/pipelines.dart`; [execute] sends one
/// `ExecutePipeline` request, over gRPC on native platforms and over REST on
/// the web, and returns all results at once.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
class Pipeline extends BasePipeline<Pipeline> {
  /// A pipeline over [firestore] made of [stages]. Start one with
  /// `firestore.pipeline()` instead.
  @internal
  Pipeline(this.firestore, List<Stage> stages) : super(stages);

  /// The database this pipeline runs against.
  final FirebaseFirestore firestore;

  @internal
  @override
  Pipeline withStages(List<Stage> stages) => Pipeline(firestore, stages);

  @internal
  @override
  PipelineSource get source => PipelineSource(firestore);

  /// Executes this pipeline on the server.
  ///
  /// With [atomic] the pipeline runs in a read-write transaction that is
  /// committed when it completes, so the writes of a write stage ([delete],
  /// [update], [insert], [upsert]) are applied together or not at all.
  ///
  /// With [explainOptions] the server is asked to explain how it runs the
  /// pipeline; the explanation is in [PipelineSnapshot.explainStats].
  ///
  /// Options this SDK has no parameter for go into [rawOptions].
  ///
  /// To run a pipeline inside a transaction, use `Transaction.execute`.
  Future<PipelineSnapshot> execute({
    bool atomic = false,
    PipelineIndexMode? indexMode,
    PipelineExplainOptions? explainOptions,
    Map<String, Object?>? rawOptions,
  }) async {
    checkExecutable();
    final PipelineEncoder encoder = PipelineEncoder(firestore.modelDatabaseId);
    final proto.ExecutePipelineRequest request = toExecuteRequest(
      encoder,
      atomic: atomic,
      indexMode: indexMode,
      explainOptions: explainOptions,
      rawOptions: rawOptions,
    );
    final List<proto.ExecutePipelineResponse> responses = await firestore.run(
      (Datastore datastore) => datastore.executePipeline(request),
    );
    return _decode(this, encoder.serializer, responses);
  }
}

/// One row produced by a Firestore Lite pipeline.
///
/// A result is a document while the pipeline only filters, sorts and limits;
/// then `ref`, `id`, `createTime` and `updateTime` are set. After a stage that
/// builds new rows (`select`, `aggregate`, `distinct`, `unnest`, ...) a result
/// is a plain map and those are null. References in the data are Firestore
/// Lite [DocumentReference]s.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
class PipelineResult
    extends BasePipelineResult<DocumentReference<Map<String, Object?>>> {
  /// A result with the decoded fields of one row. Created by the SDK.
  @internal
  PipelineResult(
    this._firestore,
    super.fields, {
    super.key,
    super.createTime,
    super.updateTime,
  });

  final FirebaseFirestore _firestore;

  @internal
  @override
  Object get owner => _firestore;

  @internal
  @override
  DocumentReference<Map<String, Object?>> referenceFor(DocumentKey key) =>
      DocumentReference<Map<String, Object?>>(key, _firestore);
}

/// The results of executing a Firestore Lite pipeline.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
class PipelineSnapshot extends BasePipelineSnapshot<Pipeline, PipelineResult> {
  /// The [results] of [pipeline]. Created by the SDK.
  @internal
  PipelineSnapshot(
    super.pipeline,
    super.results, {
    super.executionTime,
    super.explainStats,
  });
}

/// Adds [execute] to the Firestore Lite [Transaction]. Importing
/// `package:cloud_firestore_dart/lite_pipelines.dart` makes it available.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
extension TransactionPipelines on Transaction {
  /// Executes [pipeline] on the server inside this transaction. Only in a
  /// read-only transaction (`runTransaction(..., readOnly: true)`): the
  /// pipeline reads the snapshot of the database that every read of the
  /// transaction sees.
  ///
  /// In a read-write transaction, or for a pipeline with a write stage
  /// (`delete`, `update`, `insert`, `upsert`), the returned Future fails with
  /// a `FirestoreException` with code `invalidArgument`, as for
  /// `Transaction.getQuery`.
  ///
  /// [indexMode], [explainOptions] and [rawOptions] are as for
  /// [Pipeline.execute].
  ///
  /// PORTING NOTE: the JS client SDK has no pipelines in transactions; the
  /// main library of this package has the same method.
  Future<PipelineSnapshot> execute(
    Pipeline pipeline, {
    PipelineIndexMode? indexMode,
    PipelineExplainOptions? explainOptions,
    Map<String, Object?>? rawOptions,
  }) async {
    if (!identical(pipeline.firestore, firestore)) {
      throw ArgumentError(
        'Provided pipeline is from a different Cloud Firestore instance.',
      );
    }
    pipeline
      ..checkExecutable()
      ..checkNoWriteStage();
    final PipelineEncoder encoder = PipelineEncoder(firestore.modelDatabaseId);
    final proto.ExecutePipelineRequest request = pipeline.toExecuteRequest(
      encoder,
      indexMode: indexMode,
      explainOptions: explainOptions,
      rawOptions: rawOptions,
    );
    final List<proto.ExecutePipelineResponse> responses = await coreTransaction
        .executePipeline(request);
    return _decode(pipeline, encoder.serializer, responses);
  }
}

PipelineSnapshot _decode(
  Pipeline pipeline,
  RemoteSerializer serializer,
  List<proto.ExecutePipelineResponse> responses,
) {
  return decodePipelineRows<PipelineSnapshot, PipelineResult>(
    serializer,
    responses,
    row:
        (
          ObjectValue fields,
          DocumentKey? key,
          Timestamp? createTime,
          Timestamp? updateTime,
        ) => PipelineResult(
          pipeline.firestore,
          fields,
          key: key,
          createTime: createTime,
          updateTime: updateTime,
        ),
    snapshot:
        (
          List<PipelineResult> results,
          Timestamp? executionTime,
          PipelineExplainStats? explainStats,
        ) => PipelineSnapshot(
          pipeline,
          results,
          executionTime: executionTime,
          explainStats: explainStats,
        ),
  );
}
