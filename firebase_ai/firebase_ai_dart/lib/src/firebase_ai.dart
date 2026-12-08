import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_ai_dart/src/backend.dart';
import 'package:firebase_ai_dart/src/config.dart';
import 'package:firebase_ai_dart/src/content.dart';
import 'package:firebase_ai_dart/src/generative_model.dart';
import 'package:firebase_ai_dart/src/headers.dart';
import 'package:firebase_ai_dart/src/logger.dart';
import 'package:firebase_ai_dart/src/request.dart';
import 'package:firebase_ai_dart/src/template_generative_model.dart';
import 'package:firebase_ai_dart/src/tool.dart';
import 'package:firebase_ai_dart/src/validation.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

/// Firebase AI Logic for one [FirebaseApp]: the entry point to Gemini models through the Firebase
/// proxy, with the app's API key, App Check and Auth.
///
/// ```dart
/// final FirebaseAI ai = FirebaseAI.googleAI(app: app);
/// final GenerativeModel model = ai.generativeModel(model: 'gemini-2.5-flash');
/// final GenerateContentResponse response =
///     await model.generateContent(<Content>[Content.text('Say hello')]);
/// print(response.text);
/// await ai.close();
/// ```
///
/// Each constructor call gives a new, independent instance; there is no instance cache. The app's
/// `authProvider`, `appCheckProvider` and `isAutomaticDataCollectionEnabled` are read at every
/// request, so a provider set on the app later is used from the next request. The instance closes
/// itself when the app is deleted.
///
/// An injected `httpClient` must support aborting requests (`http.Abortable`), must not retry and
/// must not follow redirects. A client that cannot abort still makes a call fail on time, but the
/// request runs on and is billed; a retrying client bills a generation twice. Redirects are refused
/// whatever the client does.
final class FirebaseAI {
  /// The Gemini Developer API. Sends nothing.
  ///
  /// Throws [ArgumentError] when `app.options.apiKey` or `appId` is present but holds characters a
  /// header may not carry, or `projectId` is present but does not match
  /// `^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$` (it goes into the URL path). A missing or empty API key,
  /// app id or project id is not checked here: the first call that needs it throws [StateError]
  /// naming the option.
  ///
  /// [useLimitedUseAppCheckTokens] asks the App Check provider for a limited-use token for every
  /// request (each chat send included); a provider that cannot mint one gives no App Check header.
  /// [httpClient] is closed by [close] only when this instance created it. [logger] receives
  /// messages that never contain a token, the API key, a request body, a prompt, a response text or
  /// a function argument.
  FirebaseAI.googleAI({
    required FirebaseApp app,
    bool useLimitedUseAppCheckTokens = false,
    http.Client? httpClient,
    AILogger? logger,
  }) : this._(
         app: app,
         backend: const AIBackend.googleAI(),
         useLimitedUseAppCheckTokens: useLimitedUseAppCheckTokens,
         httpClient: httpClient,
         logger: logger,
         serverOrigin: null,
       );

  /// Agent Platform in [location]. Sends nothing.
  ///
  /// Throws [ArgumentError] unless [location] matches `^[a-z0-9]+(-[a-z0-9]+)*$` (for example
  /// `global`, `us-central1`, `europe-west4`). The other arguments and checks are those of
  /// [FirebaseAI.googleAI].
  FirebaseAI.agentPlatform({
    required FirebaseApp app,
    String location = 'global',
    bool useLimitedUseAppCheckTokens = false,
    http.Client? httpClient,
    AILogger? logger,
  }) : this._(
         app: app,
         backend: AIBackend.agentPlatform(_checkedLocation(location)),
         useLimitedUseAppCheckTokens: useLimitedUseAppCheckTokens,
         httpClient: httpClient,
         logger: logger,
         serverOrigin: null,
       );

  /// Like [FirebaseAI.googleAI], or like [FirebaseAI.agentPlatform] when [location] is given, with
  /// [serverOrigin] in place of `https://firebasevertexai.googleapis.com`, for tests.
  ///
  /// [serverOrigin] must be `https`, or `http` to a loopback host, and carry no user info, query
  /// or fragment; anything else throws [ArgumentError]. The other arguments and checks are those
  /// of the constructor it stands for.
  @visibleForTesting
  FirebaseAI.test({
    required FirebaseApp app,
    required Uri serverOrigin,
    String? location,
    bool useLimitedUseAppCheckTokens = false,
    http.Client? httpClient,
    AILogger? logger,
  }) : this._(
         app: app,
         backend: location == null
             ? const AIBackend.googleAI()
             : AIBackend.agentPlatform(_checkedLocation(location)),
         useLimitedUseAppCheckTokens: useLimitedUseAppCheckTokens,
         httpClient: httpClient,
         logger: logger,
         serverOrigin: serverOrigin,
       );

  FirebaseAI._({
    required this.app,
    required AIBackend backend,
    required this.useLimitedUseAppCheckTokens,
    required http.Client? httpClient,
    required AILogger? logger,
    required Uri? serverOrigin,
  }) : _backend = backend,
       _logger = logger,
       _projectId = _checkedProjectId(app.options),
       _origin = checkOrigin(serverOrigin ?? productionOrigin),
       _ownsClient = httpClient == null,
       _client = httpClient ?? http.Client() {
    final Uri origin = _origin;
    _context = AiRequestContext(
      client: _client,
      headers: AiHeaders(
        app: app,
        serverOrigin: origin,
        useLimitedUseAppCheckTokens: useLimitedUseAppCheckTokens,
        logger: logger,
      ),
    );
    _deleteSubscription = app.onDeleteApp.listen(
      (String _) => unawaited(close()),
    );
  }

  /// The app whose API key, project, App Check and Auth the requests use.
  final FirebaseApp app;

  /// Asks for a limited-use App Check token for every request.
  final bool useLimitedUseAppCheckTokens;

  final AIBackend _backend;
  final AILogger? _logger;
  final bool _ownsClient;
  final http.Client _client;
  final String? _projectId;
  final Uri _origin;
  late final AiRequestContext _context;
  late final StreamSubscription<String> _deleteSubscription;
  Future<void>? _closing;

  /// The Agent Platform location; null for the Gemini Developer API.
  String? get location => _backend.location;

  /// A model of this instance. Sends nothing.
  ///
  /// [model] is a plain name matching `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`, or that name prefixed
  /// with `models/`; [GenerativeModel.model] holds the plain name. On Agent Platform, a tuned or
  /// custom model is also taken as `publishers/<publisher>/models/<model>` or
  /// `endpoints/<endpoint>`, each segment matching the same pattern, and [GenerativeModel.model]
  /// holds it as given. A model id that starts with neither `gemini-` nor `gemma-` gives the logger
  /// a warning, as Android and iOS do; an `endpoints/` form gives none. The other arguments are the
  /// model's defaults: a call's own [safetySettings], [generationConfig], [tools] and [toolConfig]
  /// replace them rather than merging. [requestTimeout] bounds each call from the call until its
  /// body is read (for a stream, from the listen until its headers arrive); [streamIdleTimeout]
  /// ends a stream that receives no bytes, or no event, for that long, and null disables both of
  /// those bounds.
  ///
  /// Throws [ArgumentError] for a model name outside that rule, a negative duration, or a value
  /// that cannot be encoded as JSON in [systemInstruction] (naming the field). The other defaults
  /// are checked by each call that uses them, not here: a value that cannot be encoded, a `double`
  /// that is not finite or a [HarmCategory.unknown] safety setting fails that call with
  /// [ArgumentError], and a safety setting with a method fails it with `FirebaseAIException`
  /// (`unsupported`) on the Gemini Developer API.
  GenerativeModel generativeModel({
    required String model,
    List<SafetySetting>? safetySettings,
    GenerationConfig? generationConfig,
    List<Tool>? tools,
    ToolConfig? toolConfig,
    Content? systemInstruction,
    Duration requestTimeout = const Duration(seconds: 180),
    Duration? streamIdleTimeout = const Duration(seconds: 180),
  }) {
    final String name = checkModelName(
      model,
      agentPlatform: _backend.isAgentPlatform,
    );
    final String? id = modelIdForWarning(name);
    if (id != null && !hasSupportedModelPrefix(id)) {
      safeLog(
        _logger,
        AILogLevel.warning,
        'Unsupported Gemini model "$name"; see '
        'https://firebase.google.com/docs/ai-logic/models for a list of '
        'supported Gemini model names.',
      );
    }
    checkSystemInstruction(systemInstruction);
    checkTimeout(requestTimeout, 'requestTimeout');
    checkTimeout(streamIdleTimeout, 'streamIdleTimeout');
    return newGenerativeModel(
      ModelCore(
        context: _context,
        backend: _backend,
        origin: _origin,
        projectId: _projectId,
        model: name,
        safetySettings: _frozen(safetySettings),
        generationConfig: generationConfig,
        tools: _frozen(tools),
        toolConfig: toolConfig,
        systemInstruction: systemInstruction,
        requestTimeout: requestTimeout,
        streamIdleTimeout: streamIdleTimeout,
      ),
    );
  }

  /// The server prompt templates of this instance. Sends nothing.
  ///
  /// The template id and the input variables are given at each call; see
  /// [TemplateGenerativeModel]. [tools] supply the client side of the tools the templates list:
  /// the input schemas of their functions, and the code of the functions a template chat runs by
  /// itself; they are sent with every request, as `tools`, and [toolConfig] as `toolConfig`
  /// unless a call gives its own. [requestTimeout] and [streamIdleTimeout] are those of
  /// [generativeModel].
  ///
  /// Throws [ArgumentError] for a negative duration, or a value of [tools] or [toolConfig] that
  /// JSON cannot encode (a NaN or an infinite number in a schema or a location).
  TemplateGenerativeModel templateGenerativeModel({
    List<TemplateTool>? tools,
    TemplateToolConfig? toolConfig,
    Duration requestTimeout = const Duration(seconds: 180),
    Duration? streamIdleTimeout = const Duration(seconds: 180),
  }) {
    checkTimeout(requestTimeout, 'requestTimeout');
    checkTimeout(streamIdleTimeout, 'streamIdleTimeout');
    checkTemplateTools(tools);
    checkTemplateRequest(const <String, Object?>{}, toolConfig);
    return newTemplateGenerativeModel(
      TemplateCore(
        context: _context,
        backend: _backend,
        origin: _origin,
        projectId: _projectId,
        tools: _frozen(tools),
        toolConfig: toolConfig,
        requestTimeout: requestTimeout,
        streamIdleTimeout: streamIdleTimeout,
      ),
    );
  }

  /// Closes this instance. Idempotent.
  ///
  /// Aborts the requests in flight, which fail with `ai-closed`, and closes the HTTP client if this
  /// instance created it. Later calls on this instance, its models and its chats fail with
  /// `ai-closed`.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _context.close();
    await _deleteSubscription.cancel();
    if (_ownsClient) {
      _client.close();
    }
  }

  /// Checks the options that are present, before anything is created that would need closing.
  static String? _checkedProjectId(FirebaseOptions options) {
    checkAppOptions(options);
    return options.projectId;
  }

  static String _checkedLocation(String location) {
    checkLocation(location);
    return location;
  }

  static List<T>? _frozen<T>(List<T>? list) =>
      list == null ? null : List<T>.unmodifiable(list);
}
