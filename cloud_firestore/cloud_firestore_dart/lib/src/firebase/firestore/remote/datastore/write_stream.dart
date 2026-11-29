// File created by
// Lung Razvan <long1eu>
// on 02/12/2019

part of 'datastore.dart';

/// The stream that sends mutation batches to the backend and receives their results. A handshake
/// (the first request, which carries no mutations) must complete before mutations can be written.
/// Mirrors the Android SDK's `WriteStream`.
class WriteStream extends BaseStream<proto.WriteRequest, proto.WriteResponse> {
  /// Creates a write stream on [client] that schedules its timers on [scheduler] and encodes with
  /// [serializer].
  factory WriteStream({
    required FirestoreClient client,
    required TaskScheduler scheduler,
    required RemoteSerializer serializer,
  }) {
    // ignore: close_sinks
    final StreamController<StreamEvent> controller =
        StreamController<StreamEvent>.broadcast();
    return WriteStream.test(client, scheduler, serializer, controller);
  }

  /// Creates a write stream that publishes on [eventsController]. For tests, which inject their own
  /// controller.
  @visibleForTesting
  WriteStream.test(
    FirestoreClient client,
    TaskScheduler scheduler,
    RemoteSerializer serializer,
    StreamController<StreamEvent> eventsController,
  ) : _client = client,
      _serializer = serializer,
      super(
        eventsController,
        scheduler,
        TaskId.writeStreamIdle,
        TaskId.writeStreamConnectionBackoff,
        TaskId.writeStreamHealthCheck,
      );

  @override
  final FirestoreClient _client;
  final RemoteSerializer _serializer;

  @override
  CallReleaser get _callReleaser => _client.callReleaser;

  /// Last received stream token from the server.
  ///
  /// Used to acknowledge which responses the client has processed. Stream
  /// tokens are opaque checkpoint markers whose only real value is their
  /// inclusion in the next request. [BaseStream] implementations manage
  /// propagating of this value from responses to the next request.
  ///
  /// NOTE: A null streamToken is not allowed: use the empty array for the unset
  /// value.
  Uint8List lastStreamToken = emptyStreamToken;

  /// Tracks whether or not a handshake has been successfully exchanged and the
  /// stream is ready to accept mutations.
  bool handshakeComplete = false;

  @override
  Future<ResponseStream<proto.WriteResponse>> _buildCall(
    Stream<proto.WriteRequest> requests,
  ) {
    return _client.write(requests);
  }

  @override
  Future<void> start() {
    handshakeComplete = false;
    return super.start();
  }

  @override
  void _onData(proto.WriteResponse response) {
    super._onData(response);
    if (_state != State.closing) {
      lastStreamToken = Uint8List.fromList(response.streamToken);

      if (!handshakeComplete) {
        // The first response is the handshake response
        handshakeComplete = true;

        addEvent(const HandshakeCompleteEvent());
      } else {
        // A successful first write response means the stream is healthy.
        //
        // Note, that we could consider a successful handshake healthy, however,
        // the write itself might be causing an error we want to back off from.
        _backoff.reset();

        final SnapshotVersion commitVersion = _serializer.decodeVersion(
          response.commitTime,
        );
        final List<MutationResult> results = response.writeResults
            .map(
              (proto.WriteResult proto) =>
                  _serializer.decodeMutationResult(proto, commitVersion),
            )
            .toList();

        addEvent(OnWriteResponse(commitVersion, results));
      }
    }
  }

  @override
  void tearDown() {
    if (handshakeComplete) {
      // Send an empty write request to the backend to indicate imminent stream
      // closure. This allows the backend to clean up resources.
      writeMutations(<Mutation>[]);
    }
  }

  /// Sends an initial streamToken to the server, performing the handshake
  /// required. Subsequent [writeMutations] calls should wait until
  /// [HandshakeCompleteEvent] is emitted.
  void writeHandshake() {
    assert(isOpen, 'Writing handshake requires an opened stream');
    assert(!handshakeComplete, 'Handshake already completed');

    // TODO(long1eu): Support stream resumption. We intentionally do not set the
    //  stream token on the handshake, ignoring any stream token we might have.
    writeRequest(proto.WriteRequest()..database = _serializer.databaseName);
  }

  /// Sends a list of mutations to the Firestore backend to apply
  void writeMutations(List<Mutation> mutations) {
    assert(isOpen, 'Writing mutations requires an opened stream');
    assert(
      handshakeComplete,
      'Handshake must be complete before writing mutations',
    );

    final proto.WriteRequest request = proto.WriteRequest.create()
      ..streamToken = lastStreamToken
      ..writes.addAll(mutations.map(_serializer.encodeMutation))
      ..freeze();
    writeRequest(request);
  }

  /// The empty stream token.
  static final Uint8List emptyStreamToken = Uint8List(0);
}

/// The handshake request was acknowledged, so the stream accepts mutations. Carries no data.
class HandshakeCompleteEvent extends StreamEvent {
  /// Creates the event; it carries no data, as the handshake response only matters by arriving.
  const HandshakeCompleteEvent();
}

/// A write response arrived for a batch of mutations.
class OnWriteResponse extends StreamEvent {
  /// Creates a response event for the commit [version] and the per-mutation [results].
  const OnWriteResponse(this.version, this.results);

  /// The commit version reported by the backend for the batch.
  final SnapshotVersion version;

  /// The result of each mutation of the batch, in the order the mutations were sent.
  final List<MutationResult> results;
}
