/// The local checks of requests, model names, locations, chat histories and chat messages.
///
/// Every check throws [ArgumentError] unless its documentation says otherwise. A value that
/// `jsonEncode` cannot write (a NaN or infinite number, a map key that is not text, an object
/// without `toJson`) is an [ArgumentError] naming the field, so a request body never fails to
/// encode after these checks. Not exported.
library;

import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_ai_dart/src/config.dart';
import 'package:firebase_ai_dart/src/content.dart';
import 'package:firebase_ai_dart/src/exception.dart';
import 'package:firebase_ai_dart/src/response.dart';
import 'package:firebase_ai_dart/src/schema.dart';
import 'package:firebase_ai_dart/src/tool.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

final RegExp _modelName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
final RegExp _location = RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$');
final RegExp _projectId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$');

const String _modelsPrefix = 'models/';

const Set<ContentRole> _promptRoles = <ContentRole>{
  ContentRole.user,
  ContentRole.model,
  ContentRole.function,
};

/// The finish reasons for which the response accessors throw (JS `badFinishReasons`).
const Set<FinishReason> blockingFinishReasons = <FinishReason>{
  FinishReason.recitation,
  FinishReason.safety,
  FinishReason.blocklist,
  FinishReason.prohibitedContent,
  FinishReason.spii,
  FinishReason.malformedFunctionCall,
  FinishReason.imageSafety,
  FinishReason.imageProhibitedContent,
  FinishReason.imageOther,
  FinishReason.noImage,
  FinishReason.imageRecitation,
  FinishReason.language,
  FinishReason.unexpectedToolCall,
  FinishReason.tooManyToolCalls,
  FinishReason.missingThoughtSignature,
  FinishReason.malformedResponse,
};

/// Whether [reason] is one of the [blockingFinishReasons].
bool isBlockingFinishReason(FinishReason? reason) =>
    blockingFinishReasons.contains(reason);

/// Returns the model name sent in the URL path for [model].
///
/// Every backend takes a plain name matching `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`, optionally
/// prefixed with `models/`, which is removed. When [agentPlatform] is true, two resource forms for
/// tuned and custom models are also taken and returned unchanged: `publishers/<publisher>/models/<model>`
/// and `endpoints/<endpoint>`, each segment matching the same pattern. They go after
/// `projects/<project>/locations/<location>/`, so no name can reach another project or location.
String checkModelName(String model, {required bool agentPlatform}) {
  final String name = model.startsWith(_modelsPrefix)
      ? model.substring(_modelsPrefix.length)
      : model;
  if (_modelName.hasMatch(name)) {
    return name;
  }
  if (agentPlatform && _isResourceModelName(model)) {
    return model;
  }
  throw ArgumentError.value(
    model,
    'model',
    agentPlatform
        ? 'Expected a plain model name such as gemini-x, optionally prefixed '
              'with models/, or publishers/<publisher>/models/<model> or '
              'endpoints/<endpoint>'
        : 'Expected a plain model name such as gemini-x, optionally prefixed '
              'with models/; tuned and custom model forms are for Agent '
              'Platform only',
  );
}

/// The model id that the prefix warning reads: the plain name, or the last segment of a
/// `publishers/.../models/<model>` form; null for an `endpoints/<endpoint>` form, whose id is not
/// a model name.
String? modelIdForWarning(String checkedName) {
  final List<String> segments = checkedName.split('/');
  return switch (segments) {
    [final String plain] => plain,
    ['publishers', _, 'models', final String id] => id,
    _ => null,
  };
}

/// Whether the model id [id] has a prefix the official SDKs do not warn about: `gemini-`
/// (Android) or `gemma-` (iOS).
bool hasSupportedModelPrefix(String id) =>
    id.startsWith('gemini-') || id.startsWith('gemma-');

bool _isResourceModelName(String model) {
  final List<String> segments = model.split('/');
  final bool shape = switch (segments) {
    ['publishers', _, 'models', _] => true,
    ['endpoints', _] => true,
    _ => false,
  };
  return shape &&
      segments.every((String segment) => _modelName.hasMatch(segment));
}

/// Checks an Agent Platform [location], for example `global` or `us-central1`.
void checkLocation(String location) {
  if (!_location.hasMatch(location)) {
    throw ArgumentError.value(
      location,
      'location',
      'Expected a location such as global, us-central1 or europe-west4',
    );
  }
}

/// Checks the app options that are present: the API key and app id must be header values, and the
/// project id must match `^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$`, because it goes into the URL path.
///
/// A missing or empty value is not checked here; the first call that needs it throws [StateError].
/// The API key is never part of the message.
void checkAppOptions(FirebaseOptions options) {
  if (options.apiKey.isNotEmpty && !isHeaderValue(options.apiKey)) {
    throw ArgumentError(
      'app.options.apiKey contains characters a header cannot carry.',
    );
  }
  if (options.appId.isNotEmpty && !isHeaderValue(options.appId)) {
    throw ArgumentError(
      'app.options.appId contains characters a header cannot carry.',
    );
  }
  final String? projectId = options.projectId;
  if (projectId != null &&
      projectId.isNotEmpty &&
      !_projectId.hasMatch(projectId)) {
    throw ArgumentError(
      'app.options.projectId is not a valid project id: expected letters, '
      'digits, ".", "_", ":" or "-", at most 128 characters.',
    );
  }
}

/// Checks that the duration [value] named [name] is not negative. Null passes.
void checkTimeout(Duration? value, String name) {
  if (value != null && value.isNegative) {
    throw ArgumentError.value(value, name, 'Must not be negative');
  }
}

/// Returns [prompt] as a list after checking that it is not empty, that every content has a part,
/// that no role is `system`, and that every part can be encoded.
///
/// [name] is the argument named in the error: `prompt` or `contents`.
List<Content> checkPrompt(Iterable<Content> prompt, {String name = 'prompt'}) {
  final List<Content> contents = List<Content>.of(prompt);
  if (contents.isEmpty) {
    throw ArgumentError.value(contents, name, 'Must not be empty');
  }
  for (int i = 0; i < contents.length; i++) {
    final Content content = contents[i];
    if (content.role == ContentRole.system) {
      throw ArgumentError.value(
        content.role,
        '$name[$i].role',
        'A system content belongs in systemInstruction, not in the $name',
      );
    }
    if (content.parts.isEmpty) {
      throw ArgumentError.value(
        content.parts,
        '$name[$i].parts',
        'Must not be empty',
      );
    }
    _checkEncodableParts(content, '$name[$i]');
  }
  return contents;
}

/// Checks that the parts of a model's [instruction] can be encoded. Null passes.
void checkSystemInstruction(Content? instruction) {
  if (instruction != null) {
    _checkEncodableParts(instruction, 'systemInstruction');
  }
}

/// Checks the per-request options before anything is sent.
///
/// Throws [ArgumentError] for a [HarmCategory.unknown] safety setting, a `double` that is not
/// finite in [generationConfig] (its schema included) or in [toolConfig], or a value of [tools],
/// [generationConfig] or [toolConfig] that cannot be encoded. Throws
/// [FirebaseAIException] with code `unsupported` for a [SafetySetting.method] when [developerApi]
/// is true.
void checkRequestOptions({
  List<SafetySetting>? safetySettings,
  GenerationConfig? generationConfig,
  List<Tool>? tools,
  ToolConfig? toolConfig,
  required bool developerApi,
}) {
  if (safetySettings != null) {
    _checkSafetySettings(safetySettings, developerApi: developerApi);
  }
  if (generationConfig != null) {
    _checkGenerationConfig(generationConfig);
    _checkJson(generationConfig.toJson(), 'generationConfig');
  }
  if (tools != null) {
    for (int i = 0; i < tools.length; i++) {
      _checkJson(tools[i].toJson(), 'tools[$i]');
    }
  }
  if (toolConfig != null) {
    _checkJson(toolConfig.toJson(), 'toolConfig');
  }
  final LatLng? latLng = toolConfig?.retrievalConfig?.latLng;
  if (latLng != null) {
    _checkFinite(latLng.latitude, 'toolConfig.retrievalConfig.latLng.latitude');
    _checkFinite(
      latLng.longitude,
      'toolConfig.retrievalConfig.latLng.longitude',
    );
  }
}

/// Checks a server prompt template id, which goes into the URL path: a letter or digit, then
/// letters, digits, `.`, `_` and `-`, up to 128 characters in all.
void checkTemplateId(String templateId) {
  if (!_modelName.hasMatch(templateId)) {
    throw ArgumentError.value(
      templateId,
      'templateId',
      'Expected a letter or digit, then letters, digits, ".", "_" and "-", up to '
          '128 characters',
    );
  }
}

/// Checks the input variables and the tool options of a template request before anything is
/// sent: every value JSON can encode, and a finite location.
void checkTemplateRequest(
  Map<String, Object?> inputs,
  TemplateToolConfig? toolConfig,
) {
  _checkJson(inputs, 'inputs');
  if (toolConfig != null) {
    _checkJson(toolConfig.toJson(), 'toolConfig');
    final LatLng? latLng = toolConfig.retrievalConfig?.latLng;
    if (latLng != null) {
      _checkFinite(
        latLng.latitude,
        'toolConfig.retrievalConfig.latLng.latitude',
      );
      _checkFinite(
        latLng.longitude,
        'toolConfig.retrievalConfig.latLng.longitude',
      );
    }
  }
}

/// Checks the template tools of a template model: every one JSON can encode, so that no NaN or
/// infinite number of a schema reaches a request. Throws [ArgumentError] naming the field.
void checkTemplateTools(List<TemplateTool>? tools) {
  if (tools == null) {
    return;
  }
  for (int i = 0; i < tools.length; i++) {
    _checkJson(tools[i].toJson(), 'tools[$i]');
  }
}

/// Checks the result of an automatic function: JSON must encode it. Throws [ArgumentError] naming
/// the field under [path], never the value.
void checkFunctionResult(Map<String, Object?> result, String path) =>
    _checkJson(result, path);

/// Returns [history] as a list after checking the history rules, in order: the first content has
/// role `user`; every role is `user`, `model` or `function` and every content has a part; user-side
/// (`user` or `function`) and `model` contents alternate.
List<Content> checkHistory(Iterable<Content> history) {
  final List<Content> contents = List<Content>.of(history);
  if (contents.isNotEmpty && contents.first.role != ContentRole.user) {
    throw ArgumentError.value(
      contents.first.role,
      'history[0].role',
      'The first content of a history must have role user',
    );
  }
  for (int i = 0; i < contents.length; i++) {
    final Content content = contents[i];
    if (!_promptRoles.contains(content.role)) {
      throw ArgumentError.value(
        content.role,
        'history[$i].role',
        'Expected user, model or function',
      );
    }
    if (content.parts.isEmpty) {
      throw ArgumentError.value(
        content.parts,
        'history[$i].parts',
        'Must not be empty',
      );
    }
    _checkEncodableParts(content, 'history[$i]');
  }
  for (int i = 1; i < contents.length; i++) {
    final bool previousIsModel = contents[i - 1].role == ContentRole.model;
    final bool currentIsModel = contents[i].role == ContentRole.model;
    if (previousIsModel == currentIsModel) {
      throw ArgumentError.value(
        contents[i].role,
        'history[$i].role',
        currentIsModel
            ? 'A model content must follow a user or function content'
            : 'A user or function content must follow a model content',
      );
    }
  }
  return contents;
}

/// Checks a chat message: role `user` or null, at least one part, either only function-response
/// parts or none, and parts that can be encoded.
void checkMessage(Content message) {
  final ContentRole? role = message.role;
  if (role != null && role != ContentRole.user) {
    throw ArgumentError.value(
      role,
      'message.role',
      role == ContentRole.system
          ? 'A system content belongs in systemInstruction'
          : 'A chat message must have role user or null',
    );
  }
  if (message.parts.isEmpty) {
    throw ArgumentError.value(
      message.parts,
      'message.parts',
      'Must not be empty',
    );
  }
  final int responses = message.parts.whereType<FunctionResponse>().length;
  if (responses != 0 && responses != message.parts.length) {
    throw ArgumentError.value(
      message.parts,
      'message.parts',
      'A message holds either only function responses or none',
    );
  }
  _checkEncodableParts(message, 'message');
}

/// Whether a chat turn with [response] as its reply is added to the history: the first candidate's
/// content has a part and its finish reason is not blocking.
bool canAppendTurn(GenerateContentResponse response) {
  if (response.candidates.isEmpty) {
    return false;
  }
  final Candidate first = response.candidates.first;
  return first.content.parts.isNotEmpty &&
      !isBlockingFinishReason(first.finishReason);
}

/// Whether [aggregate], the reply a stream's chunks add up to, was cut: the stream ended without
/// error, and its first candidate has no finish reason and asks for no function. The server ends
/// every answer with a finish reason, so a stream that closed without one stopped part way. A reply
/// with function calls is not counted: the app, or the chat, must be able to answer it.
bool isCutStreamReply(GenerateContentResponse aggregate) =>
    aggregate.candidates.isNotEmpty &&
    aggregate.candidates.first.finishReason == null &&
    !aggregate.candidates.first.content.parts.any(
      (Part part) => part is FunctionCall,
    );

void _checkSafetySettings(
  List<SafetySetting> settings, {
  required bool developerApi,
}) {
  for (int i = 0; i < settings.length; i++) {
    final SafetySetting setting = settings[i];
    if (setting.category == HarmCategory.unknown) {
      throw ArgumentError.value(
        setting.category,
        'safetySettings[$i].category',
        'HarmCategory.unknown cannot be sent',
      );
    }
    if (developerApi && setting.method != null) {
      throw const FirebaseAIException(
        code: 'unsupported',
        message:
            'SafetySetting.method is not supported by the Gemini Developer '
            'API; use FirebaseAI.agentPlatform or remove it.',
      );
    }
  }
}

void _checkGenerationConfig(GenerationConfig config) {
  final Map<String, double?> doubles = <String, double?>{
    'temperature': config.temperature,
    'topP': config.topP,
    'presencePenalty': config.presencePenalty,
    'frequencyPenalty': config.frequencyPenalty,
  };
  for (final MapEntry<String, double?> entry in doubles.entries) {
    final double? value = entry.value;
    if (value != null) {
      _checkFinite(value, 'generationConfig.${entry.key}');
    }
  }
  final Schema? schema = config.responseSchema;
  if (schema != null) {
    _checkSchema(schema, 'generationConfig.responseSchema');
  }
  final MultiSpeakerVoiceConfig? speakers =
      config.speechConfig?.multiSpeakerVoiceConfig;
  if (speakers != null) {
    _checkSpeakers(speakers.speakerVoiceConfigs);
  }
}

/// The number of speakers a multi-speaker request takes: "MultiSpeakerVoiceConfig requires 2 core
/// prebuilt voices per request" (Firebase AI Logic, "Generate speech with multiple speakers").
const int _multiSpeakerCount = 2;

void _checkSpeakers(List<SpeakerVoiceConfig> speakers) {
  const String name =
      'generationConfig.speechConfig.multiSpeakerVoiceConfig.'
      'speakerVoiceConfigs';
  if (speakers.length != _multiSpeakerCount) {
    throw ArgumentError.value(
      speakers.length,
      name,
      'A multi-speaker configuration takes exactly $_multiSpeakerCount '
      'speakers; for more, send one single-speaker request per speaker',
    );
  }
  final Set<String> seen = <String>{};
  for (int i = 0; i < speakers.length; i++) {
    final String speaker = speakers[i].speaker;
    if (!seen.add(speaker)) {
      throw ArgumentError.value(
        speaker,
        '$name[$i].speaker',
        'Each speaker needs a distinct name',
      );
    }
  }
}

void _checkSchema(Schema schema, String name) {
  switch (schema) {
    case IntegerSchema(:final int? minimum, :final int? maximum):
      _checkBounds(minimum, maximum, name);
    case NumberSchema(:final double? minimum, :final double? maximum):
      _checkBounds(minimum, maximum, name);
    case ArraySchema(:final Schema items):
      _checkSchema(items, '$name.items');
    case ObjectSchema(:final Map<String, Schema> properties):
      for (final MapEntry<String, Schema> entry in properties.entries) {
        _checkSchema(entry.value, '$name.properties[${entry.key}]');
      }
    case AnyOfSchema(:final List<Schema> anyOf):
      for (int i = 0; i < anyOf.length; i++) {
        _checkSchema(anyOf[i], '$name.anyOf[$i]');
      }
    case StringSchema() || EnumSchema() || BooleanSchema():
      break;
  }
}

void _checkBounds(num? minimum, num? maximum, String name) {
  if (minimum != null) {
    _checkFinite(minimum, '$name.minimum');
  }
  if (maximum != null) {
    _checkFinite(maximum, '$name.maximum');
  }
}

void _checkFinite(num value, String name) {
  if (!value.isFinite) {
    throw ArgumentError.value(value, name, 'Must be a finite number');
  }
}

/// The JSON values a part holds as given by the application: function arguments and responses,
/// and unknown parts. The other part types hold only text and bytes.
void _checkEncodableParts(Content content, String path) {
  for (int j = 0; j < content.parts.length; j++) {
    final String part = '$path.parts[$j]';
    switch (content.parts[j]) {
      case FunctionCall(:final Map<String, Object?> args):
        _checkJson(args, '$part.functionCall.args');
      case FunctionResponse(:final Map<String, Object?> response):
        _checkJson(response, '$part.functionResponse.response');
      case UnknownPart(:final Map<String, Object?> data):
        _checkJson(data, part);
      case TextPart() ||
          InlineDataPart() ||
          FileData() ||
          ExecutableCodePart() ||
          CodeExecutionResultPart():
        break;
    }
  }
}

const int _maxEncodeDepth = 128;

/// Throws [ArgumentError] naming the first field of [value] (at [path]) that `jsonEncode` cannot
/// write. The value itself is never part of the message.
void _checkJson(Object? value, String path) {
  try {
    jsonEncode(value);
  } on JsonUnsupportedObjectError {
    throw ArgumentError(
      'Cannot be encoded as JSON: a NaN or infinite number, a map key that is '
      'not text, a cycle, or an object without a working toJson',
      _firstUnencodable(value, path, 0) ?? path,
    );
  }
}

String? _firstUnencodable(Object? value, String path, int depth) {
  if (depth > _maxEncodeDepth) {
    return path;
  }
  return switch (value) {
    null || bool() || String() => null,
    num() => value.isFinite ? null : path,
    List<Object?>() => _firstInList(value, path, depth),
    Map<Object?, Object?>() => _firstInMap(value, path, depth),
    _ => _encodes(value) ? null : path,
  };
}

String? _firstInList(List<Object?> list, String path, int depth) {
  for (int i = 0; i < list.length; i++) {
    final String? found = _firstUnencodable(list[i], '$path[$i]', depth + 1);
    if (found != null) {
      return found;
    }
  }
  return null;
}

String? _firstInMap(Map<Object?, Object?> map, String path, int depth) {
  for (final MapEntry<Object?, Object?> entry in map.entries) {
    final Object? key = entry.key;
    if (key is! String) {
      return path;
    }
    final String? found = _firstUnencodable(
      entry.value,
      '$path.$key',
      depth + 1,
    );
    if (found != null) {
      return found;
    }
  }
  return null;
}

bool _encodes(Object value) {
  try {
    jsonEncode(value);
    return true;
  } on JsonUnsupportedObjectError {
    return false;
  }
}
