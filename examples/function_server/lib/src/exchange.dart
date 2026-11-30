import 'dart:typed_data' show Uint8List;

/// A body, or the status that refuses it.
final class Body {
  /// All of it.
  const Body.whole(Uint8List this._bytes) : refusal = null;

  /// None of it.
  const Body.refused(int this.refusal) : _bytes = null;

  /// Null when [bytes] are the whole body. 413 when it is too large, 408 when it was not here in
  /// time, 400 when it broke off, 504 when the request has its answer already.
  final int? refusal;

  final Uint8List? _bytes;

  /// The whole body. Throws when there is a [refusal].
  Uint8List get bytes =>
      _bytes ?? (throw StateError('a refused body has no bytes'));
}

/// A header of a request. `dart:io` keeps only the last one sent of `content-type`, `date`, `expires`, `host` and
/// `if-modified-since`: these are never [isRepeated].
final class Header {
  /// With these [values], as sent, in order.
  Header(List<String> values) : values = List<String>.unmodifiable(values);

  /// Every value, as sent, in order.
  final List<String> values;

  /// Whether it was sent, once or more often.
  bool get isPresent => values.isNotEmpty;

  /// Whether it was sent more than once: not the same as absent, and no value can be taken from it.
  bool get isRepeated => values.length > 1;

  /// The value if it was sent exactly once. Null says neither that it is absent nor that it is repeated:
  /// ask [isPresent] first where the two differ.
  String? get single => values.length == 1 ? values.single : null;
}

/// One request. For the tests of a handler: `FakeExchange` of `package:function_server/testing.dart`.
abstract interface class Exchange {
  /// The method, as sent.
  String get method;

  /// The path, normalized by `dart:io`, or '' when the request line had a whole address.
  String get path;

  /// What was sent after the `?`, normalized by `dart:io`: `%ff` is `%FF`, a `%` that is none is `%25`. Not the
  /// bytes of the request line.
  String get rawQuery;

  /// The parameters after the `?`, or null when they cannot be decoded.
  Map<String, List<String>>? get query;

  /// The header [name], a lower-case one: absent, sent once, or repeated.
  Header header(String name);

  /// The address of the connection: behind a proxy, as on Cloud Run, the proxy's. Null once it is gone.
  String? get remoteAddress;

  /// The length the head declares, or -1.
  int get contentLength;

  /// Whether the head declares more than the server reads.
  bool get declaresTooMuch;

  /// How long the handler has until the watchdog, or the end of the process, answers in its place. What
  /// has an effect must fit in it, with its own time limit and room to answer after it, or not be started.
  Duration get left;

  /// Whether the process ends. What has an effect and can be repeated elsewhere is not to be started.
  bool get draining;

  /// Whether nothing may be started for this request any more: it has its answer. A client that left
  /// does not make it so: what was begun for it goes on, to its end or to the watchdog.
  bool get over;

  /// Calls [call] when the request is [over], at once if it is: what still works for it, and for
  /// nobody else, must stop. Not when the client leaves. Every call that was registered is called, in order, also
  /// when one before it throws (which the log tells). The result takes this one back.
  void Function() whenOver(void Function() call);

  /// Calls [call] once, when the body has ended or is listened to no more. Otherwise like [whenOver].
  void Function() whenBodyOver(void Function() call);

  /// The whole body, if it was here in time and is not too large: otherwise a refusal, as always once the
  /// request is [over]. Call it once, at any moment; a second call throws.
  Future<Body> read();
}

/// Callbacks, each of which can be taken back.
final class Callbacks {
  /// [_failed] gets what one of them throws.
  Callbacks(this._failed);

  final void Function(Object error) _failed;
  List<void Function()?> _calls = <void Function()?>[];
  bool _done = false;

  /// Keeps [call], or calls it when [run] was. The result takes it back.
  void Function() add(void Function() call) {
    if (_done) {
      _one(call);
      return () {};
    }
    final List<void Function()?> calls = _calls;
    final int i = calls.length;
    calls.add(call);
    return () => calls[i] = null;
  }

  /// Calls them all, once.
  void run() {
    if (_done) {
      return;
    }
    _done = true;
    final List<void Function()?> calls = _calls;
    _calls = <void Function()?>[];
    for (int i = 0; i < calls.length; i++) {
      _one(calls[i]); // a removal during the run counts
    }
  }

  void _one(void Function()? call) {
    try {
      call?.call();
    } on Object catch (e) {
      _failed(e);
    }
  }
}
