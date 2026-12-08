import 'dart:async';

import 'package:firebase_ai_dart/src/backend.dart';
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
/// Each call takes a `timeout`, which replaces the model's `requestTimeout` (and for a stream also
/// its `streamIdleTimeout`), and a call that returns a future also takes an `abortTrigger`, as on
/// `GenerativeModel`.
final class TemplateGenerativeModel {
  TemplateGenerativeModel._(this._core);

  final TemplateCore _core;

  /// Runs the template [templateId] with [inputs] and returns the decoded response.
  ///
  /// [inputs] maps the template's variable names to their values, which must be JSON data.
  /// [toolConfig] gives the grounding context of the template's tools.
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
    final Map<String, Object?> json = await sendUnary(
      _core.context,
      call,
      url: url,
      body: body,
      successCap: maxGenerateBodyBytes,
      errorContext: _core.errorContext,
    );
    return decodeGenerateContentResponse(_core.backend, json);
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
    return lazyMultiStream(() {
      final AiCall call = _core.startCall(timeout);
      try {
        return sendStream(
          _core.context,
          call,
          url: request.url,
          body: request.body,
          idleTimeout: timeout ?? _core.streamIdleTimeout,
          errorContext: _core.errorContext,
          decode: (Map<String, Object?> json) =>
              decodeGenerateContentResponse(_core.backend, json),
        );
      } on Object {
        call.dispose();
        rethrow;
      }
    });
  }
}

/// Creates the [TemplateGenerativeModel] of [core]; used by `FirebaseAI.templateGenerativeModel`.
TemplateGenerativeModel newTemplateGenerativeModel(TemplateCore core) =>
    TemplateGenerativeModel._(core);

/// What a template model needs to send requests: the instance's connection, the backend, the
/// project and the durations.
final class TemplateCore {
  /// The core of a template model on [backend].
  TemplateCore({
    required this.context,
    required this.backend,
    required this.origin,
    required this.projectId,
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

  /// The checked body of a call: `inputs`, always, and `toolConfig` when given.
  Map<String, Object?> body(
    Map<String, Object?> inputs,
    TemplateToolConfig? toolConfig,
  ) {
    checkTemplateRequest(inputs, toolConfig);
    return <String, Object?>{
      'inputs': inputs,
      'toolConfig': ?toolConfig?.toJson(),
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

  /// What the error mapping needs to know about calls of this model.
  ErrorContext get errorContext => ErrorContext(
    projectId: projectId,
    isAgentPlatform: backend.isAgentPlatform,
  );
}
