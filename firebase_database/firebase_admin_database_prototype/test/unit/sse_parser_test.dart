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

import 'dart:async';
import 'dart:convert';

import 'package:firebase_admin_database_prototype/src/database/sse_parser.dart';
import 'package:test/test.dart';

void main() {
  Future<List<SseEvent>> parse(List<List<int>> chunks) =>
      Stream.fromIterable(chunks).transform(const SseParser()).toList();

  List<String> describe(List<SseEvent> events) => [
    for (final e in events) '${e.event}|${e.data}',
  ];

  test('RTDB events', () async {
    final events = await parse([
      utf8.encode(
        'event: put\ndata: {"path":"/","data":1}\n\n'
        'event: keep-alive\ndata: null\n\n',
      ),
    ]);
    expect(describe(events), ['put|{"path":"/","data":1}', 'keep-alive|null']);
  });

  test('every split point of a stream gives the same events', () async {
    final bytes = utf8.encode(
      'event: patch\r\ndata: {"path":"/ü","data":"€😀"}\r\n\r\n'
      ': comment\rid: 7\revent:cancel\rdata:Permission denied\r\r',
    );
    final whole = describe(await parse([bytes]));
    expect(whole, [
      'patch|{"path":"/ü","data":"€😀"}',
      'cancel|Permission denied',
    ]);
    for (var i = 1; i < bytes.length; i++) {
      final split = await parse([bytes.sublist(0, i), bytes.sublist(i)]);
      expect(describe(split), whole, reason: 'split at $i');
    }
    // One byte at a time.
    expect(
      describe(
        await parse([
          for (final b in bytes) [b],
        ]),
      ),
      whole,
    );
  });

  test('multi-line data is joined with newlines', () async {
    final events = await parse([utf8.encode('data: a\ndata:  b\ndata\n\n')]);
    expect(events.single.event, 'message');
    expect(events.single.data, 'a\n b\n');
  });

  test('comments and blank blocks dispatch nothing', () async {
    expect(await parse([utf8.encode(':hi\n\n\nevent: x\n\n')]), isEmpty);
  });

  test('id and retry; retry is kept for later events', () async {
    final events = await parse([
      utf8.encode(
        'retry: 2500\nid: 1\ndata: a\n\ndata: b\n\nretry: x\ndata: c\n\n',
      ),
    ]);
    expect(events.map((e) => e.id), ['1', '1', '1']);
    expect(events.map((e) => e.retry), [
      const Duration(milliseconds: 2500),
      const Duration(milliseconds: 2500),
      const Duration(milliseconds: 2500),
    ]);
  });

  test('a leading BOM is dropped; an unfinished event is dropped', () async {
    final events = await parse([
      [0xEF, 0xBB, 0xBF],
      utf8.encode('event: put\ndata: 1\n\nevent: put\ndata: 2'),
    ]);
    expect(describe(events), ['put|1']);
  });

  test('events arrive as soon as their block is complete', () async {
    final controller = StreamController<List<int>>();
    final events = <SseEvent>[];
    controller.stream.transform(const SseParser()).listen(events.add);
    controller.add(utf8.encode('event: put\ndata: 1\n'));
    await pumpEventQueue();
    expect(events, isEmpty);
    controller.add(utf8.encode('\nevent: put\n'));
    await pumpEventQueue();
    expect(describe(events), ['put|1']);
    await controller.close();
  });
}
