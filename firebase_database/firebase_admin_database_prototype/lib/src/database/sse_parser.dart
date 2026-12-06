// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

/// A parser for `text/event-stream` bodies (server-sent events), as the
/// WHATWG HTML standard describes it ("Interpreting an event stream").
///
/// Internal: no barrel exports it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:meta/meta.dart';

/// One dispatched server-sent event.
@internal
final class SseEvent {
  const SseEvent(this.event, this.data, {this.id, this.retry});

  /// The event type (`message` when the stream named none).
  final String event;

  /// The data lines, joined with `\n`.
  final String data;

  /// The last event ID seen, if any.
  final String? id;

  /// The reconnection time the server last asked for with `retry:`, if it
  /// did.
  final Duration? retry;

  @override
  String toString() => 'SseEvent($event, $data)';
}

/// The stream error of an [SseParser] whose input has a line, or an event's
/// data, longer than the parser's limit. Nothing follows it.
@internal
final class SseTooLongException implements Exception {
  const SseTooLongException(this.maxLength);

  /// The limit that was passed, in UTF-16 code units.
  final int maxLength;

  @override
  String toString() =>
      'SseTooLongException: a line or an event of the event stream is longer '
      'than $maxLength characters';
}

/// Turns the bytes of an event stream into [SseEvent]s.
///
/// Bytes may arrive in chunks of any size: UTF-8 sequences and lines split
/// across chunks are reassembled; `\n`, `\r\n` and `\r` end lines. Fields are
/// `event`, `data` (several lines joined with `\n`), `id` and `retry`; lines
/// starting with `:` are comments; an event is dispatched on a blank line,
/// and one left incomplete when the stream ends is dropped.
///
/// A line, or the data of one event, longer than [maxLength] UTF-16 code
/// units ends the stream with an [SseTooLongException], so that a server
/// cannot make the parser buffer without limit.
@internal
final class SseParser extends StreamTransformerBase<List<int>, SseEvent> {
  const SseParser({this.maxLength = defaultMaxLength});

  /// 16 MiB.
  static const defaultMaxLength = 16 * 1024 * 1024;

  /// The longest line, and the longest data of one event.
  final int maxLength;

  @override
  Stream<SseEvent> bind(Stream<List<int>> stream) => Stream.eventTransformed(
    stream.transform(const Utf8Decoder(allowMalformed: true)),
    (out) => _SseSink(out, maxLength),
  );
}

/// Splits text into lines and folds them into events. A plain sink (not an
/// `async*` generator), so that cancelling the parsed stream cancels the byte
/// stream at once. It splits lines itself because `LineSplitter` buffers an
/// unterminated line without limit.
final class _SseSink implements EventSink<String> {
  _SseSink(this._out, this._maxLength);

  final EventSink<SseEvent> _out;
  final int _maxLength;
  final _partial = StringBuffer();
  var _afterCr = false;
  var _failed = false;
  var _first = true;
  String? _type;
  final _data = StringBuffer();
  var _hasData = false;
  String? _lastId;
  Duration? _retry;

  @override
  void add(String chunk) {
    if (_failed || chunk.isEmpty) return;
    var start = 0;
    // The `\n` of a `\r\n` that was split across chunks.
    if (_afterCr && chunk.codeUnitAt(0) == 0x0a) start = 1;
    _afterCr = false;
    for (var i = start; i < chunk.length; i++) {
      final unit = chunk.codeUnitAt(i);
      if (unit != 0x0a && unit != 0x0d) continue;
      if (!_buffer(chunk, start, i)) return;
      final line = _partial.toString();
      _partial.clear();
      _line(line);
      if (_failed) return;
      if (unit == 0x0d) {
        if (i + 1 == chunk.length) {
          _afterCr = true;
        } else if (chunk.codeUnitAt(i + 1) == 0x0a) {
          i++;
        }
      }
      start = i + 1;
    }
    _buffer(chunk, start, chunk.length);
  }

  /// Adds `chunk[start..end)` to the current line; false when that passes
  /// the limit (the stream has then failed).
  bool _buffer(String chunk, int start, int end) {
    if (_partial.length + end - start > _maxLength) return _fail();
    _partial.write(chunk.substring(start, end));
    return true;
  }

  bool _fail() {
    _failed = true;
    _partial.clear();
    _data.clear();
    _out
      ..addError(SseTooLongException(_maxLength))
      ..close();
    return false;
  }

  void _line(String line) {
    if (_first) {
      _first = false;
      if (line.startsWith('\uFEFF')) line = line.substring(1);
    }
    if (line.isEmpty) {
      if (_hasData) {
        final type = _type;
        _out.add(
          SseEvent(
            type == null || type.isEmpty ? 'message' : type,
            _data.toString(),
            id: _lastId,
            retry: _retry,
          ),
        );
      }
      _type = null;
      _data.clear();
      _hasData = false;
      return;
    }
    if (line.startsWith(':')) return;

    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);

    switch (field) {
      case 'event':
        _type = value;
      case 'data':
        if (_data.length + value.length + 1 > _maxLength) {
          _fail();
          return;
        }
        if (_hasData) _data.write('\n');
        _data.write(value);
        _hasData = true;
      case 'id':
        if (!value.contains('\u0000')) _lastId = value;
      case 'retry':
        // A value too large for an int is ignored, like any other bad one.
        if (_digits.hasMatch(value)) {
          if (int.tryParse(value) case final milliseconds?) {
            _retry = Duration(milliseconds: milliseconds);
          }
        }
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (!_failed) _out.addError(error, stackTrace);
  }

  @override
  void close() {
    if (!_failed) _out.close();
  }
}

final _digits = RegExp(r'^\d+$');
