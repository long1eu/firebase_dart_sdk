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
  /// Creates a result from its parts; prefer [MutationBatchResult.create], which builds [docVersions].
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

  /// The batch that was acknowledged.
  final MutationBatch batch;

  /// The version at which the whole batch was committed (the `commitTime` of the response).
  final SnapshotVersion commitVersion;

  /// The result of each mutation of [batch], in the same order.
  final List<MutationResult> mutationResults;

  /// The token of the write stream after this acknowledgement.
  final Uint8List streamToken;

  /// The version of each document written by the batch, by key.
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
