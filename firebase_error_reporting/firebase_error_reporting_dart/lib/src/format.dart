import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:stack_trace/stack_trace.dart';

import 'model.dart';

/// How a Dart error becomes the `message` of an Error Reporting event.
///
/// Error Reporting parses stack traces of Java, Python, JavaScript (V8), Ruby, C#, PHP, Go and Rust, not of
/// Dart, so the reporter either rewrites the frames or sends them as Dart prints them. Both formats set the
/// `reportLocation` to the first frame of the program's own code. The console parses [v8], the default, and
/// shows [dart] as text.
// docs/error_reporting_spec.md, section 11.1.
enum MessageFormat {
  /// The frames rewritten as V8 prints `error.stack`: `    at member (uri:line:column)`.
  v8,

  /// The stack trace as Dart prints it.
  dart,
}

/// The parts of an event that come from the error: the message, the location and the fingerprint.
@internal
@immutable
final class FormattedError {
  /// Creates the result of [formatError].
  const FormattedError(this.message, this.reportLocation, this.fingerprint);

  /// The `message`.
  final String message;

  /// The `reportLocation`: the first frame of the program's own code, or a placeholder when no frame is known.
  final SourceLocation? reportLocation;

  /// The error type and the top frame, for the rate limit.
  final String fingerprint;
}

/// The longest header line kept, in characters.
@internal
const int maxHeaderLength = 4096;

/// The longest reason kept in the header, in characters.
const int _maxReasonLength = 200;

/// The URI prefixes of the frames [formatError] leaves out above the first other frame, by default: the core
/// libraries and Flutter. Error Reporting groups by the top frames as sent and titles a group with its top frame,
/// so without these an error thrown inside `List.[]` is titled with `List.[]`, and the same mistake in app code
/// splits into a group per path through the framework.
// docs/error_reporting_spec.md, section 11.1.
const Set<String> defaultLibraryFramePrefixes = <String>{
  'dart:',
  'package:flutter/',
};

/// Packages whose frames are never the program's own code.
const Set<String> _libraryPackages = <String>{
  'flutter',
  'stack_trace',
  'firebase_error_reporting_dart',
};

final RegExp _obfuscatedFrame = RegExp(
  r'^\s*#\d+\s+abs\s+[0-9a-f]+',
  multiLine: true,
);

/// The virtual address of the first frame of an obfuscated stack trace.
final RegExp _obfuscatedVirt = RegExp(
  r'^\s*#\d+\s+abs\s+[0-9a-f]+\s+virt\s+([0-9a-f]+)',
  multiLine: true,
);

/// The most of a stack trace read; longer ones are cut before parsing.
const int _maxStackChars = 1024 * 1024;

/// The longest part of the description in the fingerprint.
const int _maxDescriptionInKind = 100;

/// Bytes kept free under the size cap for the notes the reporter adds to the header.
const int _headerNoteReserve = 96;

/// Line breaks and other control characters, which in a header could start lines that look like stack frames.
final RegExp _controlCharacters = RegExp(
  '[\x00-\x08\x0a-\x1f\x7f\u2028\u2029]',
);

/// [text] cut to at most [max] UTF-16 code units, without splitting a surrogate pair.
@internal
String cutText(String text, int max) {
  if (text.length <= max) {
    return text;
  }
  int end = max;
  if (end > 0 &&
      end < text.length &&
      _isLeadSurrogate(text.codeUnitAt(end - 1)) &&
      _isTrailSurrogate(text.codeUnitAt(end))) {
    end--;
  }
  return text.substring(0, end);
}

bool _isLeadSurrogate(int unit) => unit >= 0xd800 && unit <= 0xdbff;
bool _isTrailSurrogate(int unit) => unit >= 0xdc00 && unit <= 0xdfff;

/// [text] on one line: line breaks become a visible `\n`, other control characters a space.
String _oneLine(String text) => text
    .replaceAll('\r\n', '\\n')
    .replaceAll(RegExp('[\r\n\u2028\u2029]'), '\\n')
    .replaceAll(_controlCharacters, ' ');

/// Formats an error of the type [typeName] whose description is [description] (its `toString()`), with the
/// [stack] where it was thrown, as [format] says.
///
/// The header is `<type>: <description>`, with `[fatal] ` after the colon when [fatal] is set and the first
/// line of [reason] in parentheses at the end. The whole message is cut to [maxBytes] bytes of UTF-8 by
/// dropping frames from the bottom; the header then says how many were dropped. An obfuscated stack trace
/// (`#00 abs … virt …` frames) is always sent as Dart printed it, with the build id it carries.
///
/// In the [MessageFormat.v8] format, the frames at the top whose URI starts with one of [libraryFramePrefixes] are
/// left out, up to the first frame that does not; the header then says how many. The order of the frames is
/// kept. When every frame is a library frame, or [libraryFramePrefixes] is empty, every frame is sent.
@internal
FormattedError formatError({
  required String typeName,
  required String description,
  required StackTrace? stack,
  required MessageFormat format,
  String? reason,
  bool fatal = false,
  int maxBytes = 32 * 1024,
  Set<String> libraryFramePrefixes = defaultLibraryFramePrefixes,
}) {
  String raw = stack?.toString().trimRight() ?? '';
  if (raw.length > _maxStackChars) {
    raw = cutText(raw, _maxStackChars);
  }
  final bool obfuscated = _obfuscatedFrame.hasMatch(raw);
  final List<Frame> frames = obfuscated ? const <Frame>[] : _frames(raw);
  final Frame? own = _ownFrame(frames);
  // The API refuses an event whose message holds no stack trace it parses and that has no location (400, the
  // probe's case B3), so an error without frames gets a placeholder location.
  final SourceLocation location = own == null
      ? SourceLocation(
          filePath: 'unknown',
          lineNumber: 0,
          functionName: obfuscated ? '<obfuscated>' : '<unknown>',
        )
      : SourceLocation(
          filePath: own.uri.toString(),
          lineNumber: own.line ?? 0,
          functionName: own.member ?? '<fn>',
        );
  final int omitted = format == MessageFormat.v8
      ? _leadingLibraryFrames(frames, libraryFramePrefixes)
      : 0;
  final List<Frame> shown = frames.sublist(omitted);
  final Frame? top = shown.isEmpty ? null : shown.first;
  final String type = _oneLine(typeName);
  // The type, the start of the description and the top frame: on the web every error of a type can share
  // the top frame (the throw helper of dart2js), so the description keeps different errors apart.
  final String place = top != null
      ? '${top.uri}:${top.line ?? 0}'
      : obfuscated
      ? 'virt ${_obfuscatedVirt.firstMatch(raw)?.group(1) ?? '?'}'
      : cutText(_firstLine(raw), 200);
  final String fingerprint =
      '$type|${cutText(_oneLine(_firstLine(description)), _maxDescriptionInKind)}|$place';

  final String omittedNote = omitted == 0
      ? ''
      : ' [$omitted library frame${omitted == 1 ? '' : 's'} omitted above]';
  final String header =
      '${_header(type, description, reason, fatal, maxHeaderLength - omittedNote.length)}$omittedNote';
  final List<String> lines = obfuscated || format == MessageFormat.dart
      ? (raw.isEmpty ? const <String>[] : raw.split('\n'))
      : <String>[for (final Frame frame in shown) _v8Frame(frame)];
  return FormattedError(_fit(header, lines, maxBytes), location, fingerprint);
}

String _header(
  String type,
  String description,
  String? reason,
  bool fatal,
  int maxLength,
) {
  // `FormatException: bad input` already starts with its type.
  final String text = description.startsWith('$type:')
      ? description.substring(type.length + 1).trimLeft()
      : description;
  final StringBuffer out = StringBuffer('$type: ');
  if (fatal) {
    out.write('[fatal] ');
  }
  out.write(_oneLine(text));
  final String? firstLine = reason == null
      ? null
      : _oneLine(_firstLine(reason)).trim();
  if (firstLine != null && firstLine.isNotEmpty) {
    out.write(
      ' (${firstLine.length <= _maxReasonLength ? firstLine : '${cutText(firstLine, _maxReasonLength)}…'})',
    );
  }
  final String header = out.toString();
  return header.length <= maxLength ? header : '${cutText(header, maxLength)}…';
}

/// The header and as many [lines] as fit in [maxBytes].
String _fit(String header, List<String> lines, int maxBytes) {
  int size = utf8.encode(header).length;
  int kept = 0;
  for (final String line in lines) {
    final int next = size + 1 + utf8.encode(line).length;
    // Room for the note in the header.
    if (next > maxBytes - _headerNoteReserve) {
      break;
    }
    size = next;
    kept++;
  }
  final int dropped = lines.length - kept;
  final String first = dropped == 0
      ? header
      : '$header [$dropped frames dropped]';
  return <String>[first, ...lines.take(kept)].join('\n');
}

List<Frame> _frames(String raw) {
  if (raw.trim().isEmpty) {
    return const <Frame>[];
  }
  try {
    final List<Frame> frames = <Frame>[
      for (final Frame frame in Trace.parse(raw).frames)
        if (frame is! UnparsedFrame) frame,
    ];
    // A stack taken inside the reporter (`StackTrace.current` for an error
    // recorded without one) starts with the reporter's own frames.
    int start = 0;
    while (start < frames.length &&
        frames[start].package == 'firebase_error_reporting_dart') {
      start++;
    }
    return frames.sublist(start);
  } on Object {
    return const <Frame>[];
  }
}

/// How many frames at the top of [frames] start with one of [prefixes]: 0 when none does, or when all do.
int _leadingLibraryFrames(List<Frame> frames, Set<String> prefixes) {
  if (prefixes.isEmpty) {
    return 0;
  }
  int count = 0;
  while (count < frames.length &&
      prefixes.any(frames[count].uri.toString().startsWith)) {
    count++;
  }
  return count == frames.length ? 0 : count;
}

Frame? _ownFrame(List<Frame> frames) {
  for (final Frame frame in frames) {
    if (!frame.isCore && !_libraryPackages.contains(frame.package)) {
      return frame;
    }
  }
  return frames.isEmpty ? null : frames.first;
}

String _v8Frame(Frame frame) {
  final String member = frame.member ?? '<fn>';
  final int? line = frame.line;
  if (line == null) {
    return '    at $member (${frame.uri})';
  }
  return '    at $member (${frame.uri}:$line:${frame.column ?? 0})';
}

String _firstLine(String text) {
  final int end = text.indexOf('\n');
  return end < 0 ? text : text.substring(0, end);
}
