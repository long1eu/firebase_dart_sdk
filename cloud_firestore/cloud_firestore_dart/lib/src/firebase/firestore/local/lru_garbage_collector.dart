// File created by
// Lung Razvan <long1eu>
// on 20/09/2018

import 'dart:async';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/listent_sequence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/lru_delegate.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_data.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:collection/collection.dart';
import 'package:firebase_app_dart/internal.dart';

import 'local_store.dart';

/// Implements the steps for LRU garbage collection.
class LruGarbageCollector {
  /// Creates a collector that reads and removes cache entries through [delegate] and is tuned by [_params].
  LruGarbageCollector(this.delegate, this._params);

  /// The persistence-specific part of the collector: it counts and removes targets and documents by sequence number and
  /// reports the cache size.
  final LruDelegate delegate;
  final LruGarbageCollectorParams _params;

  /// A helper method to create a new scheduler.
  LruGarbageCollectorScheduler newScheduler(
    TaskScheduler scheduler,
    LocalStore localStore,
  ) {
    return LruGarbageCollectorScheduler(this, localStore, scheduler);
  }

  /// Given a percentile of target to collect, returns the number of targets to collect.
  Future<int> calculateQueryCount(int percentile) async {
    final int targetCount = await delegate.getSequenceNumberCount();
    return ((percentile / 100.0) * targetCount).toInt();
  }

  /// Returns the nth sequence number, counting in order from the smallest.
  Future<int> getNthSequenceNumber(int count) async {
    if (count == 0) {
      return ListenSequence.invalid;
    }
    final _RollingSequenceNumberBuffer buffer = _RollingSequenceNumberBuffer(
      count,
    );
    await delegate.forEachTarget(
      (QueryData queryData) => buffer.addElement(queryData.sequenceNumber),
    );
    await delegate.forEachOrphanedDocumentSequenceNumber(buffer.addElement);
    return buffer.maxValue;
  }

  /// Removes targets with a sequence number equal to or less than the given upper bound, and removes document
  /// associations with those targets.
  Future<int> removeTargets(int upperBound, Set<int> activeTargetIds) {
    return delegate.removeTargets(upperBound, activeTargetIds);
  }

  /// Removes documents that have a sequence number equal to or less than the upper bound and are not otherwise pinned.
  Future<int> removeOrphanedDocuments(int upperBound) {
    return delegate.removeOrphanedDocuments(upperBound);
  }

  /// Runs one collection unless it is disabled or the cache is smaller than the minimum byte threshold, in which case
  /// it
  /// returns [LruGarbageCollectorResults.didNotRun]. Targets in [activeTargetIds] are never removed.
  Future<LruGarbageCollectorResults> collect(Set<int> activeTargetIds) async {
    if (_params.minBytesThreshold ==
        LruGarbageCollectorParams._collectionDisabled) {
      Log.d('LruGarbageCollector', 'Garbage collection skipped; disabled');
      return LruGarbageCollectorResults.didNotRun;
    }

    final int cacheSize = await byteSize;
    if (cacheSize < _params.minBytesThreshold) {
      Log.d(
        'LruGarbageCollector',
        'Garbage collection skipped; Cache size $cacheSize is lower than threshold ${_params.minBytesThreshold}',
      );
      return LruGarbageCollectorResults.didNotRun;
    } else {
      return _runGarbageCollection(activeTargetIds);
    }
  }

  Future<LruGarbageCollectorResults> _runGarbageCollection(
    Set<int> liveTargetIds,
  ) async {
    final DateTime startTs = DateTime.now();
    int sequenceNumbers = await calculateQueryCount(
      _params.percentileToCollect,
    );
    // Cap at the configured max
    if (sequenceNumbers > _params.maximumSequenceNumbersToCollect) {
      Log.d(
        'LruGarbageCollector',
        'Capping sequence numbers to collect down to the maximum of ${_params.maximumSequenceNumbersToCollect} from '
            '$sequenceNumbers',
      );
      sequenceNumbers = _params.maximumSequenceNumbersToCollect;
    }
    final DateTime countedTargetsTs = DateTime.now();

    final int upperBound = await getNthSequenceNumber(sequenceNumbers);
    final DateTime foundUpperBoundTs = DateTime.now();

    final int numTargetsRemoved = await removeTargets(
      upperBound,
      liveTargetIds,
    );
    final DateTime removedTargetsTs = DateTime.now();

    final int numDocumentsRemoved = await removeOrphanedDocuments(upperBound);
    final DateTime removedDocumentsTs = DateTime.now();

    if (Log.isDebugEnabled) {
      final StringBuffer desc = StringBuffer('LRU Garbage Collection:\n')
        ..writeln(
          '\tCounted targets in ${countedTargetsTs.difference(startTs)}',
        )
        ..writeln(
          '\tDetermined least recently used $sequenceNumbers sequence numbers in '
          '${foundUpperBoundTs.difference(countedTargetsTs)}',
        )
        ..writeln(
          '\tRemoved $numTargetsRemoved targets in ${removedTargetsTs.difference(foundUpperBoundTs)}',
        )
        ..writeln(
          '\tRemoved $numDocumentsRemoved documents in ${removedDocumentsTs.difference(removedTargetsTs)}',
        )
        ..writeln('Total Duration: ${removedDocumentsTs.difference(startTs)}');

      Log.d('LruGarbageCollector', desc);
    }
    return LruGarbageCollectorResults(
      hasRun: true,
      sequenceNumbersCollected: sequenceNumbers,
      targetsRemoved: numTargetsRemoved,
      documentsRemoved: numDocumentsRemoved,
    );
  }

  /// The current size of the cache in bytes, as the delegate measures it.
  Future<int> get byteSize => delegate.byteSize;
}

/// Used to calculate the nth sequence number. Keeps a rolling buffer of the lowest n values passed to [addElement], and
/// finally reports the largest of them in [maxValue].
class _RollingSequenceNumberBuffer {
  _RollingSequenceNumberBuffer(this.maxElements)
    : queue = PriorityQueue<int>(comparator);

  final PriorityQueue<int> queue;
  final int maxElements;

  // Invert the comparison because we want to keep the smallest values.
  static int comparator(int a, int b) => b.compareTo(a);

  void addElement(int sequenceNumber) {
    if (queue.length < maxElements) {
      queue.add(sequenceNumber);
    } else {
      final int highestValue = queue.first;
      if (sequenceNumber < highestValue) {
        queue
          ..removeFirst()
          ..add(sequenceNumber);
      }
    }
  }

  int get maxValue => queue.first;
}

/// The tuning of the LRU collector: when it starts, and how much of the cache one run may remove.
class LruGarbageCollectorParams {
  /// Creates params with the given limits, which default to a 100 MB threshold, the least recently used 10 percent of
  /// the
  /// sequence numbers, and at most 1000 of them per run.
  const LruGarbageCollectorParams({
    this.minBytesThreshold = _defaultCacheSizeBytes,
    this.percentileToCollect = _defaultCollectionPercentile,
    this.maximumSequenceNumbersToCollect = _defaultMaxSequenceNumbersToCollect,
  });

  /// Creates params that turn the collector off: [LruGarbageCollector.collect] then never runs.
  LruGarbageCollectorParams.disabled()
    : this(
        minBytesThreshold: _collectionDisabled,
        percentileToCollect: 0,
        maximumSequenceNumbersToCollect: 0,
      );

  /// Creates the default params with [cacheSizeBytes] as the threshold, which may be [Settings.cacheSizeUnlimited] to
  /// disable collection.
  LruGarbageCollectorParams.withCacheSizeBytes(int cacheSizeBytes)
    : this(minBytesThreshold: cacheSizeBytes);

  /// The cache size in bytes below which no collection runs; [Settings.cacheSizeUnlimited] disables collection.
  final int minBytesThreshold;

  /// The share, in percent, of the sequence numbers (oldest first) that one run collects.
  final int percentileToCollect;

  /// The most sequence numbers one run collects, whatever [percentileToCollect] gives.
  final int maximumSequenceNumbersToCollect;

  static const int _collectionDisabled = Settings.cacheSizeUnlimited;

  static const int _defaultCacheSizeBytes = 100 * 1024 * 1024; // 100mb
  /// The following two constants are estimates for how we want to tune the garbage collector. If we encounter a large
  /// cache, we don't want to spend a large chunk of time GCing all of it, we would rather make some progress and then
  /// try again later. We also don't want to collect everything that we possibly could, as our thesis is that recently
  /// used items are more likely to be used again.
  static const int _defaultCollectionPercentile = 10;

  static const int _defaultMaxSequenceNumbersToCollect = 1000;
}

/// What one collection did.
class LruGarbageCollectorResults {
  /// Creates the result of a run.
  const LruGarbageCollectorResults({
    required this.hasRun,
    required this.sequenceNumbersCollected,
    required this.targetsRemoved,
    required this.documentsRemoved,
  });

  /// The result of a call that skipped the collection (disabled, or the cache was under the threshold).
  static const LruGarbageCollectorResults didNotRun =
      LruGarbageCollectorResults(
        hasRun: false,
        sequenceNumbersCollected: 0,
        targetsRemoved: 0,
        documentsRemoved: 0,
      );

  /// Whether a collection was actually run.
  final bool hasRun;

  /// How many of the oldest sequence numbers the run covered; the largest of them was the upper bound of the removal.
  final int sequenceNumbersCollected;

  /// How many query targets the run removed.
  final int targetsRemoved;

  /// How many orphaned documents the run removed.
  final int documentsRemoved;

  @override
  String toString() {
    return (ToStringHelper(LruGarbageCollectorResults)
          ..add('hasRun', hasRun)
          ..add('sequenceNumbersCollected', sequenceNumbersCollected)
          ..add('targetsRemoved', targetsRemoved)
          ..add('documentsRemoved', documentsRemoved))
        .toString();
  }
}

/// This class is responsible for the scheduling of LRU garbage collection. It handles checking whether or not GC is
/// enabled, as well as which delay to use before the next run.
class LruGarbageCollectorScheduler {
  /// Creates a scheduler that runs [_garbageCollector] against [_localStore] on [_scheduler]. It does nothing until
  /// [start] is called.
  LruGarbageCollectorScheduler(
    this._garbageCollector,
    this._localStore,
    this._scheduler,
  );

  final LruGarbageCollector _garbageCollector;
  final LocalStore _localStore;
  final TaskScheduler _scheduler;

  bool _hasRun = false;
  bool _stopped = false;
  TimerTask? _gcTask;

  /// Incremented by every [start]: a run of an earlier start that finishes afterwards does not schedule another one.
  int _generation = 0;

  /// Whether the scheduler was started and not stopped since.
  bool get started => _gcTask != null && !_stopped;

  /// How long we wait to try running LRU GC after SDK initialization.
  static const Duration _initialGcDelay = Duration(minutes: 1);

  /// Minimum amount of time between GC checks, after the first one.
  static const Duration _regularGcDelay = Duration(minutes: 5);

  /// Starts the scheduling, also after [stop] (a client that becomes the primary client of its cache again). Does
  /// nothing when it is running.
  void start() {
    if (started) {
      return;
    }
    _stopped = false;
    _generation++;
    if (_garbageCollector._params.minBytesThreshold !=
        LruGarbageCollectorParams._collectionDisabled) {
      _scheduleGC();
    }
  }

  /// Cancels the scheduled run and keeps a run that is already in flight from scheduling another one. [start] can
  /// resume
  /// it.
  void stop() {
    // A run that is already in flight must not reschedule itself afterwards.
    _stopped = true;
    _gcTask?.cancel();
    _gcTask = null;
  }

  void _scheduleGC() {
    final Duration delay = _hasRun ? _regularGcDelay : _initialGcDelay;
    final int generation = _generation;

    _gcTask = _scheduler.add(TaskId.garbageCollection, delay, () async {
      try {
        await _localStore.collectGarbage(_garbageCollector);
      } catch (e) {
        // A failed run (e.g. a locked or closed database) must not end the scheduling for the whole process. A
        // persistence that is not available right now is expected to work again (JS logs it at debug level).
        if (isRecoverablePersistenceError(e)) {
          Log.d(
            'LruGarbageCollectorScheduler',
            'Ignoring a retryable error during garbage collection: $e',
          );
        } else {
          Log.w(
            'LruGarbageCollectorScheduler',
            'Garbage collection failed: $e',
          );
        }
      }
      _hasRun = true;
      if (!_stopped && generation == _generation) {
        _scheduleGC();
      }
    });
  }
}
