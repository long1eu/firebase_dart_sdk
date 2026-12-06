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

/// Turns the bytes of an event stream into [SseEvent]s.
///
/// Bytes may arrive in chunks of any size: UTF-8 sequences and lines split
/// across chunks are reassembled; `\n`, `\r\n` and `\r` end lines. Fields are
/// `event`, `data` (several lines joined with `\n`), `id` and `retry`; lines
/// starting with `:` are comments; an event is dispatched on a blank line,
/// and one left incomplete when the stream ends is dropped.
@internal
final class SseParser extends StreamTransformerBase<List<int>, SseEvent> {
  const SseParser();

  @override
  Stream<SseEvent> bind(Stream<List<int>> stream) => Stream.eventTransformed(
    stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter()),
    _SseSink.new,
  );
}

/// Folds lines into events. A plain sink (not an `async*` generator), so
/// that cancelling the parsed stream cancels the byte stream at once.
final class _SseSink implements EventSink<String> {
  _SseSink(this._out);

  final EventSink<SseEvent> _out;
  var _first = true;
  String? _type;
  final _data = StringBuffer();
  var _hasData = false;
  String? _lastId;
  Duration? _retry;

  @override
  void add(String line) {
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
        if (_hasData) _data.write('\n');
        _data.write(value);
        _hasData = true;
      case 'id':
        if (!value.contains('\u0000')) _lastId = value;
      case 'retry':
        if (_digits.hasMatch(value)) {
          _retry = Duration(milliseconds: int.parse(value));
        }
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _out.addError(error, stackTrace);

  @override
  void close() => _out.close();
}

final _digits = RegExp(r'^\d+$');
