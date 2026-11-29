// File created by
// Lung Razvan <long1eu>
// on 13/03/2020

import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/online_state.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_store.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/memory/memory_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_data.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_purpose.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/datastore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_event.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_store.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/watch_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:grpc/grpc.dart';
import 'package:rxdart/subjects.dart';
import 'package:test/test.dart';

import '../../../../util/test_util.dart';
import 'mock_datastore.dart';

// ignore_for_file: cascade_invocations
void main() {
  test('testRemoteStoreStreamStopsWhenNetworkUnreachable', () async {
    final TaskScheduler scheduler = TaskScheduler('');
    final MockDatastore datastore = MockDatastore(scheduler);
    final BehaviorSubject<bool> onNetworkConnected =
        BehaviorSubject<bool>.seeded(true);
    final Persistence persistence =
        MemoryPersistence.createEagerGcMemoryPersistence();
    await persistence.start();

    final LocalStore localStore = LocalStore(persistence, User.unauthenticated);
    await localStore.start();
    final MockRemoteStoreCallback callback = MockRemoteStoreCallback();
    final RemoteStore remoteStore = RemoteStore(
        callback, localStore, datastore, onNetworkConnected, scheduler);

    // An active listen and a pending write, so that both streams are in use.
    await localStore.writeLocally(<Mutation>[
      setMutation('foo/bar', map(<String>['a', 'b']))
    ]);
    await remoteStore.start();
    await remoteStore
        .listen(QueryData(query('foo').toTarget(), 2, 1, QueryPurpose.listen));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(datastore.writesSent, 1);
    expect(datastore.isWatchStreamOpen, isTrue);
    final int watchRequests = datastore.watchStreamRequestCount;
    final int writeRequests = datastore.writeStreamRequestCount;

    // The network becomes unreachable: nothing happens until it is reachable again.
    await remoteStore.onNetworkConnectivityChanged(isConnected: false);
    expect(datastore.watchStreamRequestCount, watchRequests);
    expect(datastore.writeStreamRequestCount, writeRequests);

    // When it is reachable again, both streams are torn down and set up again: the target is watched again and the
    // pending write is sent again.
    await remoteStore.onNetworkConnectivityChanged(isConnected: true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(datastore.isWatchStreamOpen, isTrue);
    expect(datastore.watchStreamRequestCount, greaterThan(watchRequests));
    expect(datastore.writeStreamRequestCount, greaterThan(writeRequests));
    expect(datastore.writesSent, 1);
    // The backend sees the remote target id that the listen of target 2 was mapped to.
    expect(remoteStore.getRemoteTargetId(2), isNotNull);
    expect(datastore.activeTargets.keys, <int?>[
      remoteStore.getRemoteTargetId(2),
    ]);

    await remoteStore.shutdown();
    await onNetworkConnected.close();
  });

  test('an error for an earlier listen of a target does not reject the new listen',
      () async {
    final TaskScheduler scheduler = TaskScheduler('');
    final MockDatastore datastore = MockDatastore(scheduler)
      ..allowUnlistedTargetRemoval = true;
    final BehaviorSubject<bool> onNetworkConnected =
        BehaviorSubject<bool>.seeded(true);
    final Persistence persistence =
        MemoryPersistence.createEagerGcMemoryPersistence();
    await persistence.start();
    final LocalStore localStore = LocalStore(persistence, User.unauthenticated);
    await localStore.start();
    final _RecordingCallback callback = _RecordingCallback();
    final RemoteStore remoteStore = RemoteStore(
        callback, localStore, datastore, onNetworkConnected, scheduler);
    await remoteStore.start();
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 50));
    QueryData target() =>
        QueryData(query('foo').toTarget(), 2, 1, QueryPurpose.listen);

    await remoteStore.listen(target());
    await settle();
    final int first = remoteStore.getRemoteTargetId(2)!;
    await datastore.writeWatchChange(
      WatchChangeWatchTargetChange(WatchTargetChangeType.added, <int>[first]),
      SnapshotVersion.none,
    );
    await settle();

    // Every listen gets a fresh remote target id of the same parity as the SDK target id.
    await remoteStore.stopListening(2);
    expect(remoteStore.getRemoteTargetId(2), isNull);
    await remoteStore.listen(target());
    await settle();
    final int second = remoteStore.getRemoteTargetId(2)!;
    expect(second, isNot(first));
    expect(first.isEven, isTrue);
    expect(second.isEven, isTrue);
    expect(datastore.activeTargets.keys, <int>[second]);

    // The backend fails the first listen after the client listened again: the current listen is not affected.
    await datastore.writeWatchChange(
      WatchChangeWatchTargetChange(
        WatchTargetChangeType.removed,
        <int>[first],
        Uint8List(0),
        GrpcError.resourceExhausted(),
      ),
      SnapshotVersion.none,
    );
    await settle();
    expect(callback.rejectedListens, isEmpty);
    expect(remoteStore.getRemoteTargetId(2), second);

    // An error for the current listen rejects it, with the SDK target id.
    await datastore.writeWatchChange(
      WatchChangeWatchTargetChange(
        WatchTargetChangeType.removed,
        <int>[second],
        Uint8List(0),
        GrpcError.resourceExhausted(),
      ),
      SnapshotVersion.none,
    );
    await settle();
    expect(callback.rejectedListens, <int>[2]);
    expect(remoteStore.getRemoteTargetId(2), isNull);

    await remoteStore.shutdown();
    await onNetworkConnected.close();
  });

  // firebase-js-sdk #8145 (onWatchStreamConnected): the client is online as
  // soon as the watch stream is connected, before the backend sent anything.
  test('a connected watch stream sets the online state before any message',
      () async {
    final TaskScheduler scheduler = TaskScheduler('');
    final MockDatastore datastore = MockDatastore(scheduler);
    final BehaviorSubject<bool> onNetworkConnected =
        BehaviorSubject<bool>.seeded(true);
    final Persistence persistence =
        MemoryPersistence.createEagerGcMemoryPersistence();
    await persistence.start();
    final LocalStore localStore = LocalStore(persistence, User.unauthenticated);
    await localStore.start();
    final _OnlineStateCallback callback = _OnlineStateCallback();
    final RemoteStore remoteStore = RemoteStore(
        callback, localStore, datastore, onNetworkConnected, scheduler);
    await remoteStore.start();
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 50));

    await remoteStore.listen(
        QueryData(query('foo').toTarget(), 2, 1, QueryPurpose.listen));
    await settle();
    expect(callback.states, isNot(contains(OnlineState.online)));

    datastore.connectWatchStream();
    await settle();
    expect(callback.states.last, OnlineState.online);

    await remoteStore.shutdown();
    await onNetworkConnected.close();
  });

  test('the empty write stream token is empty', () {
    expect(WriteStream.emptyStreamToken, isEmpty);
  });

  test('a connectivity change resets the backoff of the streams', () async {
    final TaskScheduler scheduler = TaskScheduler('');
    final MockDatastore datastore = MockDatastore(scheduler);
    final BehaviorSubject<bool> onNetworkConnected =
        BehaviorSubject<bool>.seeded(true);
    final Persistence persistence =
        MemoryPersistence.createEagerGcMemoryPersistence();
    await persistence.start();
    final RemoteStore remoteStore = RemoteStore(
      MockRemoteStoreCallback(),
      LocalStore(persistence, User.unauthenticated),
      datastore,
      onNetworkConnected,
      scheduler,
      networkDebounce: Duration.zero,
    );
    await remoteStore.enableNetwork();

    // Android calls inhibitBackoff() on both streams, otherwise a stream that
    // is waiting for its backoff would delay the reconnection.
    onNetworkConnected.add(true);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(datastore.watchStreamInhibitBackoffCount, 1);
    expect(datastore.writeStreamInhibitBackoffCount, 1);

    await remoteStore.shutdown();
    await onNetworkConnected.close();
  });
}

class MockRemoteStoreCallback implements RemoteStoreCallback {
  @override
  Future<void> handleRemoteEvent(RemoteEvent remoteEvent) async {}

  @override
  Future<void> handleRejectedListen(int targetId, GrpcError error) async {}

  @override
  Future<void> handleSuccessfulWrite(
      MutationBatchResult successfulWrite) async {}

  @override
  Future<void> handleRejectedWrite(int batchId, GrpcError error) async {}

  @override
  Future<void> handleOnlineStateChange(OnlineState onlineState) async {}

  @override
  ImmutableSortedSet<DocumentKey> Function(int targetId)
      get getRemoteKeysForTarget => (int targetId) => DocumentKey.emptyKeySet;
}

class _RecordingCallback extends MockRemoteStoreCallback {
  final List<int> rejectedListens = <int>[];

  @override
  Future<void> handleRejectedListen(int targetId, GrpcError error) async {
    rejectedListens.add(targetId);
  }
}

class _OnlineStateCallback extends MockRemoteStoreCallback {
  final List<OnlineState> states = <OnlineState>[];

  @override
  Future<void> handleOnlineStateChange(OnlineState onlineState) async {
    states.add(onlineState);
  }
}
