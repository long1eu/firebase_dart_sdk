import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_ai_dart/src/aggregate.dart';
import 'package:firebase_ai_dart/src/content.dart';
import 'package:firebase_ai_dart/src/errors.dart';
import 'package:firebase_ai_dart/src/exception.dart';
import 'package:firebase_ai_dart/src/generative_model.dart';
import 'package:firebase_ai_dart/src/request.dart';
import 'package:firebase_ai_dart/src/response.dart';
import 'package:firebase_ai_dart/src/tool.dart';
import 'package:firebase_ai_dart/src/validation.dart';

/// A conversation with a model: each send carries the history followed by the new message.
///
/// Created by `GenerativeModel.startChat`, whose requests carry the model's tools, tool
/// configuration and system instruction, and the chat's safety settings and generation
/// configuration; or by `TemplateGenerativeModel.startChat`, whose requests run a server prompt
/// template with the chat's inputs, send the contents as the template's `history`, and carry the
/// model's template tools and tool configuration. Everything below holds for both; for a template
/// chat, read `TemplateAutoFunctionDeclaration` for `AutoFunctionDeclaration`.
///
/// **Sends are serialized.** A send starts only after the previous one finished, whether it
/// completed, failed, was cancelled or timed out. [sendMessage] takes its place in the queue when
/// it is called; [sendMessageStream] when its stream is listened to, so a stream that is never
/// listened to blocks nothing. The deadline of [sendMessage] and its `abortTrigger` count from the
/// call, the deadline of [sendMessageStream] from the listen; both include the time the send waits
/// in the queue. A stream has no `abortTrigger`: cancel its subscription to abort it. A paused
/// stream keeps its place and its idle timers stop: cancel, rather than pause, a stream the app no
/// longer reads.
///
/// **History.** The message and the reply are appended together, and only when the reply's first
/// candidate has at least one part and no blocking finish reason (replies ending in `MAX_TOKENS` or
/// `OTHER` are appended). After an exception, a cancel, a timeout, a blocked prompt or a blocked
/// candidate, the history is unchanged. So it is after a [sendMessageStream] whose stream ended
/// without error but without a finish reason, unless the reply calls a function: that reply was
/// cut (see [sendMessageStream]). The history lives in memory only, and the client keeps
/// every turn: each turn resends the whole history, so long chats grow in cost; start a new chat
/// from a trimmed or summarized [history] when it grows.
///
/// **Automatic function calling.** When every function call of a reply names an
/// `AutoFunctionDeclaration` of the model's tools, the send runs those functions at the same time,
/// sends their results back as one function-response content, and continues with the model's next
/// reply; a send returns (or a stream ends) only with a reply that asks for no automatic function.
/// A reply that also calls a function without a callable is returned to the app as it is. A
/// send runs functions at most `maxTurns` times (10 by default, set on `startChat`); a reply that
/// asks for more fails the send with `function-call-limit`, its `response` holding that reply. A
/// function that throws, or returns a value JSON cannot encode, fails the send with
/// `function-failed`, its `cause` holding the error; nothing of the error is sent to the model.
/// The whole exchange (the message, each reply with its calls, each set of results and the last
/// reply) is appended to the history together, under the history rule above, applied to the last
/// reply; after a failure the history is unchanged. Each request of the exchange has its own
/// deadline from [sendMessage]'s `timeout` (the first one counting from the call); the
/// `abortTrigger` covers the whole send, but a function already running is not stopped. A
/// stream emits the chunks of every reply, the function calls included.
final class ChatSession {
  ChatSession._(this._core, this._history, this._functions, this._maxTurns);

  final ChatTarget _core;
  final List<Content> _history;
  final int _maxTurns;
  final Map<String, AutoFunction> _functions;
  Future<void> _tail = Future<void>.value();

  /// An unmodifiable copy of the history.
  List<Content> get history => List<Content>.unmodifiable(_history);

  /// Sends [message] after the history and returns the reply.
  ///
  /// [message] has role `user` (null counts as `user`), at least one part, and either only
  /// function-response parts or none. Throws [ArgumentError] otherwise, or for a negative
  /// [timeout]; `FirebaseAIException` for every failure of the call. [timeout] and [abortTrigger]
  /// are those of `GenerativeModel.generateContent`; with automatic function calling, [timeout]
  /// bounds each request of the send.
  Future<GenerateContentResponse> sendMessage(
    Content message, {
    Duration? timeout,
    Future<void>? abortTrigger,
  }) async {
    abortTrigger?.ignore();
    final Content user = _checkedMessage(message);
    AiCall call = _core.startCall(timeout, abortTrigger);
    // Read between rounds of automatic function calling, before the next request is started.
    bool aborted = false;
    if (abortTrigger != null && _functions.isNotEmpty) {
      unawaited(
        abortTrigger.then<void>(
          (_) => aborted = true,
          onError: (Object _, StackTrace _) => aborted = true,
        ),
      );
    }
    final _Slot slot = _takeSlot();
    try {
      await _waitForTurn(slot, call);
      final List<Content> turn = <Content>[user];
      for (int rounds = 0; ; rounds++) {
        final GenerateContentResponse response = await _core.generate(<Content>[
          ..._history,
          ...turn,
        ], call);
        final List<FunctionCall>? calls = _callableCalls(response);
        if (calls == null) {
          _appendTurn(turn, response);
          return response;
        }
        _checkRounds(rounds, response);
        final Content results = await _runFunctions(calls);
        turn
          ..add(_replyContent(response))
          ..add(results);
        if (aborted) {
          throw errorFromFailure(
            const TransportException(TransportFailure.cancelled),
            cancelledBy: CancelSource.abortTrigger,
          );
        }
        call = _core.startCall(timeout, abortTrigger);
      }
    } finally {
      slot.release();
    }
  }

  /// Sends [message] after the history and returns the reply as a stream of chunks.
  ///
  /// The checks of [sendMessage] are made before this method returns, and their errors are thrown
  /// synchronously. The stream is lazy: nothing is sent, no deadline runs and no place in the
  /// queue is taken until it is listened to. Unlike the stream of
  /// `GenerativeModel.generateContentStream`, it is single-subscription: a second listen throws
  /// [StateError], because it would send the message again. The history is updated from the
  /// aggregate of the chunks once the stream ended without error. The rest is as for
  /// `GenerativeModel.generateContentStream`.
  ///
  /// **A cut reply.** The server ends a reply with a finish reason, on the last chunk that has a
  /// candidate (a chunk with only `usageMetadata` may follow it). A stream that ends without
  /// error although no chunk carried one was closed part way, by the server or by something in
  /// between: the text so far is not the whole reply. No error is raised for it, as in the
  /// official SDKs. The chat stores nothing of such a turn, neither [message] nor the reply, so
  /// the next send does not give the model half an answer as its own; send the message again to
  /// ask again. A reply that calls a function is stored also without a finish reason, so that the
  /// call can be answered. To tell a cut reply from a whole one, keep the last chunk whose first
  /// candidate has a `finishReason`: there is none when the reply was cut.
  Stream<GenerateContentResponse> sendMessageStream(
    Content message, {
    Duration? timeout,
  }) {
    final Content user = _checkedMessage(message);
    _core.checkProjectId();
    checkTimeout(timeout, 'timeout');
    return _ChatStream(this, user, timeout).stream;
  }

  Content _checkedMessage(Content message) {
    checkMessage(message);
    return message.role == null
        ? Content(ContentRole.user, message.parts)
        : message;
  }

  /// Takes the next place in the queue: it starts when every earlier place was released.
  _Slot _takeSlot() {
    final Future<void> previous = _tail;
    final Completer<void> done = Completer<void>();
    _tail = previous.then((void _) => done.future);
    return _Slot(previous, done);
  }

  /// Waits until [slot] starts, failing early when [call] ends first (its deadline, its abort
  /// trigger, or the instance closing). A call that fails here is disposed.
  Future<void> _waitForTurn(_Slot slot, AiCall call) async {
    try {
      call.throwIfEnded();
      await Future.any(<Future<void>>[slot.turn, call.whenEnded]);
      call.throwIfEnded();
    } on Object {
      call.dispose();
      rethrow;
    }
  }

  /// Appends [turn] (the message, and the calls and results of automatic function calling) and the
  /// reply of [response] when [canAppendTurn] holds and the reply keeps a part once text parts
  /// with empty text and no thought signature are dropped. The same parts are dropped when a
  /// stream's chunks are aggregated, so both send kinds append the same turn.
  void _appendTurn(List<Content> turn, GenerateContentResponse response) {
    if (!canAppendTurn(response)) {
      return;
    }
    final Content reply = _replyContent(response);
    if (reply.parts.isEmpty) {
      return;
    }
    _history
      ..addAll(turn)
      ..add(reply);
  }

  /// The first candidate's content of [response], with role `model` when it has none and without
  /// text parts that have empty text and no thought signature.
  static Content _replyContent(GenerateContentResponse response) {
    final Content reply = response.candidates.first.content;
    return Content(reply.role ?? ContentRole.model, <Part>[
      for (final Part part in reply.parts)
        if (!_isEmptyTextPart(part)) part,
    ]);
  }

  static bool _isEmptyTextPart(Part part) =>
      part is TextPart && part.text.isEmpty && part.thoughtSignature == null;

  /// The function calls of [response] when every one names an automatic function; null when there
  /// is none, or when one names a function the app answers by hand.
  List<FunctionCall>? _callableCalls(GenerateContentResponse response) {
    if (_functions.isEmpty) {
      return null;
    }
    final List<FunctionCall> calls = response.functionCalls;
    if (calls.isEmpty ||
        !calls.every(
          (FunctionCall call) => _functions.containsKey(call.name),
        )) {
      return null;
    }
    return calls;
  }

  /// Throws `function-call-limit` with [response] when [rounds] functions runs already happened in
  /// this send and the limit allows no more.
  void _checkRounds(int rounds, GenerateContentResponse response) {
    if (rounds < _maxTurns) {
      return;
    }
    throw FirebaseAIException(
      code: 'function-call-limit',
      message:
          'The model asked for automatic function calls more than $_maxTurns times in one '
          'send; the history is unchanged.',
      response: response,
    );
  }

  /// Runs [calls] at the same time and returns their results as one function-response content,
  /// in the order of the calls. Throws `function-failed` for the first call, in that order, whose
  /// function threw or returned a value JSON cannot encode, after every function has finished.
  Future<Content> _runFunctions(List<FunctionCall> calls) async {
    final List<FunctionResponse> responses;
    try {
      responses = await <Future<FunctionResponse>>[
        for (final FunctionCall call in calls) _runFunction(call),
      ].wait;
    } on ParallelWaitError<List<FunctionResponse?>, List<AsyncError?>> catch (
      error
    ) {
      final AsyncError first = error.errors.firstWhere(
        (AsyncError? e) => e != null,
      )!;
      Error.throwWithStackTrace(first.error, first.stackTrace);
    }
    return Content.functionResponses(responses);
  }

  Future<FunctionResponse> _runFunction(FunctionCall call) async {
    final AutoFunction function = _functions[call.name]!;
    final Map<String, Object?> result;
    try {
      result = await Future<Map<String, Object?>>.sync(
        () => function(call.args),
      );
    } on Object catch (error, stackTrace) {
      throw FirebaseAIException(
        code: 'function-failed',
        message:
            'The automatic function "${call.name}" threw; the send failed and the history is '
            'unchanged.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
    try {
      checkFunctionResult(result, 'result');
    } on ArgumentError catch (error, stackTrace) {
      throw FirebaseAIException(
        code: 'function-failed',
        message:
            'The automatic function "${call.name}" returned a value JSON cannot encode; the '
            'send failed and the history is unchanged.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
    return FunctionResponse(call.name, result, id: call.id);
  }
}

/// What a chat sends its requests through: a model with the chat's settings, or a server prompt
/// template with the chat's inputs.
abstract interface class ChatTarget {
  /// One call, started now, as `ModelCore.startCall`.
  AiCall startCall(Duration? timeout, [Future<void>? abortTrigger]);

  /// Throws [StateError] when the app's options hold no project id, which every URL needs.
  void checkProjectId();

  /// One unary call of [contents] within [call]; disposes [call] when the request cannot be built.
  Future<GenerateContentResponse> generate(List<Content> contents, AiCall call);

  /// The checked URL and body of a stream of [contents].
  StreamRequest streamRequest(List<Content> contents);

  /// One stream call of [request] within [call], sent when listened to; [timeout], when given,
  /// replaces the idle bound as well.
  Stream<GenerateContentResponse> generateStream(
    StreamRequest request,
    AiCall call,
    Duration? timeout,
  );
}

/// The [ChatTarget] of a chat with a model: the model's requests with [settings].
final class ModelChatTarget implements ChatTarget {
  /// Sends through [core] with [settings].
  ModelChatTarget(this.core, this.settings);

  /// The model.
  final ModelCore core;

  /// The chat's settings.
  final RequestSettings settings;

  @override
  AiCall startCall(Duration? timeout, [Future<void>? abortTrigger]) =>
      core.startCall(timeout, abortTrigger);

  @override
  void checkProjectId() => core.checkProjectId();

  @override
  Future<GenerateContentResponse> generate(
    List<Content> contents,
    AiCall call,
  ) => core.generate(contents, settings, call);

  @override
  StreamRequest streamRequest(List<Content> contents) =>
      core.streamRequest(contents, settings);

  @override
  Stream<GenerateContentResponse> generateStream(
    StreamRequest request,
    AiCall call,
    Duration? timeout,
  ) => core.generateStream(request, call, timeout);

  /// The automatic functions of [tools] by name; the first declaration of a name wins.
  static Map<String, AutoFunction> autoFunctions(List<Tool>? tools) {
    final Map<String, AutoFunction> functions = <String, AutoFunction>{};
    for (final Tool tool in tools ?? const <Tool>[]) {
      if (tool is FunctionDeclarationsTool) {
        for (final FunctionDeclaration declaration in tool.declarations) {
          if (declaration is AutoFunctionDeclaration) {
            functions.putIfAbsent(declaration.name, () => declaration.callable);
          }
        }
      }
    }
    return functions;
  }
}

/// Creates a [ChatSession] sending through [target]; used by `GenerativeModel.startChat` and
/// `TemplateGenerativeModel.startChat`.
///
/// [functions] are the automatic functions by name. [maxTurns] is the number of times one send
/// may run them; checked by the caller.
ChatSession newChatSession(
  ChatTarget target, {
  required List<Content> history,
  required Map<String, AutoFunction> functions,
  required int maxTurns,
}) => ChatSession._(target, history, functions, maxTurns);

/// One place in a chat's queue.
final class _Slot {
  _Slot(this.turn, this._done);

  /// Completes when every earlier place was released.
  final Future<void> turn;
  final Completer<void> _done;

  /// Lets the next place start once the earlier ones are released too. Idempotent.
  void release() {
    if (!_done.isCompleted) {
      _done.complete();
    }
  }
}

/// The stream of one [ChatSession.sendMessageStream] call.
///
/// It takes its place in the queue when listened to, forwards the model's chunks, pause and
/// cancel, and appends the turn from the aggregate when the model's stream ends without error.
/// When the aggregate asks only for automatic functions, it runs them and starts the next round
/// with a new request, until a reply asks for none.
final class _ChatStream {
  _ChatStream(this._chat, Content message, this._timeout)
    : _turn = <Content>[message] {
    _controller = StreamController<GenerateContentResponse>(
      onListen: _onListen,
      onPause: () => _inner?.pause(),
      onResume: () => _inner?.resume(),
      onCancel: _onCancel,
      sync: true,
    );
  }

  final ChatSession _chat;

  /// The message, then the calls and results of each round of automatic function calling.
  final List<Content> _turn;
  final Duration? _timeout;
  AiCall? _call;
  late final StreamController<GenerateContentResponse> _controller;

  /// The chunks of the current round.
  final List<GenerateContentResponse> _chunks = <GenerateContentResponse>[];
  StreamSubscription<GenerateContentResponse>? _inner;
  _Slot? _slot;
  bool _cancelled = false;
  int _rounds = 0;

  Stream<GenerateContentResponse> get stream => _controller.stream;

  Future<void> _onListen() async {
    final AiCall call = _call = _chat._core.startCall(_timeout);
    final _Slot slot = _chat._takeSlot();
    _slot = slot;
    try {
      await _chat._waitForTurn(slot, call);
    } on Object catch (error) {
      _fail(error);
      return;
    }
    _startRound(call);
  }

  /// Sends the history and [_turn] within [call] and forwards the reply's chunks.
  void _startRound(AiCall call) {
    if (_cancelled) {
      call.dispose();
      _slot?.release();
      return;
    }
    final List<Content> contents = <Content>[..._chat._history, ..._turn];
    final Stream<GenerateContentResponse> source;
    try {
      final StreamRequest request = _chat._core.streamRequest(contents);
      source = _chat._core.generateStream(request, call, _timeout);
    } on Object catch (error) {
      call.dispose();
      _fail(error);
      return;
    }
    _chunks.clear();
    final StreamSubscription<GenerateContentResponse> inner = source.listen(
      _onChunk,
      onError: _onError,
      onDone: _onDone,
    );
    _inner = inner;
    if (_controller.isPaused) {
      inner.pause();
    }
  }

  void _onChunk(GenerateContentResponse chunk) {
    _chunks.add(chunk);
    _controller.add(chunk);
  }

  void _onError(Object error, StackTrace stackTrace) {
    final StreamSubscription<GenerateContentResponse>? inner = _inner;
    // Cleared first: closing the controller runs _onCancel, which then has nothing to wait on.
    _inner = null;
    inner?.cancel().ignore();
    _fail(error, stackTrace);
  }

  void _onDone() {
    // The inner stream has ended. Clearing it makes the _onCancel that closing the controller runs
    // synchronous, so the listener gets done inside close(), before the slot is released below and
    // the next send can start.
    _inner = null;
    final GenerateContentResponse? response;
    final List<FunctionCall>? calls;
    try {
      response = _chunks.isEmpty ? null : aggregateResponses(_chunks);
      calls = response == null ? null : _chat._callableCalls(response);
    } on Object catch (error, stackTrace) {
      _fail(error, stackTrace);
      return;
    }
    if (response != null && calls != null) {
      unawaited(_nextRound(response, calls));
      return;
    }
    try {
      // A reply the stream ended in the middle of is not stored: the next send would give it to
      // the model as its own finished answer.
      if (response != null && !isCutStreamReply(response)) {
        _chat._appendTurn(_turn, response);
      }
    } finally {
      unawaited(_controller.close());
      _slot?.release();
    }
  }

  /// Runs the automatic functions [calls] of [response] and starts the next round.
  Future<void> _nextRound(
    GenerateContentResponse response,
    List<FunctionCall> calls,
  ) async {
    final Content results;
    try {
      _chat._checkRounds(_rounds++, response);
      results = await _chat._runFunctions(calls);
    } on Object catch (error, stackTrace) {
      _fail(error, stackTrace);
      return;
    }
    _turn
      ..add(ChatSession._replyContent(response))
      ..add(results);
    if (_cancelled) {
      // _onCancel released the slot already.
      return;
    }
    final AiCall call;
    try {
      call = _call = _chat._core.startCall(_timeout);
    } on Object catch (error, stackTrace) {
      _fail(error, stackTrace);
      return;
    }
    _startRound(call);
  }

  void _fail(Object error, [StackTrace? stackTrace]) {
    _slot?.release();
    if (_cancelled) {
      return;
    }
    _controller.addError(error, stackTrace);
    unawaited(_controller.close());
  }

  /// Synchronous when there is no inner subscription left to cancel, so a close after the inner
  /// stream ended delivers done at once.
  FutureOr<void> _onCancel() {
    _cancelled = true;
    final StreamSubscription<GenerateContentResponse>? inner = _inner;
    _inner = null;
    if (inner == null) {
      _call?.dispose();
      _slot?.release();
      return null;
    }
    return inner.cancel().whenComplete(() => _slot?.release());
  }
}
