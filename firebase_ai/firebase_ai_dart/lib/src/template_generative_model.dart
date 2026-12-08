import 'dart:async';
import 'dart:convert';

import 'package:firebase_ai_dart/src/backend.dart';
import 'package:firebase_ai_dart/src/chat.dart';
import 'package:firebase_ai_dart/src/content.dart';
import 'package:firebase_ai_dart/src/errors.dart';
import 'package:firebase_ai_dart/src/generative_model.dart';
import 'package:firebase_ai_dart/src/request.dart';
import 'package:firebase_ai_dart/src/response.dart';
import 'package:firebase_ai_dart/src/stream.dart';
import 'package:firebase_ai_dart/src/tool.dart';
import 'package:firebase_ai_dart/src/validation.dart';

/// Server prompt templates of a `FirebaseAI` instance: the prompt, the model and its settings live
/// in a template on the server, and the app sends only the template id and its input variables.
///
/// Created by `FirebaseAI.templateGenerativeModel`. The calls use the instance's API key, App Check
/// and Auth, and fail as the calls of a `GenerativeModel` do: `not-found` for a template id the
/// project does not have, `invalid-argument` for inputs the template refuses, `ai-closed` once the
/// instance is closed.
///
/// Every request carries the model's template tools and tool configuration. Each call takes a
/// `timeout`, which replaces the model's `requestTimeout` (and for a stream also its
/// `streamIdleTimeout`), and a call that returns a future also takes an `abortTrigger`, as on
/// `GenerativeModel`.
final class TemplateGenerativeModel {
  TemplateGenerativeModel._(this._core);

  final TemplateCore _core;

  /// Runs the template [templateId] with [inputs] and returns the decoded response.
  ///
  /// [inputs] maps the template's variable names to their values, which must be JSON data.
  /// [toolConfig] gives the grounding context of the template's tools; it replaces the model's.
  /// The model's template tools are sent; a function call in the reply is returned as it is, also
  /// one of a `TemplateAutoFunctionDeclaration` (only a chat runs those).
  ///
  /// Throws [ArgumentError] for a [templateId] that is not a letter or digit followed by letters,
  /// digits, `.`, `_` and `-` (up to 128 characters), a value of [inputs] or [toolConfig] that
  /// JSON cannot encode, or a negative [timeout]; [StateError] when the app's options hold no
  /// project id; `FirebaseAIException` for every failure of the call.
  Future<GenerateContentResponse> generateContent(
    String templateId, {
    Map<String, Object?> inputs = const <String, Object?>{},
    TemplateToolConfig? toolConfig,
    Duration? timeout,
    Future<void>? abortTrigger,
  }) async {
    abortTrigger?.ignore();
    final Uri url = _core.url(templateId, stream: false);
    final Map<String, Object?> body = _core.body(inputs, toolConfig);
    final AiCall call = _core.startCall(timeout, abortTrigger);
    return _core.generate(url, body, call);
  }

  /// A stream of the chunks of one run of the template [templateId] with [inputs].
  ///
  /// It behaves as the stream of `GenerativeModel.generateContentStream`: lazy (nothing is sent
  /// and no deadline runs until it is listened to), one request per listener, every decoded event
  /// emitted, the idle bounds of `streamIdleTimeout` (or [timeout]), and cancelling a
  /// subscription aborts its request. The arguments are checked, and their errors thrown, before
  /// this method returns, as for [generateContent].
  Stream<GenerateContentResponse> generateContentStream(
    String templateId, {
    Map<String, Object?> inputs = const <String, Object?>{},
    TemplateToolConfig? toolConfig,
    Duration? timeout,
  }) {
    final Uri url = _core.url(templateId, stream: true);
    final Map<String, Object?> body = _core.body(inputs, toolConfig);
    checkTimeout(timeout, 'timeout');
    final StreamRequest request = StreamRequest(url, encodeBody(body));
    return lazyMultiStream(
      () => _core.generateStream(request, _core.startCall(timeout), timeout),
    );
  }

  /// A chat with the template [templateId], filled with [inputs], starting from [history].
  ///
  /// Each send runs the template with the inputs and the whole history, the new message last; the
  /// template places the history where its `{{history}}` tag is, so it must have one. The model's
  /// template tools and tool configuration are sent with every request, and its
  /// `TemplateAutoFunctionDeclaration`s run as `AutoFunctionDeclaration`s do in a model's chat:
  /// see [ChatSession], which also gives the rules of the queue, the history and [maxTurns].
  ///
  /// Throws [ArgumentError] for a [templateId] or [inputs] that [generateContent] refuses, a
  /// [history] that `GenerativeModel.startChat` refuses, or a [maxTurns] below 1. The inputs are
  /// copied.
  ChatSession startChat(
    String templateId, {
    Map<String, Object?> inputs = const <String, Object?>{},
    List<Content>? history,
    int maxTurns = 10,
  }) {
    checkTemplateId(templateId);
    checkTemplateRequest(inputs, null);
    final List<Content> initial = checkHistory(history ?? const <Content>[]);
    if (maxTurns < 1) {
      throw ArgumentError.value(maxTurns, 'maxTurns', 'Must be at least 1');
    }
    final Map<String, Object?> copy =
        jsonDecode(jsonEncode(inputs)) as Map<String, Object?>;
    return newChatSession(
      _TemplateChatTarget(_core, templateId, copy),
      history: initial,
      functions: _core.autoFunctions(),
      maxTurns: maxTurns,
    );
  }
}

/// Creates the [TemplateGenerativeModel] of [core]; used by `FirebaseAI.templateGenerativeModel`.
TemplateGenerativeModel newTemplateGenerativeModel(TemplateCore core) =>
    TemplateGenerativeModel._(core);

/// What a template model needs to send requests: the instance's connection, the backend, the
/// project, the template tools and the durations.
final class TemplateCore {
  /// The core of a template model on [backend].
  TemplateCore({
    required this.context,
    required this.backend,
    required this.origin,
    required this.projectId,
    required this.tools,
    required this.toolConfig,
    required this.requestTimeout,
    required this.streamIdleTimeout,
  });

  /// What every request of the `FirebaseAI` instance shares.
  final AiRequestContext context;

  /// The backend and its location.
  final AIBackend backend;

  /// The checked server origin.
  final Uri origin;

  /// The project id of the app's options, as read at construction.
  final String? projectId;

  /// The model's template tools, checked; null or empty for none.
  final List<TemplateTool>? tools;

  /// The model's tool configuration, checked.
  final TemplateToolConfig? toolConfig;

  /// The deadline of a call that gives no timeout.
  final Duration requestTimeout;

  /// The idle bound of a stream that gives no timeout; null for none.
  final Duration? streamIdleTimeout;

  /// The checked URL of a call on [templateId].
  Uri url(String templateId, {required bool stream}) {
    checkTemplateId(templateId);
    return templateTaskUrl(
      origin,
      backend,
      projectId: requireProjectId(projectId),
      templateId: templateId,
      stream: stream,
    );
  }

  /// The checked body of a call: `inputs`, always; `history` for a chat; `tools` when the model
  /// has some; `toolConfig` ([toolConfig] of the call, else the model's) when set.
  Map<String, Object?> body(
    Map<String, Object?> inputs,
    TemplateToolConfig? toolConfig, {
    List<Content>? history,
  }) {
    checkTemplateRequest(inputs, toolConfig);
    final List<TemplateTool>? tools = this.tools;
    return <String, Object?>{
      'inputs': inputs,
      if (history != null)
        'history': <Object?>[
          for (final Content content in history) content.toJson(),
        ],
      if (tools != null && tools.isNotEmpty)
        'tools': <Object?>[
          for (final TemplateTool tool in tools) tool.toJson(),
        ],
      'toolConfig': ?(toolConfig ?? this.toolConfig)?.toJson(),
    };
  }

  /// One call, started now, as `ModelCore.startCall`.
  AiCall startCall(Duration? timeout, [Future<void>? abortTrigger]) {
    checkTimeout(timeout, 'timeout');
    return context.startCall(
      timeout: timeout ?? requestTimeout,
      abortTrigger: abortTrigger,
    );
  }

  /// One `templateGenerateContent` call of [body] to [url], within [call].
  Future<GenerateContentResponse> generate(
    Uri url,
    Map<String, Object?> body,
    AiCall call,
  ) async {
    final Map<String, Object?> json = await sendUnary(
      context,
      call,
      url: url,
      body: body,
      successCap: maxGenerateBodyBytes,
      errorContext: errorContext,
    );
    return decodeGenerateContentResponse(backend, json);
  }

  /// One `templateStreamGenerateContent` call of [request], within [call]; sent when listened
  /// to. [call] must be started when the stream is listened to; it is disposed when the stream
  /// cannot be opened. [timeout], when given, replaces [streamIdleTimeout].
  Stream<GenerateContentResponse> generateStream(
    StreamRequest request,
    AiCall call,
    Duration? timeout,
  ) {
    try {
      return sendStream(
        context,
        call,
        url: request.url,
        body: request.body,
        idleTimeout: timeout ?? streamIdleTimeout,
        errorContext: errorContext,
        decode: (Map<String, Object?> json) =>
            decodeGenerateContentResponse(backend, json),
      );
    } on Object {
      call.dispose();
      rethrow;
    }
  }

  /// The automatic functions of [tools] by name; the first declaration of a name wins.
  Map<String, AutoFunction> autoFunctions() {
    final Map<String, AutoFunction> functions = <String, AutoFunction>{};
    for (final TemplateTool tool in tools ?? const <TemplateTool>[]) {
      if (tool is TemplateFunctionsTool) {
        for (final TemplateFunctionDeclaration declaration
            in tool.declarations) {
          if (declaration is TemplateAutoFunctionDeclaration) {
            functions.putIfAbsent(declaration.name, () => declaration.callable);
          }
        }
      }
    }
    return functions;
  }

  /// What the error mapping needs to know about calls of this model.
  ErrorContext get errorContext => ErrorContext(
    projectId: projectId,
    isAgentPlatform: backend.isAgentPlatform,
  );
}

/// The [ChatTarget] of a template chat: the template [_templateId] with the chat's [_inputs], the
/// contents sent as `history`.
final class _TemplateChatTarget implements ChatTarget {
  _TemplateChatTarget(this._core, this._templateId, this._inputs);

  final TemplateCore _core;
  final String _templateId;
  final Map<String, Object?> _inputs;

  @override
  AiCall startCall(Duration? timeout, [Future<void>? abortTrigger]) =>
      _core.startCall(timeout, abortTrigger);

  @override
  void checkProjectId() => requireProjectId(_core.projectId);

  @override
  Future<GenerateContentResponse> generate(
    List<Content> contents,
    AiCall call,
  ) {
    final Uri url;
    final Map<String, Object?> body;
    try {
      call.throwIfEnded();
      url = _core.url(_templateId, stream: false);
      body = _core.body(_inputs, null, history: contents);
    } on Object {
      call.dispose();
      rethrow;
    }
    return _core.generate(url, body, call);
  }

  @override
  StreamRequest streamRequest(List<Content> contents) => StreamRequest(
    _core.url(_templateId, stream: true),
    encodeBody(_core.body(_inputs, null, history: contents)),
  );

  @override
  Stream<GenerateContentResponse> generateStream(
    StreamRequest request,
    AiCall call,
    Duration? timeout,
  ) => _core.generateStream(request, call, timeout);
}
