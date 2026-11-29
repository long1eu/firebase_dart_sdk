// File created by
// Lung Razvan <long1eu>
// on 20/09/2018

import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/patch_mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/timestamp.dart';

/// A queue of mutations to apply to the remote store.
abstract class MutationQueue {
  /// The tag under which queue reads and writes are reported to the stats collector.
  static const String statsTag = 'mutations';

  /// Starts the mutation queue, performing any initial reads that might be
  /// required to establish invariants, etc.
  Future<void> start();

  /// Returns true if this queue contains no mutation batches.
  Future<bool> isEmpty();

  /// Returns the number of batches in this queue, without decoding them. The batches that other clients of a shared
  /// cache wrote for the same user are counted too.
  Future<int> getMutationBatchCount();

  /// Returns the highest batch id in the queue, i.e. of the newest batch that is not yet acknowledged or rejected, or
  /// [MutationBatch.unknown] if the queue is empty.
  ///
  /// With [skipOtherClients] the batches that another client of a shared cache wrote and still owns are left out (see
  /// [getNextMutationBatchAfterBatchId]).
  Future<int> getHighestUnacknowledgedBatchId({bool skipOtherClients = false});

  /// Acknowledges the given [batch].
  Future<void> acknowledgeBatch(MutationBatch batch, Uint8List streamToken);

  /// Returns the current stream token for this mutation queue.
  Uint8List get lastStreamToken;

  /// Sets the stream token for this mutation queue.
  Future<void> setLastStreamToken(Uint8List streamToken);

  /// Creates a new mutation batch and adds it to this mutation queue.
  ///
  /// [localWriteTime] The original write time of this mutation. [baseMutations]
  /// contains the mutations that are used to populate the base values when this
  /// mutation is applied locally. These mutations are used to locally overwrite
  /// values that are persisted in the remote document cache. [mutations] The
  /// user-provided mutations in this mutation batch.
  Future<MutationBatch> addMutationBatch(
    Timestamp localWriteTime,
    List<Mutation> baseMutations,
    List<Mutation> mutations,
  );

  /// Loads the mutation batch with the given [batchId].
  Future<MutationBatch?> lookupMutationBatch(int batchId);

  /// Returns the first unacknowledged mutation batch after the passed in
  /// [batchId] in the mutation queue or null if empty.
  ///
  /// [batchId] to search after, or [MutationBatch.unknown] for the first
  /// mutation in the queue.
  ///
  /// Returns the next [Mutation] or null if there wasn't one.
  ///
  /// With [skipOtherClients] the batches that another client of a shared cache wrote are skipped while that client is
  /// alive: this client does not send them, because it can not tell their owner the result (the clients do not share
  /// the state of their batches yet). Only a cache that several clients use has such batches.
  Future<MutationBatch?> getNextMutationBatchAfterBatchId(
    int batchId, {
    bool skipOtherClients = false,
  });

  /// Returns all mutation batches in the mutation queue.
  ///
  // TODO(long1eu): PERF: Current consumer only needs mutated keys; if we can
  //  provide that cheaply, we should replace this.
  Future<List<MutationBatch>> getAllMutationBatches();

  /// Finds all mutation batches that could possibly affect the given document
  /// key. Not all mutations in a batch will necessarily affect the document
  /// key, so when looping through the batch you'll need to check that the
  /// mutation itself matches the key.
  ///
  /// Note that because of this requirement implementations are free to return
  /// mutation batches that don't contain the document key at all if it's
  /// convenient.
  ///
  /// Batches are guaranteed to be sorted by batch ID.
  Future<List<MutationBatch>> getAllMutationBatchesAffectingDocumentKey(
    DocumentKey documentKey,
  );

  /// The batch with the highest id that contains a mutation of [documentKey], or null. With [beforeBatchId], the one
  /// with the highest id below [beforeBatchId]. Used by `LocalStore.mergeUnsentWrites`, which must not read every batch
  /// of a document at every write, nor for every batch when it merges the queue.
  Future<MutationBatch?> getNewestMutationBatchAffectingDocumentKey(
    DocumentKey documentKey, {
    int? beforeBatchId,
  });

  /// Finds all mutation batches that could possibly affect the given set of
  /// document keys. Not all mutations in a batch will necessarily affect each
  /// key, so when looping through the batch you'll need to check that the
  /// mutation itself matches the key.
  ///
  /// Note that because of this requirement implementations are free to return
  /// mutation batches that don't contain any of the document keys at all if
  /// it's convenient.
  ///
  /// Batches are guaranteed to be sorted by batch ID.
  Future<List<MutationBatch>> getAllMutationBatchesAffectingDocumentKeys(
    Iterable<DocumentKey> documentKeys,
  );

  /// Finds all mutation batches that could affect the results for the given
  /// query. Not all mutations in a batch will necessarily affect the query, so
  /// when looping through the batch you'll need to check that the mutation
  /// itself matches the query.
  ///
  /// Note that because of this requirement implementations are free to return
  /// mutation batches that don't match the query at all if it's convenient.
  ///
  /// Batches are guaranteed to be sorted by batch ID.
  ///
  /// NOTE: A [PatchMutation] does not need to include all fields in the query
  /// filter criteria in order to be a match (but any fields it does contain do
  /// need to match).
  Future<List<MutationBatch>> getAllMutationBatchesAffectingQuery(Query query);

  /// NOT IN THE OFFICIAL SDKS: replaces the batch of the queue that has the id of [batch] with [batch], at the same
  /// place in the queue. [batch] must change the same documents as the batch it replaces (the index of the batches by
  /// document is kept). Used by `LocalStore.mergeQueuedWrites`, which merges an unsent write into a later one in place.
  Future<void> replaceMutationBatch(MutationBatch batch);

  /// Removes the given mutation batch from the queue. This is useful in two
  /// circumstances:
  ///   * Removing applied mutations from the head of the queue
  ///   * Removing rejected mutations from anywhere in the queue
  Future<void> removeMutationBatch(MutationBatch batch);

  /// Performs a consistency check, examining the mutation queue for any leaks,
  /// if possible.
  Future<void> performConsistencyCheck();
}
