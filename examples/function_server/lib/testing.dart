/// For the tests of a handler: a request without a server.
library;

import 'dart:async';
import 'dart:typed_data' show Uint8List;

import 'src/exchange.dart';

export 'function_server.dart' show Body, Exchange, Header;

/// An [Exchange] whose head is given, whose body comes when the test says so, and whose time is the test's.
final class FakeExchange implements Exchange {
  /// A request. [headers] have lower-case names. [query] is taken as sent, without its `?`. The body is [body],
  /// whole, unless that is null: then [finishBody] ends what [read] waits for.
  FakeExchange({
    this.method = 'POST',
    this.path = '/',
    this.rawQuery = '',
    Map<String, List<String>> headers = const <String, List<String>>{},
    this.remoteAddress = '127.0.0.1',
    this.bodyCap = 8192,
    this.left = const Duration(seconds: 10),
    List<int>? body = const <int>[],
    int? contentLength,
  }) : _headers = headers,
       contentLength = contentLength ?? body?.length ?? -1 {
    if (declaresTooMuch) {
      finishBody(const Body.refused(413));
    } else if (body != null) {
      finishBody(
        body.length > bodyCap
            ? const Body.refused(413)
            : Body.whole(Uint8List.fromList(body)),
      );
    }
  }

  final Map<String, List<String>> _headers;

  /// The most bytes of a body.
  final int bodyCap;
  final Completer<Body> _body = Completer<Body>();

  /// What callbacks threw.
  final List<Object> failed = <Object>[];
  late final Callbacks _onOver = Callbacks(failed.add);
  late final Callbacks _onBodyOver = Callbacks(failed.add);
  bool _read = false;

  @override
  final String method;
  @override
  final String path;
  @override
  final String rawQuery;
  @override
  final String? remoteAddress;
  @override
  final int contentLength;

  /// Set it to what the handler is to see.
  @override
  Duration left;
  @override
  bool draining = false;
  @override
  bool over = false;

  @override
  Map<String, List<String>>? get query {
    try {
      return Uri(query: rawQuery).queryParametersAll;
    } on Object {
      return null;
    }
  }

  @override
  Header header(String name) => Header(_headers[name] ?? const <String>[]);

  @override
  bool get declaresTooMuch => contentLength > bodyCap;

  /// Ends the body, as [body].
  void finishBody(Body body) {
    if (!_body.isCompleted) {
      _body.complete(body);
      _onBodyOver.run();
    }
  }

  /// Answers in the handler's place, as the watchdog does: the request is [over].
  void end() {
    over = true;
    left = Duration.zero;
    _onOver.run();
    finishBody(const Body.refused(504));
  }

  @override
  void Function() whenOver(void Function() call) => _onOver.add(call);

  @override
  void Function() whenBodyOver(void Function() call) => _onBodyOver.add(call);

  @override
  Future<Body> read() async {
    if (_read) {
      throw StateError('read was called twice');
    }
    _read = true;
    final Body body = await _body.future;
    return over ? const Body.refused(504) : body;
  }
}
