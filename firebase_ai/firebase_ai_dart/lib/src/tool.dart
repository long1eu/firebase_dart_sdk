import 'dart:async';

import 'package:firebase_ai_dart/src/json_value.dart';
import 'package:firebase_ai_dart/src/schema.dart';
import 'package:meta/meta.dart';

/// How the model may call the declared functions.
enum FunctionCallingMode {
  /// The model decides whether to call a function (`AUTO`).
  auto('AUTO'),

  /// The model always calls a function (`ANY`).
  any('ANY'),

  /// The model never calls a function (`NONE`).
  none('NONE');

  const FunctionCallingMode(this._wire);

  final String _wire;

  /// The wire string.
  String toJson() => _wire;
}

/// Something the model can use while answering: functions the app runs, or a built-in tool.
///
/// Build one with the constructors, which are `const` where the tool has no options. Switch over
/// the final subclasses to tell them apart.
///
/// Adding a subtype is a breaking change and ships only in a major release.
@immutable
sealed class Tool {
  const Tool._(this._key);

  /// Functions the model may ask the app to call.
  ///
  /// The declarations are copied.
  factory Tool.functionDeclarations(
    Iterable<FunctionDeclaration> declarations,
  ) = FunctionDeclarationsTool._;

  /// Grounding with Google Search.
  const factory Tool.googleSearch() = GoogleSearchTool._;

  /// Code the model writes and runs on the server.
  const factory Tool.codeExecution() = CodeExecutionTool._;

  /// Reading the URLs given in the prompt.
  const factory Tool.urlContext() = UrlContextTool._;

  /// Grounding with Google Maps.
  const factory Tool.googleMaps() = GoogleMapsTool._;

  final String _key;

  /// The JSON object: one key naming the tool.
  Map<String, Object?> toJson() => <String, Object?>{
    _key: const <String, Object?>{},
  };

  /// Equal when [other] is of the same class and sends the same JSON.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Tool &&
          other.runtimeType == runtimeType &&
          jsonEquals(other.toJson(), toJson());

  @override
  int get hashCode => jsonHash(toJson());
}

/// A [Tool] that declares functions the model may ask the app to call.
final class FunctionDeclarationsTool extends Tool {
  FunctionDeclarationsTool._(Iterable<FunctionDeclaration> declarations)
    : declarations = List<FunctionDeclaration>.unmodifiable(declarations),
      super._('functionDeclarations');

  /// The declared functions; unmodifiable.
  final List<FunctionDeclaration> declarations;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'functionDeclarations': <Object?>[
      for (final FunctionDeclaration declaration in declarations)
        declaration.toJson(),
    ],
  };
}

/// The Google Search grounding [Tool].
final class GoogleSearchTool extends Tool {
  const GoogleSearchTool._() : super._('googleSearch');
}

/// The code-execution [Tool].
final class CodeExecutionTool extends Tool {
  const CodeExecutionTool._() : super._('codeExecution');
}

/// The URL-context [Tool].
final class UrlContextTool extends Tool {
  const UrlContextTool._() : super._('urlContext');
}

/// The Google Maps grounding [Tool].
final class GoogleMapsTool extends Tool {
  const GoogleMapsTool._() : super._('googleMaps');
}

/// A function the model may call.
@immutable
final class FunctionDeclaration {
  /// Declares [name], with [description] for the model and its [parameters] as an object schema.
  const FunctionDeclaration(this.name, this.description, {this.parameters});

  /// The name the model calls.
  final String name;

  /// What the function does; the model reads it.
  final String description;

  /// The parameters, as a [Schema.object].
  final Schema? parameters;

  /// The JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'description': description,
    'parameters': ?parameters?.toJson(),
  };

  /// Equal when [other] is of the same class and has the same [name], [description] and
  /// [parameters].
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FunctionDeclaration &&
          other.runtimeType == runtimeType &&
          other.name == name &&
          other.description == description &&
          other.parameters == parameters;

  @override
  int get hashCode => Object.hash(name, description, parameters);
}

/// The function an [AutoFunctionDeclaration] runs: it takes the model's arguments and returns the
/// response sent back to the model, a JSON object.
typedef AutoFunction =
    FutureOr<Map<String, Object?>> Function(Map<String, Object?> args);

/// A function the model may call, which a `ChatSession` runs by itself.
///
/// Declare it in `Tool.functionDeclarations` of the model, as a [FunctionDeclaration]. When every
/// function call of a chat reply names an [AutoFunctionDeclaration], the chat runs them at the same
/// time, sends their results back as `FunctionResponse`s and returns the model's next reply; see
/// `ChatSession`. A reply that also calls a plain [FunctionDeclaration] is returned to the app, which
/// answers it by hand. Only a chat runs functions: `GenerativeModel.generateContent` returns the
/// calls as they are.
///
/// [callable] receives the arguments as the model sent them; it is not checked against
/// [parameters]. Its result is sent as the `response` of the `FunctionResponse`. When it throws,
/// or returns a value JSON cannot encode, the send fails with `function-failed` and nothing of the
/// error goes to the model.
final class AutoFunctionDeclaration extends FunctionDeclaration {
  /// Declares [name], with [description] and [parameters] as for a [FunctionDeclaration], run by
  /// [callable].
  const AutoFunctionDeclaration(
    super.name,
    super.description, {
    super.parameters,
    required this.callable,
  });

  /// The function the chat runs.
  final AutoFunction callable;

  /// Equal when [other] declares the same function and runs the same [callable].
  @override
  bool operator ==(Object other) =>
      super == other &&
      other is AutoFunctionDeclaration &&
      other.callable == callable;

  @override
  int get hashCode => Object.hash(super.hashCode, callable);
}

/// Options for the tools of a request.
@immutable
final class ToolConfig {
  /// Creates tool options.
  const ToolConfig({this.functionCallingConfig, this.retrievalConfig});

  /// How the model may call functions.
  final FunctionCallingConfig? functionCallingConfig;

  /// Context for the grounding tools.
  final RetrievalConfig? retrievalConfig;

  /// The `toolConfig` JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'functionCallingConfig': ?functionCallingConfig?.toJson(),
    'retrievalConfig': ?retrievalConfig?.toJson(),
  };
}

/// How the model may call the declared functions.
@immutable
final class FunctionCallingConfig {
  /// Creates function-calling options.
  const FunctionCallingConfig({this.mode, this.allowedFunctionNames});

  /// The mode.
  final FunctionCallingMode? mode;

  /// With [FunctionCallingMode.any], the functions the model may call.
  final List<String>? allowedFunctionNames;

  /// The `functionCallingConfig` JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'mode': ?mode?.toJson(),
    'allowedFunctionNames': ?allowedFunctionNames,
  };
}

/// Context for the grounding tools: where the user is and their language.
@immutable
final class RetrievalConfig {
  /// Creates retrieval options.
  const RetrievalConfig({this.latLng, this.languageCode});

  /// The user's location.
  final LatLng? latLng;

  /// The user's language, for example `en-US`.
  final String? languageCode;

  /// The `retrievalConfig` JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'latLng': ?latLng?.toJson(),
    'languageCode': ?languageCode,
  };
}

/// A point on Earth, in degrees.
@immutable
final class LatLng {
  /// Creates a point. Both values must be finite when the request is made.
  const LatLng({required this.latitude, required this.longitude});

  /// The latitude.
  final double latitude;

  /// The longitude.
  final double longitude;

  /// The `latLng` JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'latitude': latitude,
    'longitude': longitude,
  };
}

/// Options for the tools of a server prompt template request: only the grounding context, because
/// the template holds the rest.
@immutable
final class TemplateToolConfig {
  /// Creates template tool options.
  const TemplateToolConfig({this.retrievalConfig});

  /// Context for the grounding tools of the template.
  final RetrievalConfig? retrievalConfig;

  /// The `toolConfig` JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'retrievalConfig': ?retrievalConfig?.toJson(),
  };
}

/// Something the model of a server prompt template can use: functions the app runs, or Google Maps
/// grounding.
///
/// A template lists its tools in its frontmatter; the [TemplateTool]s given to
/// `FirebaseAI.templateGenerativeModel` supply their client side: the input schema of a function
/// the template names, and the code of an automatic one. Switch over the final subclasses to tell
/// them apart.
///
/// Adding a subtype is a breaking change and ships only in a major release.
@immutable
sealed class TemplateTool {
  const TemplateTool._();

  /// Functions of the template the model may ask the app to call; sent as `templateFunctions`.
  ///
  /// The declarations are copied.
  factory TemplateTool.functionDeclarations(
    Iterable<TemplateFunctionDeclaration> declarations,
  ) = TemplateFunctionsTool._;

  /// Grounding with Google Maps, which the template must list as well.
  const factory TemplateTool.googleMaps() = TemplateGoogleMapsTool._;

  /// The JSON object: one key naming the tool.
  Map<String, Object?> toJson();

  /// Equal when [other] is of the same class and sends the same JSON.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TemplateTool &&
          other.runtimeType == runtimeType &&
          jsonEquals(other.toJson(), toJson());

  @override
  int get hashCode => jsonHash(toJson());
}

/// A [TemplateTool] that declares functions of the template.
final class TemplateFunctionsTool extends TemplateTool {
  TemplateFunctionsTool._(Iterable<TemplateFunctionDeclaration> declarations)
    : declarations = List<TemplateFunctionDeclaration>.unmodifiable(
        declarations,
      ),
      super._();

  /// The declared functions; unmodifiable.
  final List<TemplateFunctionDeclaration> declarations;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'templateFunctions': <Object?>[
      for (final TemplateFunctionDeclaration declaration in declarations)
        declaration.toJson(),
    ],
  };
}

/// The Google Maps grounding [TemplateTool].
final class TemplateGoogleMapsTool extends TemplateTool {
  const TemplateGoogleMapsTool._() : super._();

  @override
  Map<String, Object?> toJson() => const <String, Object?>{
    'googleMaps': <String, Object?>{},
  };
}

/// A function of a server prompt template that the model may call.
///
/// [name] must match a function listed in the template's frontmatter. There is no description:
/// the template describes its functions to the model. [parameters], when given, is sent as the
/// function's `inputSchema`, written as JSON Schema (see [Schema.toJsonSchema]), and replaces the
/// schema of the template.
@immutable
final class TemplateFunctionDeclaration {
  /// Declares [name], with its [parameters] as a [Schema.object].
  const TemplateFunctionDeclaration(this.name, {this.parameters});

  /// The name the model calls.
  final String name;

  /// The parameters, as a [Schema.object].
  final Schema? parameters;

  /// The JSON object: `name`, and `inputSchema` when [parameters] is set.
  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'inputSchema': ?parameters?.toJsonSchema(),
  };

  /// Equal when [other] is of the same class and has the same [name] and [parameters].
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TemplateFunctionDeclaration &&
          other.runtimeType == runtimeType &&
          other.name == name &&
          other.parameters == parameters;

  @override
  int get hashCode => Object.hash(name, parameters);
}

/// A function of a server prompt template that a template chat runs by itself.
///
/// It behaves as an [AutoFunctionDeclaration] does for a model: when every function call of a
/// reply in a chat of `TemplateGenerativeModel.startChat` names one, the chat runs them and sends
/// their results back; see `ChatSession`. `TemplateGenerativeModel.generateContent` returns the
/// calls as they are.
final class TemplateAutoFunctionDeclaration
    extends TemplateFunctionDeclaration {
  /// Declares [name] and [parameters] as for a [TemplateFunctionDeclaration], run by [callable].
  const TemplateAutoFunctionDeclaration(
    super.name, {
    super.parameters,
    required this.callable,
  });

  /// The function the chat runs.
  final AutoFunction callable;

  /// Equal when [other] declares the same function and runs the same [callable].
  @override
  bool operator ==(Object other) =>
      super == other &&
      other is TemplateAutoFunctionDeclaration &&
      other.callable == callable;

  @override
  int get hashCode => Object.hash(super.hashCode, callable);
}
