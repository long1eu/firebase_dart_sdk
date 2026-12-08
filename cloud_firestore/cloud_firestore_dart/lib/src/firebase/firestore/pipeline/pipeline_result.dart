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

import 'package:cloud_firestore_dart/src/firebase/firestore/document_reference.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart'
    as model;
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/expression.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/pipeline.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/timestamp.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:meta/meta.dart';
import 'package:protobuf/protobuf.dart' show InvalidProtocolBufferException;

/// One row produced by a pipeline: what the [PipelineResult] of
/// `package:cloud_firestore_dart/pipelines.dart` and the one of
/// `package:cloud_firestore_dart/lite_pipelines.dart` have in common. [R] is
/// the document reference type of the library.
///
/// A result is a document while the pipeline only filters, sorts and limits;
/// then [ref], [id], [createTime] and [updateTime] are set. After a stage that
/// builds new rows (`select`, `aggregate`, `distinct`, `unnest`, ...) a result
/// is a plain map and those are null.
///
/// The BSON types of Enterprise edition databases are returned as their value
/// classes (`Int32Value`, `Decimal128Value`, ...).
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
abstract class BasePipelineResult<R extends Object> {
  /// A result with the decoded fields of one row. Created by the SDK.
  @internal
  BasePipelineResult(
    this._fields, {
    DocumentKey? key,
    this.createTime,
    this.updateTime,
  }) : _key = key;

  final ObjectValue _fields;
  final DocumentKey? _key;

  /// The database instance this result was read from.
  @internal
  Object get owner;

  /// A reference of this library to the document [key].
  @internal
  R referenceFor(DocumentKey key);

  /// When the document was created, or null if this result is not a document.
  final Timestamp? createTime;

  /// When the document was last updated, or null if this result is not a
  /// document.
  final Timestamp? updateTime;

  /// The document this result was read from, or null if this result is not a
  /// document.
  R? get ref {
    final DocumentKey? key = _key;
    return key == null ? null : referenceFor(key);
  }

  /// The id of the document, or null if this result is not a document.
  String? get id => _key?.path.last;

  /// All fields of this result.
  Map<String, Object?> data() => _convertObject(_fields);

  /// The value of [field], a dot-separated `String`, a [FieldPath] or a
  /// [Field]; null if the result has no such field.
  Object? get(Object field) {
    final model.FieldPath path;
    if (field is Field) {
      path = field.path;
    } else if (field is FieldPath) {
      path = field.internalPath;
    } else if (field is String) {
      path = FieldPath.fromString(field).internalPath;
    } else {
      throw ArgumentError(
        'A field must be a String, a FieldPath or a Field, but got: $field',
      );
    }
    final FieldValue? value = _fields.get(path);
    return value == null ? null : _convertValue(value);
  }

  Object? _convertValue(FieldValue value) {
    if (value is ObjectValue) {
      return _convertObject(value);
    } else if (value is ArrayValue) {
      return value.internalValue.map(_convertValue).toList();
    } else if (value is ReferenceValue) {
      return referenceFor(value.value);
    } else {
      return value.value;
    }
  }

  Map<String, Object?> _convertObject(ObjectValue value) {
    return <String, Object?>{
      for (final MapEntry<String, FieldValue> entry in value.internalValue)
        entry.key: _convertValue(entry.value),
    };
  }

  @override
  String toString() => 'PipelineResult{ref: ${_key?.path}, data: ${data()}}';
}

/// One row produced by a pipeline.
///
/// A result is a document while the pipeline only filters, sorts and limits;
/// then `ref`, `id`, `createTime` and `updateTime` are set. After a stage that
/// builds new rows (`select`, `aggregate`, `distinct`, `unnest`, ...) a result
/// is a plain map and those are null.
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
      DocumentReferenceInternal.create<Map<String, Object?>>(key, _firestore);
}

/// Whether [left] and [right] are the same row: the same document (or both
/// not documents) of the same database instance, with equal data. The read
/// times are not compared.
bool pipelineResultEqual(
  BasePipelineResult<Object> left,
  BasePipelineResult<Object> right,
) {
  if (identical(left, right)) {
    return true;
  }
  return left._key == right._key &&
      (left._key == null || identical(left.owner, right.owner)) &&
      left._fields == right._fields;
}

/// The results of executing a pipeline: what the [PipelineSnapshot] of
/// `package:cloud_firestore_dart/pipelines.dart` and the one of
/// `package:cloud_firestore_dart/lite_pipelines.dart` have in common.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
abstract class BasePipelineSnapshot<
  P extends BasePipeline<P>,
  R extends BasePipelineResult<Object>
> {
  /// The [results] of [pipeline]. Created by the SDK.
  @internal
  BasePipelineSnapshot(
    this.pipeline,
    List<R> results, {
    this.executionTime,
    this.explainStats,
  }) : results = List<R>.unmodifiable(results);

  /// The pipeline that produced these results.
  final P pipeline;

  /// The results, in the order the server returned them.
  final List<R> results;

  /// The time at which the results are valid. Null when the server did not
  /// report one.
  final Timestamp? executionTime;

  /// What the server reported about how it ran the pipeline, or null if it
  /// reported nothing.
  ///
  /// The server only explains a pipeline when asked to with the
  /// `explainOptions` of `execute`. The Enterprise emulator never sends an
  /// explanation.
  final PipelineExplainStats? explainStats;

  @override
  String toString() =>
      'PipelineSnapshot{executionTime: $executionTime, size: ${results.length}}';
}

/// The results of executing a pipeline.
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

/// The explanation of a pipeline execution, as sent by the server.
///
/// **Preview, Enterprise only**: the Pipelines API is experimental, may change
/// in any release and needs a Firestore Enterprise edition database.
class PipelineExplainStats {
  /// Wraps the `Any` message of the response.
  @internal
  PipelineExplainStats(this.typeUrl, List<int> value)
    : value = List<int>.unmodifiable(value);

  /// The type of the message in [value], for example
  /// `type.googleapis.com/google.protobuf.StringValue`.
  final String typeUrl;

  /// The serialized message of the server.
  final List<int> value;

  /// The explanation as text (plain text or JSON, depending on the requested
  /// output format), or null if the server sent something other than a
  /// string.
  String? get text {
    if (!typeUrl.endsWith('/google.protobuf.StringValue')) {
      return null;
    }
    try {
      return proto.StringValue.fromBuffer(value).value;
    } on InvalidProtocolBufferException {
      return null;
    } on ArgumentError {
      // protobuf 6.1.0 reports some malformed lengths with a RangeError or an
      // ArgumentError instead (see parseStoredProto).
      return null;
    }
  }

  @override
  String toString() => 'PipelineExplainStats{${text ?? typeUrl}}';
}

/// Builds a snapshot from the responses of an `ExecutePipeline` call.
@internal
PipelineSnapshot decodePipelineResponses(
  Pipeline pipeline,
  FirebaseFirestore firestore,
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
          firestore,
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

/// Decodes the responses of an `ExecutePipeline` call: every document becomes
/// a [row], and the rows, the execution time and the explanation a
/// [snapshot]. Shared by the main library and Firestore Lite.
@internal
S decodePipelineRows<S, R>(
  RemoteSerializer serializer,
  List<proto.ExecutePipelineResponse> responses, {
  required R Function(
    ObjectValue fields,
    DocumentKey? key,
    Timestamp? createTime,
    Timestamp? updateTime,
  )
  row,
  required S Function(
    List<R> results,
    Timestamp? executionTime,
    PipelineExplainStats? explainStats,
  )
  snapshot,
}) {
  Timestamp? executionTime;
  final List<R> results = <R>[];
  PipelineExplainStats? explainStats;
  for (final proto.ExecutePipelineResponse response in responses) {
    // Like the other SDKs, report the time of the first response.
    if (executionTime == null && response.hasExecutionTime()) {
      executionTime = serializer.decodeTimestamp(response.executionTime);
    }
    if (response.hasExplainStats() && response.explainStats.hasData()) {
      explainStats = PipelineExplainStats(
        response.explainStats.data.typeUrl,
        response.explainStats.data.value,
      );
    }
    for (final proto.Document document in response.results) {
      results.add(
        row(
          serializer.decodeMapFields(document.fields),
          document.name.isEmpty ? null : serializer.decodeKey(document.name),
          document.hasCreateTime()
              ? serializer.decodeTimestamp(document.createTime)
              : null,
          document.hasUpdateTime()
              ? serializer.decodeTimestamp(document.updateTime)
              : null,
        ),
      );
    }
  }
  return snapshot(results, executionTime, explainStats);
}
