// Phase split of receiving one 100k-leaf get answer, offline (no socket): the phases the client
// runs on a WebSocket answer, each timed alone on the same input. Run AOT:
//   dart compile exe bin/profile_100k.dart -o ../build/profile_100k && ../build/profile_100k ../build/dataset_flat_100k_100000.json
import 'dart:convert';
import 'dart:io';

import 'package:firebase_database_dart/src/core/snap/child_key.dart';
import 'package:firebase_database_dart/src/core/snap/child_set.dart';
import 'package:firebase_database_dart/src/core/snap/children_node.dart';
import 'package:firebase_database_dart/src/core/snap/comparators.dart';
import 'package:firebase_database_dart/src/core/snap/indexes/key_index.dart';
import 'package:firebase_database_dart/src/core/snap/leaf_node.dart';
import 'package:firebase_database_dart/src/core/snap/named_node.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/snap/node_from_json.dart';
import 'package:firebase_database_dart/src/core/snap/indexes/priority_index.dart';
import 'package:firebase_database_dart/src/realtime/framing.dart';
import 'package:firebase_database_dart/src/realtime/server_message.dart';

double _mb() => ProcessInfo.currentRss / (1024 * 1024);

void main(List<String> args) {
  final String data = File(args[0]).readAsStringSync();
  final int rounds = args.length > 1 ? int.parse(args[1]) : 7;
  final String text = '{"t":"d","d":{"r":1,"b":{"s":"ok","d":$data}}}';
  final List<String> frames = <String>[
    for (int i = 0; i < text.length; i += 16384)
      text.substring(i, i + 16384 > text.length ? text.length : i + 16384),
  ];
  stdout.writeln('message ${text.length} chars, ${frames.length} frames');
  final Map<String, List<double>> t = <String, List<double>>{};
  final Map<String, double> rss = <String, double>{};
  T time<T>(String name, T Function() f) {
    final Stopwatch w = Stopwatch()..start();
    final T r = f();
    (t[name] ??= <double>[]).add(w.elapsedMicroseconds / 1000);
    rss[name] = _mb();
    return r;
  }

  for (int round = 0; round < rounds; round++) {
    rss['start'] = _mb();
    time('1 utf8Length of the frames', () {
      int n = 0;
      for (final String f in frames) {
        n += utf8Length(f);
      }
      return n;
    });
    final String joined = time('2 join', () => frames.join());
    time('3 checkJsonDepth', () => checkJsonDepth(joined, 32));
    final Object? decoded = time('4 jsonDecode', () => jsonDecode(joined));
    final ServerMessage message = time(
      '5 decodeServerMessage (validation walk)',
      () => decodeServerMessage((decoded! as Map<String, Object?>)['d']),
    );
    final Object? payload =
        ((decoded! as Map<String, Object?>)['d']! as Map<String, Object?>)['b']
            as Map<String, Object?>;
    final Object? d = (payload! as Map<String, Object?>)['d'];
    final Node node = time('6 nodeFromJson', () => nodeFromJson(d));
    // Parts of nodeFromJson, each alone on the same input.
    final List<String> keys = <String>[];
    final List<Object> leaves = <Object>[];
    void walk(Object? v) {
      if (v is Map<String, Object?>) {
        v.forEach((String k, Object? c) {
          keys.add(k);
          walk(c);
        });
      } else if (v != null) {
        leaves.add(v);
      }
    }

    walk(d);
    time('6a ChildKey for every key', () {
      final List<ChildKey> out = <ChildKey>[];
      for (final String k in keys) {
        out.add(ChildKey(k));
      }
      return out;
    });
    time('6b LeafNode for every leaf', () {
      final List<Node> out = <Node>[];
      for (final Object v in leaves) {
        out.add(LeafNode(v));
      }
      return out;
    });
    final List<NamedNode> top = <NamedNode>[];
    (node as ChildrenNode).forEachChild(keyIndex, (ChildKey k, Node c) {
      top.add(NamedNode(k, c));
      return false;
    });
    time('6c sort + build the 100k child map', () {
      return buildChildSet<ChildKey, Node>(
        top,
        nameOnlyComparator,
        keyOf: (NamedNode n) => n.name,
        valueOf: (NamedNode n) => n.node,
        keyCompare: nameComparator,
      );
    });
    if (round == 0) {
      stdout.writeln('${keys.length} keys, ${leaves.length} leaves');
    }
    time('7 node.hash', () => node.hash);
    time('8 withIndex(priority)', () => node.withIndex(priorityIndex));
    final Object? value = time('9 node.value', () => node.value);
    if (value is! Map || message is Ignored) {
      throw StateError('wrong result: $message');
    }
    time('whole FrameAssembler.add loop (1-4)', () {
      final FrameAssembler a = FrameAssembler(
        maxMessageBytes: 1 << 30,
        maxDepth: 32,
      );
      a.add('${frames.length}');
      Object? out;
      for (final String f in frames) {
        out = a.add(f);
      }
      return out;
    });
  }
  for (final MapEntry<String, List<double>> e in t.entries) {
    final List<double> v = e.value.sublist(2)..sort();
    stdout.writeln(
      '${e.key.padRight(42)} median ${v[v.length ~/ 2].toStringAsFixed(1).padLeft(7)} ms'
      '  min ${v.first.toStringAsFixed(1)}  max ${v.last.toStringAsFixed(1)}'
      '  rss after ${rss[e.key]!.toStringAsFixed(0)} MB',
    );
  }
}
