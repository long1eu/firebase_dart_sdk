// Where the time of one 100k-record get() goes: one run prints stage tables, each stage with
// median/min/max over the kept rounds (default 7, after 2 warm-up rounds that are dropped).
//
//   dart compile exe bin/stages_100k.dart -o ../build/stages_100k
//   ../build/stages_100k ../build/dataset_flat_100k_100000.json [rounds]
//
// A replay server runs in a helper isolate of the same process: plain dart:io WebSocket, it sends
// the hello, answers a `g` request with the dataset as the answer (split by the library's own
// FrameSplitter, 16384 code units per frame, UTF-8 encoded once and cached per request number),
// answers any other numbered request `ok`, and on the text `go` sends the answer of request 1.
// It never pushes data for a listen (the emulator would).
//
// Sections:
//   A  client CPU on the answer, offline, in the order the client runs it: per-frame byte count,
//      join, depth scan, jsonDecode, decodeServerMessage, isValidServerData (get answer check),
//      nodeFromJson, then a bare SyncTree as Repo._onGetResult drives it, withIndex.
//   B  the socket alone against the replay server, from `go` sent: plain dart:io WebSocket and
//      the library's channel (byte-metered socket), frames discarded; then the library's channel
//      plus FrameAssembler (A1-A5 run per frame as they arrive).
//   C  the real client (Repo, PersistentConnection, RealtimeConnection, library channel) against
//      the replay server, one fresh connection per round, with timestamps at the seams: a wrapped
//      WsConnector (channel open, each frame, the get request sent) and a wrapped ServerActions
//      (the get payload handed up to Repo). The sum of the stages is the end-to-end time.
//   D  as C on one warm connection (repeat gets).
//   E  the same API get() with an in-process ServerActions that answers at once with the decoded
//      payload: the Repo and API part alone.
//
// GC: AOT has no VM service, so GC is read from a VM timeline of the same run. A third argument
// writes every stage window (timeline clock) to a file, and bin/gc_by_stage.dart sums the GC
// pauses inside each stage (commands in its header). The server isolate is in the same isolate
// group, so a scavenge it triggers pauses the client too and is counted. Another view: rerun
// with a larger new space (flags separated by commas) and compare the medians:
//   DART_VM_OPTIONS=--new_gen_semi_max_size=512 ../build/stages_100k <dataset>
import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:firebase_database_dart/src/api/firebase_database.dart';
import 'package:firebase_database_dart/src/core/callback_event_registration.dart';
import 'package:firebase_database_dart/src/core/connection/listen_hash_provider.dart';
import 'package:firebase_database_dart/src/core/connection/listen_spec.dart';
import 'package:firebase_database_dart/src/core/connection/server_actions.dart';
import 'package:firebase_database_dart/src/core/listen_provider.dart';
import 'package:firebase_database_dart/src/core/path.dart';
import 'package:firebase_database_dart/src/core/repo.dart';
import 'package:firebase_database_dart/src/core/repo_info.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/snap/node_from_json.dart';
import 'package:firebase_database_dart/src/core/sync_tree.dart';
import 'package:firebase_database_dart/src/core/tag.dart';
import 'package:firebase_database_dart/src/core/view/event.dart';
import 'package:firebase_database_dart/src/core/view/query_spec.dart';
import 'package:firebase_database_dart/src/realtime/connection_timings.dart';
import 'package:firebase_database_dart/src/realtime/framing.dart';
import 'package:firebase_database_dart/src/realtime/server_actions_factories.dart';
import 'package:firebase_database_dart/src/realtime/server_message.dart';
import 'package:firebase_database_dart/src/realtime/transport/ws_channel.dart';
import 'package:firebase_database_dart/src/realtime/transport/ws_channel_io.dart';

const String _path = 'bench/flat_100k';
const int _warmup = 2;
final Stopwatch _clock = Stopwatch()..start();
double _now() => _clock.elapsedMicroseconds / 1000;
final int _maxBytes = const ConnectionTimings().maxMessageBytes;

/// The timeline clock (trace `ts`, microseconds) at harness time zero.
late final int _timelineZero;
int _timelineMicros(double ms) => _timelineZero + (ms * 1000).round();

/// Every measured stage as [name, start, end] in timeline microseconds, for gc_by_stage.dart.
final List<List<Object>> _windows = <List<Object>>[];

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: stages_100k <dataset.json> [rounds] [windows.json]');
    exit(64);
  }
  _timelineZero = Timeline.now - _clock.elapsedMicroseconds;
  Timeline.instantSync(
    'stages_100k main',
  ); // marks this thread for gc_by_stage.dart
  final int rounds = args.length > 1 ? int.parse(args[1]) : 7;
  stdout.writeln(_header());
  final String data = File(args[0]).readAsStringSync();
  final List<String> frames = const FrameSplitter(
    maxFrameUnits: 16384,
  ).framesFor('{"t":"d","d":{"r":1,"b":{"s":"ok","d":$data}}}');
  stdout.writeln(
    'answer ${data.length} chars of data, ${frames.length} frames '
    '(count frame included); $rounds rounds kept after $_warmup warm-up',
  );
  final _Server server = await _Server.start(args[0]);
  _offline(frames, rounds).print('A  client CPU on the answer, offline');
  (await _socket(
    server.port,
    frames.length,
    rounds,
  )).print('B  socket receive against the replay server (from "go" sent)');
  (await _fullStack(
    server,
    frames.length,
    rounds,
    fresh: true,
  )).print('C  real client, fresh connection per get');
  (await _fullStack(
    server,
    frames.length,
    rounds,
    fresh: false,
  )).print('D  real client, warm connection');
  (await _instantServer(
    data,
    rounds,
  )).print('E  API get() with an in-process server answering at once');
  stdout.writeln(
    'requests the replay server saw (one fresh get): ${server.firstSeen}',
  );
  if (args.length > 2) {
    File(args[2]).writeAsStringSync(
      jsonEncode(<String, Object>{'warmup': _warmup, 'windows': _windows}),
    );
  }
  // A normal end (no exit()) lets the VM finish writing a timeline file.
  await server.stop();
}

/// Stage times by name, in insertion order, plus lines that are not part of the sum.
final class _Table {
  final Map<String, List<double>> stages = <String, List<double>>{};
  final Map<String, List<double>> extra = <String, List<double>>{};

  /// Records [ms] for [name]; [start] (ms on the harness clock) places the stage for the GC
  /// report.
  void add(
    String name,
    double ms, {
    required double start,
    bool summed = true,
  }) {
    ((summed ? stages : extra)[name] ??= <double>[]).add(ms);
    _windows.add(<Object>[
      name,
      _timelineMicros(start),
      _timelineMicros(start + ms),
    ]);
  }

  T time<T>(String name, T Function() f, {bool summed = true}) {
    final double t0 = _now();
    final T r = f();
    add(name, _now() - t0, start: t0, summed: summed);
    return r;
  }

  void print(String title) {
    stdout.writeln('\n$title');
    String row(String name, List<double> all) {
      final List<double> v = all.sublist(_warmup)..sort();
      final String med = v[v.length ~/ 2].toStringAsFixed(1).padLeft(7);
      return '  ${name.padRight(58)} median $med  min '
          '${v.first.toStringAsFixed(1).padLeft(6)}  max ${v.last.toStringAsFixed(1).padLeft(6)}';
    }

    double sum = 0;
    for (final MapEntry<String, List<double>> e in stages.entries) {
      stdout.writeln(row(e.key, e.value));
      final List<double> v = e.value.sublist(_warmup)..sort();
      sum += v[v.length ~/ 2];
    }
    if (stages.isNotEmpty) {
      stdout.writeln(
        '  ${'sum of the stage medians'.padRight(58)} = ${sum.toStringAsFixed(1).padLeft(7)}',
      );
    }
    for (final MapEntry<String, List<double>> e in extra.entries) {
      stdout.writeln(row(e.key, e.value));
    }
  }
}

// ------------------------------------------------------------------------------------------------
// A: offline

_Table _offline(List<String> frames, int rounds) {
  final _Table t = _Table();
  final List<String> pieces = frames.sublist(1);
  for (int round = 0; round < _warmup + rounds; round++) {
    t.time('A1 utf8Length of each frame (assembler byte count)', () {
      int n = 0;
      for (final String f in pieces) {
        n += utf8Length(f);
      }
      return n;
    });
    final String joined = t.time('A2 join', () => pieces.join());
    t.time('A3 checkJsonDepth', () => checkJsonDepth(joined, 32));
    final Map<String, Object?> decoded = t.time(
      'A4 jsonDecode',
      () => jsonDecode(joined) as Map<String, Object?>,
    );
    final ServerMessage message = t.time(
      'A5 decodeServerMessage',
      () => decodeServerMessage(decoded['d']),
    );
    if (message is! Response) {
      throw StateError('the answer did not decode as a response: $message');
    }
    final Object? payload = message.data;
    t.time('A6 isValidServerData (get answer check)', () {
      if (!isValidServerData(payload)) {
        throw StateError('the dataset is not valid server data');
      }
    });
    final Node node = t.time('A7 nodeFromJson', () => nodeFromJson(payload));
    _syncTreeStages(t, node);
    t.time(
      'A13 node.value (snap.value, after get)',
      () => node.value,
      summed: false,
    );
  }
  return t;
}

/// The sync tree calls of Repo._onGetResult on a bare tree, then the same answer as a listen
/// answer with one value listener (the event raising part).
void _syncTreeStages(_Table t, Node node) {
  final QuerySpec query = QuerySpec.defaultAt(Path(_path));
  final SyncTree tree = SyncTree(listenProvider: _NoListen());
  t.time('A8 setQueryActive + keepSynced(true)', () {
    tree
      ..setQueryActive(query)
      ..keepSynced(query, keep: true, skipDedup: true);
  });
  t.time(
    'A9 applyServerOverwrite (get answer)',
    () => tree.applyServerOverwrite(query.path, node),
  );
  t.time('A10 keepSynced(false)', () {
    tree.keepSynced(query, keep: false, skipDedup: true);
  });
  t.time('A11 withIndex(query index)', () => node.withIndex(query.index));
  final SyncTree listening = SyncTree(listenProvider: _NoListen());
  int events = 0;
  listening.addEventRegistration(
    CallbackEventRegistration(
      query,
      <EventType>{EventType.value},
      onEvent: (_) => events++,
      onCancel: (_) {},
    ),
  );
  t.time('A12 applyServerOverwrite with one value listener', () {
    final List<Event> raised = listening.applyServerOverwrite(query.path, node);
    if (raised.isEmpty) {
      throw StateError('no event raised for the value listener');
    }
    return raised;
  }, summed: false);
}

final class _NoListen implements ListenProvider {
  @override
  List<Event> startListening(
    QuerySpec query,
    Tag? tag,
    ListenHashProvider hash,
    ListenCompletion onComplete,
  ) => const <Event>[];

  @override
  void stopListening(QuerySpec query, Tag? tag) {}
}

// ------------------------------------------------------------------------------------------------
// B: socket

Future<_Table> _socket(int port, int expected, int rounds) async {
  final _Table t = _Table();
  final Uri url = Uri.parse('ws://127.0.0.1:$port/');
  for (int round = 0; round < _warmup + rounds; round++) {
    final WebSocket plain = await WebSocket.connect(
      '$url',
      compression: CompressionOptions.compressionOff,
    );
    final List<double> p = await _blast(
      plain.map<WsEvent>(
        (Object? e) => e is String ? WsText(e) : WsBinary(_empty),
      ),
      plain.add,
      expected,
      null,
    );
    await plain.close();
    t
      ..add(
        'B1 dart:io WebSocket: go -> first frame',
        p[1] - p[0],
        start: p[0],
        summed: false,
      )
      ..add(
        'B2 dart:io WebSocket: first -> last frame',
        p[2] - p[1],
        start: p[1],
        summed: false,
      );
    for (final bool assemble in <bool>[false, true]) {
      final WsChannel ch = await ioWsConnector(maxMessageBytes: _maxBytes)(url);
      final FrameAssembler? assembler = assemble
          ? FrameAssembler(maxMessageBytes: _maxBytes, maxDepth: 32)
          : null;
      final List<double> v = await _blast(
        ch.events,
        ch.sendText,
        expected,
        assembler,
      );
      await ch.close();
      final String what = assemble
          ? 'library channel + assembler'
          : 'library channel';
      t.add(
        'B${assemble ? 5 : 3} $what: go -> first frame',
        v[1] - v[0],
        start: v[0],
        summed: false,
      );
      t.add(
        'B${assemble ? 6 : 4} $what: first -> last frame${assemble ? ' decoded' : ''}',
        v[2] - v[1],
        start: v[1],
        summed: false,
      );
    }
  }
  return t;
}

final Uint8List _empty = Uint8List(0);

/// Waits for the hello, sends `go`, takes [expected] frames; returns the times of `go`, of the
/// first frame and of the last frame (with [assembler], of the decoded message).
Future<List<double>> _blast(
  Stream<WsEvent> events,
  void Function(String) send,
  int expected,
  FrameAssembler? assembler,
) async {
  final Completer<List<double>> done = Completer<List<double>>();
  double t0 = 0, first = 0;
  int n = -1;
  // Never cancelled: the stream runs on to its end so that close() completes normally.
  events.listen((WsEvent e) {
    if (e is! WsText || n >= expected) {
      return;
    }
    if (n < 0) {
      n = 0;
      t0 = _now();
      send('go');
      return;
    }
    if (n == 0) {
      first = _now();
    }
    n++;
    final Map<String, Object?>? m = assembler?.add(e.data);
    if (n == expected) {
      if (assembler != null && m == null) {
        done.completeError(StateError('the assembler gave no message'));
      } else {
        done.complete(<double>[t0, first, _now()]);
      }
    }
  });
  return done.future;
}

// ------------------------------------------------------------------------------------------------
// C, D: the real client

/// Timestamps at the seams of one get.
final class _Probe {
  _Probe(this.expected);

  final int expected;
  double channel = 0, hello = 0, sent = 0, first = 0, last = 0, payload = 0;
  int answerFrames = 0;
  bool waitingHello = true;

  void reset() {
    sent = first = last = payload = 0;
    answerFrames = 0;
  }

  void onFrame() {
    final double t = _now();
    if (waitingHello) {
      waitingHello = false;
      hello = t;
    } else if (sent > 0 && answerFrames < expected) {
      if (answerFrames == 0) {
        first = t;
      }
      answerFrames++;
      last = t;
    }
  }
}

final class _TimedChannel implements WsChannel {
  _TimedChannel(this._inner, this._probe)
    : events = _inner.events.map((WsEvent e) {
        if (e is WsText) {
          _probe.onFrame();
        }
        return e;
      });

  final WsChannel _inner;
  final _Probe _probe;

  @override
  final Stream<WsEvent> events;

  @override
  void sendText(String frame) {
    if (frame.contains('"a":"g"')) {
      _probe.sent = _now();
    }
    _inner.sendText(frame);
  }

  @override
  Future<void> close([int code = 1000, String? reason]) =>
      _inner.close(code, reason);

  @override
  void abandon() => _inner.abandon();
}

Future<_Table> _fullStack(
  _Server server,
  int expected,
  int rounds, {
  required bool fresh,
}) async {
  final _Table t = _Table();
  _Probe probe = _Probe(expected);
  final RepoInfo info = RepoInfo(
    host: '127.0.0.1:${server.port}',
    namespace: 'bench',
    secure: false,
    isUsingEmulator: true,
  );
  final WsConnector inner = ioWsConnector(maxMessageBytes: _maxBytes);
  ServerActionsFactory factory() {
    final _Probe p = probe;
    final ServerActionsFactory real = persistentConnectionFactory(
      info,
      authProvider: null,
      appCheckProvider: null,
      connector:
          (
            Uri url, {
            Map<String, String> headers = const <String, String>{},
            Future<void>? abort,
          }) async {
            final WsChannel ch = await inner(
              url,
              headers: headers,
              abort: abort,
            );
            p.channel = _now();
            return _TimedChannel(ch, p);
          },
    );
    return (ServerActionsDelegate d, DatabaseLogger? l) =>
        _TimedActions(real(d, l), onPayload: () => p.payload = _now());
  }

  FirebaseDatabase? warm;
  if (!fresh) {
    warm = _open(factory());
    await warm.ref(_path).get();
  }
  for (int round = 0; round < _warmup + rounds; round++) {
    if (fresh) {
      probe = _Probe(expected);
    }
    probe.reset();
    final double t0 = _now();
    final FirebaseDatabase db = warm ?? _open(factory());
    final DataSnapshot snap = await db.ref(_path).get();
    final double done = _now();
    _recordSeams(t, probe, t0, done, fresh: fresh);
    final String s = fresh ? 'C' : 'D';
    t.time('${s}  snap.value', () => snap.value, summed: false);
    if (probe.answerFrames != expected) {
      throw StateError(
        'saw ${probe.answerFrames} answer frames, expected $expected',
      );
    }
    if (fresh) {
      await _dispose(db);
      await server.noteFirst();
    }
  }
  if (warm != null) {
    await _dispose(warm);
  }
  return t;
}

/// Adds the stages of one get of section C (fresh) or D (warm) from the seam times of [p].
void _recordSeams(
  _Table t,
  _Probe p,
  double t0,
  double done, {
  required bool fresh,
}) {
  if (fresh) {
    t.add(
      'C1 open -> channel open (tokens, timer, TCP, upgrade)',
      p.channel - t0,
      start: t0,
    );
    t.add('C2 channel open -> hello', p.hello - p.channel, start: p.channel);
    t.add('C3 hello -> get request sent', p.sent - p.hello, start: p.hello);
  }
  final String s = fresh ? 'C' : 'D';
  if (!fresh) {
    t.add('${s}3 get() called -> get request sent', p.sent - t0, start: t0);
  }
  t.add(
    '${s}4 request sent -> first answer frame (replay server)',
    p.first - p.sent,
    start: p.sent,
  );
  t.add(
    '${s}5 first -> last answer frame (socket, A1 per frame)',
    p.last - p.first,
    start: p.first,
  );
  t.add(
    '${s}6 last frame -> payload at ServerActions (A2-A6)',
    p.payload - p.last,
    start: p.last,
  );
  t.add(
    '${s}7 payload -> DataSnapshot returned (Repo, A7-A11)',
    done - p.payload,
    start: p.payload,
  );
  t.add(
    '${s}  end to end: get() (or open) -> DataSnapshot',
    done - t0,
    start: t0,
    summed: false,
  );
}

int _appN = 0;

FirebaseDatabase _open(ServerActionsFactory factory) =>
    // ignore: invalid_use_of_internal_member
    firebaseDatabaseWithConnection(
      FirebaseApp.withOptions(
        const FirebaseOptions(
          apiKey: 'demo-key',
          appId: '1:1234567890:dart:bench',
          projectId: 'bench',
          databaseURL: 'https://bench.firebaseio.com',
        ),
        name: 'stages${_appN++}',
      ),
      connectionFactory: factory,
    );

Future<void> _dispose(FirebaseDatabase db) async {
  await db.close();
  await db.app.delete();
}

// ------------------------------------------------------------------------------------------------
// E: Repo and API alone

Future<_Table> _instantServer(String data, int rounds) async {
  final _Table t = _Table();
  for (int round = 0; round < _warmup + rounds; round++) {
    final Object? payload = jsonDecode(data);
    final FirebaseDatabase db = _open(
      (ServerActionsDelegate d, DatabaseLogger? l) =>
          _TimedActions(_Idle(), answer: (_) => Future<Object?>.value(payload)),
    );
    final double t0 = _now();
    final DataSnapshot snap = await db.ref(_path).get();
    t.add(
      'E1 get() -> DataSnapshot (nodeFromJson, sync tree, API)',
      _now() - t0,
      start: t0,
    );
    if (!snap.exists) {
      throw StateError('the instant server answer gave no data');
    }
    await _dispose(db);
  }
  return t;
}

/// Forwards every call to [_inner]; `get` is timed, or answered by [answer] when given.
final class _TimedActions implements ServerActions {
  _TimedActions(this._inner, {this.onPayload, this.answer});

  final ServerActions _inner;
  final void Function()? onPayload;
  final Future<Object?> Function(ListenSpec spec)? answer;

  @override
  Future<Object?> get(ListenSpec spec) {
    final Future<Object?> Function(ListenSpec)? a = answer;
    if (a != null) {
      return a(spec);
    }
    return _inner.get(spec).then((Object? v) {
      onPayload?.call();
      return v;
    });
  }

  @override
  void initialize() => _inner.initialize();

  @override
  Future<void> shutdown() => _inner.shutdown();

  @override
  void listen(
    ListenSpec spec, {
    required ListenHashProvider hashProvider,
    int? tag,
    required RequestResultCallback onComplete,
  }) => _inner.listen(
    spec,
    hashProvider: hashProvider,
    tag: tag,
    onComplete: onComplete,
  );

  @override
  void unlisten(ListenSpec spec, {int? tag}) => _inner.unlisten(spec, tag: tag);

  @override
  void put(
    String path,
    Object? data, {
    String? hash,
    RequestResultCallback? onComplete,
  }) => _inner.put(path, data, hash: hash, onComplete: onComplete);

  @override
  void merge(
    String path,
    Map<String, Object?> data, {
    String? hash,
    RequestResultCallback? onComplete,
  }) => _inner.merge(path, data, hash: hash, onComplete: onComplete);

  @override
  void onDisconnectPut(
    String path,
    Object? data, {
    RequestResultCallback? onComplete,
  }) => _inner.onDisconnectPut(path, data, onComplete: onComplete);

  @override
  void onDisconnectMerge(
    String path,
    Map<String, Object?> data, {
    RequestResultCallback? onComplete,
  }) => _inner.onDisconnectMerge(path, data, onComplete: onComplete);

  @override
  void onDisconnectCancel(String path, {RequestResultCallback? onComplete}) =>
      _inner.onDisconnectCancel(path, onComplete: onComplete);

  @override
  void purgeOutstandingWrites() => _inner.purgeOutstandingWrites();

  @override
  void interrupt(String reason) => _inner.interrupt(reason);

  @override
  void resume(String reason) => _inner.resume(reason);

  @override
  bool isInterrupted(String reason) => _inner.isInterrupted(reason);
}

/// A server that never connects and answers nothing (section E answers `get` itself).
final class _Idle implements ServerActions {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;

  @override
  Future<void> shutdown() async {}

  @override
  bool isInterrupted(String reason) => false;
}

// ------------------------------------------------------------------------------------------------
// The replay server (helper isolate)

final class _Server {
  _Server._(this.port, this._control, this._replies, this._isolate);

  final int port;
  final SendPort _control;
  final StreamIterator<Object?> _replies;
  final Isolate _isolate;
  String firstSeen = '(none)';
  bool _noted = false;

  static Future<_Server> start(String dataPath) async {
    final ReceivePort replies = ReceivePort();
    final Isolate isolate = await Isolate.spawn(_serverMain, <Object>[
      replies.sendPort,
      dataPath,
    ]);
    final StreamIterator<Object?> it = StreamIterator<Object?>(replies);
    await it.moveNext();
    final List<Object?> hello = it.current! as List<Object?>;
    return _Server._(hello[0]! as int, hello[1]! as SendPort, it, isolate);
  }

  /// Records the requests of the first fresh connection (asked once).
  Future<void> noteFirst() async {
    if (_noted) {
      return;
    }
    _noted = true;
    _control.send('seen');
    await _replies.moveNext();
    firstSeen = '${_replies.current}';
  }

  Future<void> stop() async {
    _control.send('stop');
    _isolate.kill();
    await _replies.cancel();
  }
}

Future<void> _serverMain(List<Object> args) async {
  final SendPort out = args[0] as SendPort;
  final String data = File(args[1] as String).readAsStringSync();
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final ReceivePort control = ReceivePort();
  final List<String> seen = <String>[];
  control.listen((Object? m) {
    if (m == 'seen') {
      out.send(List<String>.of(seen));
    } else if (m == 'stop') {
      unawaited(server.close(force: true));
      control.close();
    }
  });
  out.send(<Object>[server.port, control.sendPort]);
  final Map<int, List<Uint8List>> answers = <int, List<Uint8List>>{};
  List<Uint8List> answer(int r) => answers.putIfAbsent(
    r,
    () => <Uint8List>[
      for (final String f in const FrameSplitter(
        maxFrameUnits: 16384,
      ).framesFor('{"t":"d","d":{"r":$r,"b":{"s":"ok","d":$data}}}'))
        utf8.encode(f),
    ],
  );
  answer(1);
  const String hello =
      '{"t":"c","d":{"t":"h","d":{"ts":1700000000000,"v":"5","h":"127.0.0.1","s":"replay"}}}';
  server.listen((HttpRequest request) async {
    final WebSocket ws = await WebSocketTransformer.upgrade(
      request,
      compression: CompressionOptions.compressionOff,
    );
    ws.add(hello);
    ws.listen((Object? m) {
      if (m is! String) {
        return;
      }
      if (m == 'go') {
        answer(1).forEach(ws.addUtf8Text);
        return;
      }
      final Object? message = m.startsWith('{') ? jsonDecode(m) : null;
      if (message is! Map<String, Object?> || message['t'] != 'd') {
        return; // keep-alive `0`, ping
      }
      final Object? d = message['d'];
      if (d is! Map<String, Object?>) {
        return;
      }
      final Object? r = d['r'];
      seen.add('${d['a']}');
      if (r is! int) {
        return;
      }
      if (d['a'] == 'g') {
        answer(r).forEach(ws.addUtf8Text);
      } else {
        ws.add('{"t":"d","d":{"r":$r,"b":{"s":"ok","d":""}}}');
      }
    }, onError: (Object _) {});
  });
}

/// One line that says what was measured: the commit of the tree this program was built in (a
/// build-time define, see the README; "unknown" without it), the day, the SDK and the power state.
String _header() {
  const String commit = String.fromEnvironment(
    'BENCH_COMMIT',
    defaultValue: 'unknown',
  );
  String power = 'unknown';
  if (Platform.isMacOS) {
    try {
      final String out =
          Process.runSync('pmset', <String>['-g', 'batt']).stdout as String;
      power = out.split('\n').first.trim();
    } on Object {
      // Stays unknown.
    }
  }
  final String day = DateTime.now().toIso8601String().substring(0, 10);
  final String sdk = Platform.version.split(' ').first;
  return 'stages_100k: commit $commit, $day, Dart $sdk, power: $power';
}
