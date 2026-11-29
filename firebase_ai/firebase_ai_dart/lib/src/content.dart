import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_ai_dart/src/json_value.dart';
import 'package:meta/meta.dart';

/// Who wrote a [Content].
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard) branch.
enum ContentRole {
  /// The application or its user (`user`). The role of a prompt and of a function response.
  user('user'),

  /// The model (`model`): a reply, for example one restored into a chat history.
  model('model'),

  /// A function's result (`function`), the role older code gives a function response.
  function('function'),

  /// A system instruction (`system`). Only [Content.system] and `systemInstruction` take it; a
  /// prompt, a history or a chat message that holds it is refused with an [ArgumentError].
  system('system');

  const ContentRole(this._wire);

  final String _wire;

  /// The wire string.
  String toJson() => _wire;

  static ContentRole? _fromWire(Object? wire) {
    for (final ContentRole role in values) {
      if (role._wire == wire) {
        return role;
      }
    }
    return null;
  }
}

/// One message of a conversation: a [role] and its [parts].
///
/// A prompt is a list of contents. The factories build the common ones; [Content.system] is only
/// for `systemInstruction`.
@immutable
final class Content {
  /// Creates a content with [role] and [parts]. A null [role] is not sent.
  ///
  /// The parts are copied: changing [parts] afterwards does not change this content.
  Content(this.role, Iterable<Part> parts)
    : parts = List<Part>.unmodifiable(parts);

  /// The author. Null is sent as no role, which the server reads as [ContentRole.user].
  final ContentRole? role;

  /// The parts of the message; unmodifiable.
  final List<Part> parts;

  /// A user message with one text part.
  factory Content.text(String text) =>
      Content(ContentRole.user, <Part>[TextPart(text)]);

  /// A user message with several parts, for example text and an image.
  factory Content.multi(Iterable<Part> parts) =>
      Content(ContentRole.user, parts);

  /// A model message, for example a reply restored into a chat history.
  factory Content.model(Iterable<Part> parts) =>
      Content(ContentRole.model, parts);

  /// A user message with one inline-data part holding [bytes] of [mimeType].
  factory Content.inlineData(String mimeType, Uint8List bytes) =>
      Content(ContentRole.user, <Part>[InlineDataPart(mimeType, bytes)]);

  /// A user message answering the function call [name] with [response].
  ///
  /// Pass the call's [id] when the model gave one.
  factory Content.functionResponse(
    String name,
    Map<String, Object?> response, {
    String? id,
  }) => Content(ContentRole.user, <Part>[
    FunctionResponse(name, response, id: id),
  ]);

  /// A user message answering several function calls at once.
  factory Content.functionResponses(Iterable<FunctionResponse> responses) =>
      Content(ContentRole.user, responses);

  /// A system instruction with one text part, for `systemInstruction`.
  ///
  /// A prompt or a chat message that contains it is refused with an [ArgumentError].
  factory Content.system(String instructions) =>
      Content(ContentRole.system, <Part>[TextPart(instructions)]);

  /// The JSON object sent to the server: `role` (when not null) and `parts`.
  Map<String, Object?> toJson() => <String, Object?>{
    if (role case final ContentRole role) 'role': role.toJson(),
    'parts': <Object?>[for (final Part part in parts) part.toJson()],
  };

  /// Equal when [other] has the same [role] and equal [parts] in the same order.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Content &&
          other.role == role &&
          other.parts.length == parts.length &&
          _partsEqual(other.parts);

  bool _partsEqual(List<Part> others) {
    for (int i = 0; i < parts.length; i++) {
      if (parts[i] != others[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(role, Object.hashAll(parts));

  /// Reads a content from a server response.
  ///
  /// Decoding is lenient: a missing, non-text or unknown `role` becomes [ContentRole.model], a
  /// field of the wrong type is ignored, a part with no keys is dropped, and a part this version
  /// does not know (or whose inline data is not valid base64) becomes an [UnknownPart].
  factory Content.fromJson(Map<String, Object?> json) {
    final Object? parts = json['parts'];
    final List<Part> decoded = <Part>[
      if (parts is List<Object?>)
        for (final Object? part in parts)
          if (part is Map<String, Object?>) ?_partFromJson(part),
    ];
    return Content(
      ContentRole._fromWire(json['role']) ?? ContentRole.model,
      decoded,
    );
  }
}

/// One piece of a [Content]: text, data, a function call or response, code, or a part this version
/// does not know.
///
/// [isThought] and [thoughtSignature] apply to every part type. Send a model reply back with its
/// signatures, or the model may end with `MISSING_THOUGHT_SIGNATURE`.
///
/// Adding a subtype is a breaking change and ships only in a major release. A part type the
/// server adds before then is read as an [UnknownPart].
@immutable
sealed class Part {
  /// Sets the thought fields shared by every part type.
  const Part({this.isThought = false, this.thoughtSignature});

  /// Whether the part is a thought summary (wire `thought`). Written only when true.
  final bool isThought;

  /// The model's opaque signature of its thinking (wire `thoughtSignature`). Written when not null.
  final String? thoughtSignature;

  /// The JSON object sent to the server.
  Map<String, Object?> toJson();

  /// What [==] compares: [toJson], except that [InlineDataPart] keeps its bytes unencoded.
  Map<String, Object?> _valueJson() => toJson();

  /// Equal when [other] is of the same class and sends the same JSON. An [InlineDataPart] compares
  /// its bytes as they are when compared: changing them changes the part's hash code.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Part &&
          other.runtimeType == runtimeType &&
          jsonEquals(other._valueJson(), _valueJson());

  @override
  int get hashCode => jsonHash(_valueJson());

  Map<String, Object?> _withThought(String key, Object? value) =>
      <String, Object?>{
        key: value,
        if (isThought) 'thought': true,
        if (thoughtSignature case final String signature)
          'thoughtSignature': signature,
      };
}

/// A text part.
final class TextPart extends Part {
  /// Creates a text part.
  const TextPart(
    this.text, {
    this.speechMetadata,
    super.isThought,
    super.thoughtSignature,
  });

  /// The text.
  final String text;

  /// Who says [text] and how, for speech output (wire `speechMetadata`). Written when not null.
  final SpeechMetadata? speechMetadata;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ..._withThought('text', text),
    if (speechMetadata case final SpeechMetadata metadata)
      'speechMetadata': metadata.toJson(),
  };
}

/// Who says a [TextPart] and in which style, for speech output.
///
/// With a multi-speaker `SpeechConfig`, [speaker] names one of its speakers.
@immutable
final class SpeechMetadata {
  /// Creates speech metadata.
  const SpeechMetadata({this.speaker, this.style});

  /// The speaker of the text.
  final String? speaker;

  /// The vocal style in plain language, for example `cheerful`.
  final String? style;

  /// The `speechMetadata` JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'speaker': ?speaker,
    'style': ?style,
  };
}

/// The part of a video the model reads, for an [InlineDataPart] or a [FileData] holding a video.
///
/// Both offsets go on the wire as protobuf durations with 0, 3 or 6 fractional digits, for example
/// `12s` or `12.500s`. An offset read back is null past 999,999,999 seconds (about 31 years), far
/// beyond any video.
@immutable
final class VideoMetadata {
  /// Creates video metadata. A null offset is not sent.
  const VideoMetadata({this.startOffset, this.endOffset});

  /// Where the clip starts.
  final Duration? startOffset;

  /// Where the clip ends.
  final Duration? endOffset;

  /// The `videoMetadata` JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    if (startOffset case final Duration offset)
      'startOffset': _encodeDuration(offset),
    if (endOffset case final Duration offset)
      'endOffset': _encodeDuration(offset),
  };
}

/// Bytes sent inline, for example an image; base64 on the wire.
final class InlineDataPart extends Part {
  /// Creates an inline-data part.
  const InlineDataPart(
    this.mimeType,
    this.bytes, {
    this.videoMetadata,
    super.isThought,
    super.thoughtSignature,
  });

  /// The media type of [bytes], for example `image/png`.
  final String mimeType;

  /// The data.
  final Uint8List bytes;

  /// The clip of a video to read (wire `videoMetadata`). Written when not null.
  final VideoMetadata? videoMetadata;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ..._withThought('inlineData', <String, Object?>{
      'mimeType': mimeType,
      'data': base64Encode(bytes),
    }),
    if (videoMetadata case final VideoMetadata metadata)
      'videoMetadata': metadata.toJson(),
  };

  @override
  Map<String, Object?> _valueJson() => <String, Object?>{
    ..._withThought('inlineData', <String, Object?>{
      'mimeType': mimeType,
      'data': bytes,
    }),
    if (videoMetadata case final VideoMetadata metadata)
      'videoMetadata': metadata.toJson(),
  };
}

/// A reference to a file the backend reads, for example a `gs://` URI.
final class FileData extends Part {
  /// Creates a file-data part.
  const FileData(
    this.mimeType,
    this.fileUri, {
    this.videoMetadata,
    super.isThought,
    super.thoughtSignature,
  });

  /// The media type of the file.
  final String mimeType;

  /// The URI of the file.
  final String fileUri;

  /// The clip of a video to read (wire `videoMetadata`). Written when not null.
  final VideoMetadata? videoMetadata;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ..._withThought('fileData', <String, Object?>{
      'mimeType': mimeType,
      'fileUri': fileUri,
    }),
    if (videoMetadata case final VideoMetadata metadata)
      'videoMetadata': metadata.toJson(),
  };
}

/// A call to one of the declared functions, made by the model.
final class FunctionCall extends Part {
  /// Creates a function-call part.
  const FunctionCall(
    this.name,
    this.args, {
    this.id,
    super.isThought,
    super.thoughtSignature,
  });

  /// The name of the function.
  final String name;

  /// The arguments, as the model wrote them.
  final Map<String, Object?> args;

  /// The id of the call, when the model gave one; answer with the same id.
  final String? id;

  @override
  Map<String, Object?> toJson() =>
      _withThought('functionCall', <String, Object?>{
        if (id case final String id) 'id': id,
        'name': name,
        'args': args,
      });
}

/// The result of a function call, sent back to the model.
final class FunctionResponse extends Part {
  /// Creates a function-response part.
  const FunctionResponse(
    this.name,
    this.response, {
    this.id,
    super.isThought,
    super.thoughtSignature,
  });

  /// The name of the function that was called.
  final String name;

  /// The result, as a JSON object.
  final Map<String, Object?> response;

  /// The id of the call this answers, when the call had one.
  final String? id;

  @override
  Map<String, Object?> toJson() =>
      _withThought('functionResponse', <String, Object?>{
        if (id case final String id) 'id': id,
        'name': name,
        'response': response,
      });
}

/// The language of an [ExecutableCodePart].
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard) branch.
/// A part whose language this version does not know is decoded as an [UnknownPart], so it is still
/// sent back unchanged.
enum CodeLanguage {
  /// No language given (`LANGUAGE_UNSPECIFIED`).
  unspecified('LANGUAGE_UNSPECIFIED'),

  /// Python (`PYTHON`).
  python('PYTHON');

  const CodeLanguage(this._wire);

  final String _wire;

  /// The wire string.
  String toJson() => _wire;

  static CodeLanguage? _fromWire(String wire) {
    for (final CodeLanguage language in values) {
      if (language._wire == wire) {
        return language;
      }
    }
    return null;
  }
}

/// How the run of an [ExecutableCodePart] ended.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard) branch.
/// A part whose outcome this version does not know is decoded as an [UnknownPart], so it is still
/// sent back unchanged.
enum CodeOutcome {
  /// No outcome given (`OUTCOME_UNSPECIFIED`).
  unspecified('OUTCOME_UNSPECIFIED'),

  /// The code ran without error (`OUTCOME_OK`).
  ok('OUTCOME_OK'),

  /// The code failed (`OUTCOME_FAILED`); the output holds the error.
  failed('OUTCOME_FAILED'),

  /// The code ran past its time limit (`OUTCOME_DEADLINE_EXCEEDED`).
  deadlineExceeded('OUTCOME_DEADLINE_EXCEEDED');

  const CodeOutcome(this._wire);

  final String _wire;

  /// The wire string.
  String toJson() => _wire;

  static CodeOutcome? _fromWire(String wire) {
    for (final CodeOutcome outcome in values) {
      if (outcome._wire == wire) {
        return outcome;
      }
    }
    return null;
  }
}

/// Code the model wrote for the code-execution tool.
final class ExecutableCodePart extends Part {
  /// Creates an executable-code part.
  const ExecutableCodePart({
    this.language,
    this.code,
    super.isThought,
    super.thoughtSignature,
  });

  /// The language; null when the server sent none.
  final CodeLanguage? language;

  /// The code.
  final String? code;

  @override
  Map<String, Object?> toJson() =>
      _withThought('executableCode', <String, Object?>{
        if (language case final CodeLanguage language)
          'language': language.toJson(),
        if (code case final String code) 'code': code,
      });
}

/// The result of running an [ExecutableCodePart].
final class CodeExecutionResultPart extends Part {
  /// Creates a code-execution-result part.
  const CodeExecutionResultPart({
    this.outcome,
    this.output,
    super.isThought,
    super.thoughtSignature,
  });

  /// How the run ended; null when the server sent none.
  final CodeOutcome? outcome;

  /// What the code printed, or the error.
  final String? output;

  @override
  Map<String, Object?> toJson() =>
      _withThought('codeExecutionResult', <String, Object?>{
        if (outcome case final CodeOutcome outcome) 'outcome': outcome.toJson(),
        if (output case final String output) 'output': output,
      });
}

/// A part this version does not know, kept as its JSON and sent back unchanged.
final class UnknownPart extends Part {
  /// Creates a part holding [data].
  const UnknownPart(this.data);

  /// The part's JSON object.
  final Map<String, Object?> data;

  /// Whether [data] has `thought: true`.
  @override
  bool get isThought => data['thought'] == true;

  /// The `thoughtSignature` of [data], when it is text.
  @override
  String? get thoughtSignature => switch (data['thoughtSignature']) {
    final String signature => signature,
    _ => null,
  };

  @override
  Map<String, Object?> toJson() => data;
}

/// Decodes one part; null for a part with no keys, which is dropped.
Part? _partFromJson(Map<String, Object?> json) {
  if (json.isEmpty) {
    return null;
  }
  final bool thought = json['thought'] == true;
  final Object? rawSignature = json['thoughtSignature'];
  final String? signature = rawSignature is String ? rawSignature : null;
  final Part? known = _knownPart(json, thought, signature);
  return known ?? UnknownPart(UnmodifiableMapView<String, Object?>(json));
}

/// The first known key decides the type, in the order JS uses (`assignPartType`).
Part? _knownPart(Map<String, Object?> json, bool thought, String? signature) {
  if (json['text'] case final String text) {
    return TextPart(
      text,
      speechMetadata: _speechMetadata(json['speechMetadata']),
      isThought: thought,
      thoughtSignature: signature,
    );
  }
  final VideoMetadata? video = _videoMetadata(json['videoMetadata']);
  if (json['inlineData'] case final Map<String, Object?> data) {
    return _inlineData(data, video, thought, signature);
  }
  if (json['functionCall'] case final Map<String, Object?> call) {
    return _functionCall(call, thought, signature);
  }
  if (json['functionResponse'] case final Map<String, Object?> response) {
    return _functionResponse(response, thought, signature);
  }
  if (json['fileData'] case final Map<String, Object?> file) {
    return _fileData(file, video, thought, signature);
  }
  return _codePart(json, thought, signature);
}

Part? _inlineData(
  Map<String, Object?> json,
  VideoMetadata? video,
  bool thought,
  String? signature,
) {
  final Object? mimeType = json['mimeType'];
  final Object? data = json['data'];
  if (mimeType is! String || data is! String) {
    return null;
  }
  final Uint8List bytes;
  try {
    bytes = base64Decode(data);
  } on FormatException {
    return null;
  }
  return InlineDataPart(
    mimeType,
    bytes,
    videoMetadata: video,
    isThought: thought,
    thoughtSignature: signature,
  );
}

Part? _fileData(
  Map<String, Object?> json,
  VideoMetadata? video,
  bool thought,
  String? signature,
) {
  final Object? mimeType = json['mimeType'];
  final Object? fileUri = json['fileUri'];
  if (mimeType is! String || fileUri is! String) {
    return null;
  }
  return FileData(
    mimeType,
    fileUri,
    videoMetadata: video,
    isThought: thought,
    thoughtSignature: signature,
  );
}

Part? _functionCall(
  Map<String, Object?> json,
  bool thought,
  String? signature,
) {
  final Object? name = json['name'];
  if (name is! String) {
    return null;
  }
  return FunctionCall(
    name,
    _objectOrEmpty(json['args']),
    id: _stringOrNull(json['id']),
    isThought: thought,
    thoughtSignature: signature,
  );
}

Part? _functionResponse(
  Map<String, Object?> json,
  bool thought,
  String? signature,
) {
  final Object? name = json['name'];
  if (name is! String) {
    return null;
  }
  return FunctionResponse(
    name,
    _objectOrEmpty(json['response']),
    id: _stringOrNull(json['id']),
    isThought: thought,
    thoughtSignature: signature,
  );
}

Part? _codePart(Map<String, Object?> json, bool thought, String? signature) {
  if (json['executableCode'] case final Map<String, Object?> code) {
    final String? wire = _stringOrNull(code['language']);
    final CodeLanguage? language = wire == null
        ? null
        : CodeLanguage._fromWire(wire);
    if (wire != null && language == null) {
      return null;
    }
    return ExecutableCodePart(
      language: language,
      code: _stringOrNull(code['code']),
      isThought: thought,
      thoughtSignature: signature,
    );
  }
  if (json['codeExecutionResult'] case final Map<String, Object?> result) {
    final String? wire = _stringOrNull(result['outcome']);
    final CodeOutcome? outcome = wire == null
        ? null
        : CodeOutcome._fromWire(wire);
    if (wire != null && outcome == null) {
      return null;
    }
    return CodeExecutionResultPart(
      outcome: outcome,
      output: _stringOrNull(result['output']),
      isThought: thought,
      thoughtSignature: signature,
    );
  }
  return null;
}

String? _stringOrNull(Object? value) => value is String ? value : null;

/// A `speechMetadata` object; null when absent or not an object. A field of the wrong type is null.
SpeechMetadata? _speechMetadata(Object? value) => value is Map<String, Object?>
    ? SpeechMetadata(
        speaker: _stringOrNull(value['speaker']),
        style: _stringOrNull(value['style']),
      )
    : null;

/// A `videoMetadata` object; null when absent or not an object. An offset that is not a protobuf
/// duration string is null.
VideoMetadata? _videoMetadata(Object? value) => value is Map<String, Object?>
    ? VideoMetadata(
        startOffset: _decodeDuration(value['startOffset']),
        endOffset: _decodeDuration(value['endOffset']),
      )
    : null;

final RegExp _durationPattern = RegExp(r'^(-)?(\d{1,9})(?:\.(\d{1,9}))?s$');

/// A protobuf JSON duration: whole seconds, then 3 or 6 fractional digits when there are any.
String _encodeDuration(Duration value) {
  final String sign = value.isNegative ? '-' : '';
  final int micros = value.inMicroseconds.abs();
  final int seconds = micros ~/ Duration.microsecondsPerSecond;
  final int fraction = micros % Duration.microsecondsPerSecond;
  if (fraction == 0) {
    return '$sign${seconds}s';
  }
  final String digits = fraction % 1000 == 0
      ? (fraction ~/ 1000).toString().padLeft(3, '0')
      : fraction.toString().padLeft(6, '0');
  return '$sign$seconds.${digits}s';
}

/// Reads a protobuf JSON duration such as `12s` or `1.5s`; digits past microseconds are dropped.
Duration? _decodeDuration(Object? value) {
  if (value is! String) {
    return null;
  }
  final RegExpMatch? match = _durationPattern.firstMatch(value);
  if (match == null) {
    return null;
  }
  final int seconds = int.parse(match.group(2)!);
  final String fraction = (match.group(3) ?? '').padRight(6, '0');
  final int micros =
      seconds * Duration.microsecondsPerSecond +
      int.parse(fraction.substring(0, 6));
  return Duration(microseconds: match.group(1) == null ? micros : -micros);
}

Map<String, Object?> _objectOrEmpty(Object? value) =>
    value is Map<String, Object?>
    ? UnmodifiableMapView<String, Object?>(value)
    : const <String, Object?>{};
