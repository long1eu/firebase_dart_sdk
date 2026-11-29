// Samples the resident set size of a driver process with `ps` every 100 ms, in an isolate of its
// own, so the blocking `ps` calls do not stall the counting proxy, which runs on the orchestrator's
// main isolate.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

/// A running `ps` sampler for one process; [stop] returns the largest sample.
class RssSampler {
  RssSampler._(this._isolate, this._replies, this._commands);

  final Isolate _isolate;
  final StreamIterator<Object?> _replies;
  final SendPort _commands;

  /// Starts sampling process [pid].
  static Future<RssSampler> start(int pid) async {
    final ReceivePort port = ReceivePort();
    final Isolate iso =
        await Isolate.spawn(_sample, <Object>[port.sendPort, pid]);
    final StreamIterator<Object?> replies = StreamIterator<Object?>(port);
    await replies.moveNext();
    return RssSampler._(iso, replies, replies.current! as SendPort);
  }

  /// Stops sampling; the largest RSS seen, in KiB (0 when no sample was taken).
  Future<double> stop() async {
    _commands.send(null);
    await _replies.moveNext();
    final double kb = _replies.current! as double;
    await _replies.cancel();
    _isolate.kill();
    return kb;
  }
}

void _sample(List<Object> args) {
  final SendPort out = args[0] as SendPort;
  final int pid = args[1] as int;
  final ReceivePort commands = ReceivePort();
  out.send(commands.sendPort);
  double peak = 0;
  final Timer t = Timer.periodic(const Duration(milliseconds: 100), (_) {
    final ProcessResult r =
        Process.runSync('ps', <String>['-o', 'rss=', '-p', '$pid']);
    final double kb = double.tryParse('${r.stdout}'.trim()) ?? 0;
    if (kb > peak) peak = kb;
  });
  commands.first.then((_) {
    t.cancel();
    commands.close();
    out.send(peak);
  });
}
