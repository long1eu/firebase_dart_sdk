// File created by
// Lung Razvan <long1eu>
// on 02/12/2019

part of 'datastore.dart';

/// The stream that carries listen requests (targets to add or remove) to the backend and delivers the resulting watch
/// changes. Mirrors the Android SDK's `WatchStream`.
class WatchStream
    extends BaseStream<proto.ListenRequest, proto.ListenResponse> {
  /// Creates a watch stream on [client] that schedules its timers on [scheduler] and decodes responses with
  /// [serializer].
  factory WatchStream({
    required FirestoreClient client,
    required TaskScheduler scheduler,
    required RemoteSerializer serializer,
  }) {
    // ignore: close_sinks
    final StreamController<StreamEvent> controller =
        StreamController<StreamEvent>.broadcast();
    return WatchStream.test(client, scheduler, serializer, controller);
  }

  /// Creates a watch stream that publishes on [eventsController]. For tests, which inject their own controller.
  @visibleForTesting
  WatchStream.test(
    FirestoreClient client,
    TaskScheduler scheduler,
    RemoteSerializer serializer,
    StreamController<StreamEvent> eventsController,
  ) : _client = client,
      _serializer = serializer,
      super(
        eventsController,
        scheduler,
        TaskId.listenStreamIdle,
        TaskId.listenStreamConnectionBackoff,
        TaskId.listenStreamHealthCheck,
      );

  @override
  final FirestoreClient _client;
  final RemoteSerializer _serializer;

  @override
  CallReleaser get _callReleaser => _client.callReleaser;

  @override
  Future<ResponseStream<proto.ListenResponse>> _buildCall(
    Stream<proto.ListenRequest> requests,
  ) async {
    return _client.listen(requests);
  }

  /// Registers interest in the results of the given query.
  ///
  /// If the query includes a `resumeToken` it will be included in the request.
  /// Results that affect the query will be streamed back as [WatchChange]
  /// messages that reference the `targetId` included in query.
  void watchQuery(QueryData queryData) {
    hardAssert(isOpen, 'Watching queries requires an open stream');

    final proto.ListenRequest request = proto.ListenRequest.create()
      ..database = _serializer.databaseName
      ..addTarget = _serializer.encodeTarget(queryData)
      ..labels.addAll(_serializer.encodeListenRequestLabels(queryData));
    writeRequest(request);
  }

  /// Unregisters interest in the results of the query associated with the given
  /// target id.
  void unwatchTarget(int targetId) {
    hardAssert(isOpen, 'Unwatching targets requires an open stream');

    final proto.ListenRequest request = proto.ListenRequest.create()
      ..database = _serializer.databaseName
      ..removeTarget = targetId
      ..freeze();
    writeRequest(request);
  }

  @override
  void _onData(proto.ListenResponse response) {
    super._onData(response);
    // A successful response means the stream is healthy, also one that is skipped below.
    _backoff.reset();

    final WatchChange? watchChange = _serializer.decodeWatchChange(response);
    if (watchChange == null) {
      // Nor is a snapshot version read from it: its meaning is unknown.
      Log.w(
        '$runtimeType',
        '($hashCode) Ignoring a listen response this version does not know '
            '(${response.hasTargetChange() ? 'target change type' : 'response type'}).',
      );
      return;
    }
    final SnapshotVersion snapshotVersion = _serializer
        .decodeVersionFromListenResponse(response);

    addEvent(OnWatchChange(snapshotVersion, watchChange));
  }
}

/// A watch change arrived on the stream.
class OnWatchChange extends StreamEvent {
  /// Creates an event for [watchChange], decoded together with the [snapshotVersion] of its response.
  const OnWatchChange(this.snapshotVersion, this.watchChange);

  /// The snapshot version of the response: [SnapshotVersion.none] unless the response is a consistent snapshot of the
  /// whole stream.
  final SnapshotVersion snapshotVersion;

  /// The decoded change, which the remote store hands to the watch change aggregator.
  final WatchChange watchChange;
}
