// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_collections.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:firebase_app_dart/internal.dart';

/// The outcome of a batch of mutations that the backend acknowledged.
class MutationBatchResult {
  /// Plain constructor; [docVersions] must match [mutationResults], which [MutationBatchResult.create] guarantees.
  const MutationBatchResult(
    this.batch,
    this.commitVersion,
    this.mutationResults,
    this.streamToken,
    this.docVersions,
  );

  /// Creates a new [MutationBatchResult] for the given [batch] and `results`.
  /// There must be one result for each mutation in the batch. This factory caches a
  /// document=>version mapping (as [docVersions]).
  factory MutationBatchResult.create(
    MutationBatch batch,
    SnapshotVersion commitVersion,
    List<MutationResult> mutationResults,
    Uint8List streamToken,
  ) {
    hardAssertLazy(
      batch.mutations.length == mutationResults.length,
      () =>
          'Mutations sent ${batch.mutations.length} must equal results received '
          '${mutationResults.length}',
    );

    ImmutableSortedMap<DocumentKey, SnapshotVersion> docVersions =
        DocumentCollections.emptyVersionMap();

    final List<Mutation> mutations = batch.mutations;
    for (int i = 0; i < mutations.length; i++) {
      docVersions = docVersions.insert(
        mutations[i].key,
        mutationResults[i].version,
      );
    }
    return MutationBatchResult(
      batch,
      commitVersion,
      mutationResults,
      streamToken,
      docVersions,
    );
  }

  /// The batch the backend acknowledged.
  final MutationBatch batch;

  /// The time the backend committed the whole batch (`commitTime` of the write response).
  final SnapshotVersion commitVersion;

  /// One result per mutation of [batch], in the same order as [MutationBatch.mutations].
  final List<MutationResult> mutationResults;

  /// The token the write stream returned with this acknowledgement; the stream resumes from it after a reconnect.
  final Uint8List streamToken;

  /// The version the batch gave to each document it wrote, taken from the result of the mutation for that key.
  final ImmutableSortedMap<DocumentKey, SnapshotVersion> docVersions;

  @override
  String toString() {
    return (ToStringHelper(runtimeType)
          ..add('batch', batch)
          ..add('commitVersion', commitVersion)
          ..add('mutationResults', mutationResults)
          ..add('streamToken', streamToken)
          ..add('docVersions', docVersions))
        .toString();
  }
}
