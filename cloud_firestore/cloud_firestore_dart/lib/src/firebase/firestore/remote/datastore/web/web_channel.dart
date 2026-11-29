// A client for the WebChannel protocol (version 8), the HTTP based transport
// the Firestore backend and emulator offer for the bidirectional Listen and
// Write RPCs. Browsers cannot use gRPC, and gRPC-Web has no bidirectional
// streams.
//
// The JS SDK uses the closure library implementation
// (packages/firestore/src/platform/browser/webchannel_connection.ts). This is
// an independent implementation of the subset Firestore needs:
//
//  * The session starts with a "forward channel" POST to `<rpc>/channel` that
//    also carries the first messages. The request headers (credentials) travel
//    in the form body, so the request needs no CORS preflight. The response
//    names the session: `[[0,["c","<SID>","",8,<server version>,<timeout>]]]`.
//  * Further client messages are POSTed with `SID`, an incrementing `RID` and
//    `ofs`, the index of the first message in the body.
//  * Server messages arrive on the "back channel", a long lived GET with
//    `RID=rpc`. Its body is a sequence of chunks `<length>\n<json>`, where
//    length counts UTF-16 code units and the JSON is a list of
//    `[arrayId, payload]`. A payload is `[message]`, a control message
//    (`["noop"]`, `["stop"]`, `["close"]`) or a `{"__sm__": ...}` envelope
//    with a status. When the GET ends it is issued again with `AID`, the last
//    array id that was received.
//  * `TYPE=terminate` ends the session.
//  * Long polling: with `CI=1` instead of `CI=0` the server ends each back
//    channel response as soon as it wrote data (keep-alives excepted), so that
//    a proxy that buffers responses until they are complete still lets the
//    data through. The client then simply asks again.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/json_decode.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/rpc_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/web_http_client.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/redact_tokens.dart';
import 'package:firebase_app_dart/internal.dart';

/// Splits a WebChannel response body into its JSON chunks.
class WebChannelChunkParser {
  String _buffer = '';

  /// Pieces that arrived after [_buffer] and are not joined to it yet, and
  /// their length. A chunk of megabytes arrives in thousands of pieces:
  /// appending each one to [_buffer] would copy the chunk once per piece.
  final List<String> _pieces = <String>[];
  int _piecesLength = 0;

  /// The length the buffered text must reach before the chunk that is being
  /// received is complete, or 0 when its length is not known yet.
  int _needed = 0;

  /// The longest chunk that is accepted, in UTF-16 code units. The framing
  /// comes from the network: a larger (or negative) length is not buffered
  /// for but reported as a malformed body. Far above what the backend sends:
  /// a chunk holds a few messages, a message holds a document of at most
  /// 16 MiB, which is longer as JSON (escapes, base64 for bytes).
  static const int maxChunkLength = 256 * 1024 * 1024;

  static final RegExp _decimal = RegExp(r'^[0-9]+$');

  /// Adds [text] and returns the chunks that are complete, decoded.
  ///
  /// Throws a [FormatException] if the body is not chunked as expected.
  List<Object?> add(String text) {
    if (_needed > 0 && _buffer.length + _piecesLength + text.length < _needed) {
      _pieces.add(text);
      _piecesLength += text.length;
      return const <Object?>[];
    }
    if (_pieces.isEmpty) {
      _buffer += text;
    } else {
      _buffer =
          (StringBuffer(_buffer)
                ..writeAll(_pieces)
                ..write(text))
              .toString();
      _pieces.clear();
      _piecesLength = 0;
    }
    _needed = 0;
    final List<Object?> chunks = <Object?>[];
    while (true) {
      final int newline = _buffer.indexOf('\n');
      if (newline < 0) {
        if (_buffer.length > 20) {
          throw FormatException('Missing chunk length', _buffer);
        }
        break;
      }
      final String prefix = _buffer.substring(0, newline).trim();
      final int? length = _decimal.hasMatch(prefix)
          ? int.tryParse(prefix)
          : null;
      if (length == null || length > maxChunkLength) {
        throw FormatException('Invalid chunk length', prefix);
      }
      final int end = newline + 1 + length;
      if (_buffer.length < end) {
        _needed = end;
        break;
      }
      chunks.add(decodeBackendJson(_buffer.substring(newline + 1, end)));
      _buffer = _buffer.substring(end);
    }
    return chunks;
  }

  /// Whether there is text that is not a complete chunk yet.
  bool get hasPartialChunk => _piecesLength > 0 || _buffer.trim().isNotEmpty;
}

/// One WebChannel session: a bidirectional stream of JSON messages.
class WebChannelStream {
  /// Creates a session on [_channelUrl] for [_database] that sends [_initHeaders] with the first request and talks
  /// through [_http]. [forceLongPolling] starts in long-polling mode; [autoDetectLongPolling] switches to it when no
  /// streaming data arrives within [longPollingDetectionTimeout]. The timeouts and delays are those of the JS SDK's
  /// WebChannel and can be shortened by tests; [random] seeds the session ids.
  WebChannelStream(
    this._http,
    this._channelUrl,
    this._database,
    this._initHeaders, {
    Random? random,
    bool forceLongPolling = false,
    this.autoDetectLongPolling = false,
    this.longPollingDetectionTimeout = const Duration(seconds: 10),
    this.longPollingTimeoutMs,
    this.releaseTimeout = const Duration(seconds: 3),
    this.forwardRequestTimeout = const Duration(seconds: 20),
    this.deadBackChannelTimeout = const Duration(seconds: 6),
    this.rttEstimate = const Duration(seconds: 3),
    this.retryDelays = const <Duration>[
      Duration(milliseconds: 100),
      Duration(seconds: 1),
    ],
  }) : _random = random ?? Random(),
       _longPolling = forceLongPolling {
    _requestId = _random.nextInt(100000);
  }

  /// Whether to switch to long polling when the first back channel request
  /// stays silent for [longPollingDetectionTimeout]: every first message of
  /// Firestore is answered right away, so silence after a handshake that
  /// worked points at a proxy that holds the response back until it is
  /// complete. A wrong guess only costs efficiency, long polling works on every
  /// connection.
  ///
  /// PORTING NOTE: this is in the spirit of `detectBufferingProxy` of the
  /// closure WebChannel (`experimentalAutoDetectLongPolling` in the JS SDK), not
  /// a port of its detection.
  final bool autoDetectLongPolling;

  /// How long the first back channel request may stay silent, see
  /// [autoDetectLongPolling].
  final Duration longPollingDetectionTimeout;

  /// How long, in milliseconds, the backend may hold a long-polling back
  /// channel request open (`ExperimentalLongPollingOptions.timeoutSeconds`).
  /// Sent as the `TO` parameter of the back channel requests while the
  /// stream long-polls (`CI=1`), as the closure WebChannel does with its
  /// `longPollingTimeout` option. Null leaves it to the backend (30 seconds).
  final int? longPollingTimeoutMs;

  /// How long to wait before a request that failed on the way (not one the
  /// server answered with an error) is sent again, once per element. After
  /// that the stream fails with UNAVAILABLE.
  final List<Duration> retryDelays;

  /// How long the requests that end a session may take, see [released].
  final Duration releaseTimeout;

  /// How long a request that carries messages to the server (and the
  /// handshake) may take. The server answers them at once; one that stays
  /// silent was swallowed by the network, and is aborted and handled like a
  /// request that failed (sent again, see [retryDelays]). Without this a
  /// connection that drops data without closing would block everything behind
  /// the request for ever, while the back channel keeps the session looking
  /// alive. The closure WebChannel uses the same 20 seconds.
  final Duration forwardRequestTimeout;

  /// How long the back channel may stay silent after the answer to a forward
  /// request said that the server sent arrays the client does not have,
  /// before the back channel request is given up and made again (port of the
  /// dead back channel timer of the closure WebChannel: `handlePostResponse_`
  /// and `onBackChannelDead_` in webchannelbase.js; 6 seconds in closure-net,
  /// twice its RTT estimate of 3 seconds in closure-library).
  final Duration deadBackChannelTimeout;

  /// The round trip time the closure WebChannel assumes (`RTT_ESTIMATE`): a
  /// back channel request sent less than this before a forward request may
  /// not have reached the server when it answered that request.
  final Duration rttEstimate;

  /// Whether the back channel is requested in long polling mode.
  bool get isLongPolling => _longPolling;
  bool _longPolling;
  bool _receivedBackChannelData = false;
  Timer? _detectionTimer;

  final WebHttpClient _http;

  /// `<base>/google.firestore.v1.Firestore/<Rpc>/channel`.
  final String _channelUrl;

  /// `projects/<p>/databases/<d>`: sent with every request, the backend routes
  /// on it.
  final String _database;

  /// Sent once, with the handshake.
  final Map<String, String> _initHeaders;
  final Random _random;

  static const String _protocolVersion = '8';
  static const String _clientVersion = '22';

  /// How many back channel requests in a row may end without any data before
  /// the session is given up.
  static const int _maxEmptyBackChannelRequests = 3;

  /// The longest error body of a back channel request that is read.
  /// Above this many bytes not yet received the back channel is assumed to be
  /// busy delivering them, not dead
  /// (`OUTSTANDING_DATA_BACKCHANNEL_RETRY_CUTOFF` of the closure WebChannel).
  static const int _outstandingBytesRetryCutoff = 37500;

  static const int _maxErrorBodyLength = 1024 * 1024;

  final StreamController<Map<String, Object?>> _messages =
      StreamController<Map<String, Object?>>();
  final Completer<Map<String, String>> _handshakeHeaders =
      Completer<Map<String, String>>();

  final List<String> _outgoing = <String>[];
  int _sentCount = 0;
  bool _sending = false;
  bool _opened = false;
  bool _closed = false;

  late int _requestId;
  String? _sessionId;
  String? _httpSessionId;
  int _lastArrayId = 0;
  Duration _backChannelTimeout = const Duration(seconds: 45);

  /// The longest back channel timeout the server may ask for: an hour, far
  /// above the 30 s it sends.
  static const int _maxBackChannelTimeoutHintMs = 60 * 60 * 1000;

  WebHttpRequest? _forwardRequest;
  WebHttpRequest? _backRequest;

  /// When the back channel request in flight was sent, or null between
  /// requests.
  DateTime? _backRequestSentAt;

  /// The back channel requests in a row that ended without data (or that
  /// were given up as dead); reset by any array that arrives.
  int _backChannelRetries = 0;
  Timer? _deadBackChannelTimer;

  /// Whether the back channel request in flight is aborted to be made again
  /// at once, see [_retryBackChannel].
  bool _restartingBackChannel = false;
  Timer? _backChannelTimer;

  /// The messages of the server. Fails with a [GrpcError] when the session
  /// breaks or the server reports an error; the stream ends after that, and
  /// after [close].
  Stream<Map<String, Object?>> get messages => _messages.stream;

  /// The response headers of the handshake (empty if it never succeeded).
  Future<Map<String, String>> get handshakeHeaders => _handshakeHeaders.future;

  final Completer<void> _sessionOpened = Completer<void>();

  /// Completes when the handshake succeeded and the session is open: the
  /// `OPEN` event of the closure WebChannel. Never completes for a session
  /// that failed before.
  Future<void> get opened => _sessionOpened.future;

  /// Queues [json], one encoded message, for the server. The session is
  /// opened by the first message, which travels with the handshake.
  void send(String json) {
    if (_closed) {
      return;
    }
    _outgoing.add(json);
    unawaited(_flush());
  }

  /// Ends the session right away: [messages] ends now, the server is told in
  /// the background (see [released]). Messages that were not sent yet are
  /// dropped, and a request in flight is not sent again if it fails: nothing
  /// is delivered for a stream once its owner closed it, beyond what is on
  /// the wire.
  Future<void> close() => _shutdown();

  /// Completes when the session is over on the server too, or could not be
  /// ended within [releaseTimeout]. Never fails.
  ///
  /// A session is always terminated explicitly, also when its handshake was
  /// still in flight when it was closed: the server (measured on the
  /// emulator, v1.22.0) keeps the connection of an aborted back channel
  /// request of a session that was not terminated until the session expires,
  /// minutes later, and a burst of those exhausts it. The owner of the HTTP
  /// client must wait for this before it closes the client.
  Future<void> get released => _released.future;
  final Completer<void> _released = Completer<void>();
  Future<void>? _flushing;

  Uri _url(Map<String, String> params) {
    final Map<String, String> all = <String, String>{
      'database': _database,
      'gsessionid': ?_httpSessionId,
      'VER': _protocolVersion,
      // The attempt number of the request.
      't': '1',
      ...params,
      // Defeats caches.
      'zx': _random.nextInt(0x7fffffff).toRadixString(36),
    };
    final String query = all.entries
        .map(
          (MapEntry<String, String> e) =>
              '${e.key}=${Uri.encodeComponent(e.value)}',
        )
        .join('&');
    return Uri.parse('$_channelUrl?$query');
  }

  Future<void> _flush() {
    if (_sending || _closed || _outgoing.isEmpty) {
      return Future<void>.value();
    }
    final Future<void> flushing = _flushOnce();
    _flushing = flushing;
    return flushing.whenComplete(() {
      if (identical(_flushing, flushing)) {
        _flushing = null;
      }
    });
  }

  Future<void> _flushOnce() async {
    _sending = true;
    final List<String> batch = List<String>.of(_outgoing);
    _outgoing.clear();

    final bool handshake = !_opened;
    _opened = true;
    final String encodedHeaders;
    try {
      encodedHeaders = handshake ? _encodeHeaders(_initHeaders) : '';
    } on GrpcError catch (e) {
      _sending = false;
      _fail(e);
      return;
    }
    final List<String> form = <String>[
      if (handshake && _initHeaders.isNotEmpty)
        'headers=${Uri.encodeComponent(encodedHeaders)}',
      'count=${batch.length}',
      'ofs=$_sentCount',
      for (int i = 0; i < batch.length; i++)
        'req${i}___data__=${Uri.encodeComponent(batch[i])}',
    ];
    final String requestId = '${_requestId++}';
    Uri url(int attempt) => handshake
        ? _url(<String, String>{
            'RID': requestId,
            'CVER': _clientVersion,
            // Asks for the session id of the HTTP layer in this header, to be
            // echoed as `gsessionid` (backend stickiness).
            'X-HTTP-Session-Id': 'gsessionid',
          })
        : _url(<String, String>{
            'SID': _sessionId!,
            'RID': requestId,
            'AID': '$_lastArrayId',
            't': '$attempt',
          });

    late DateTime sentAt;
    try {
      late WebHttpResponse response;
      late String text;
      for (int attempt = 1; ; attempt++) {
        try {
          sentAt = DateTime.now();
          final WebHttpRequest request = _http.send(
            'POST',
            url(attempt),
            headers: const <String, String>{
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: form.join('&'),
          );
          _forwardRequest = request;
          final (WebHttpResponse received, String body) =
              await () async {
                final WebHttpResponse received = await request.response;
                return (received, await received.readAll());
              }().timeout(
                forwardRequestTimeout,
                onTimeout: () {
                  request.abort();
                  throw TimeoutException('The stream request timed out');
                },
              );
          response = received;
          text = body;
          break;
        } on GrpcError {
          // The answer is too large (see [WebHttpResponse.readAll]): sending
          // the request again would not change that.
          _forwardRequest?.abort();
          rethrow;
        } catch (_) {
          // The request, or its answer, was lost on the way. It is sent again
          // with the same request id: the server applies a request id once
          // (checked on the emulator, v1.22.0), so nothing is duplicated and
          // the session survives a connection that was cut. Not for the
          // handshake, which would open a second session.
          if (handshake || _closed || attempt > retryDelays.length) {
            rethrow;
          }
          _forwardRequest = null;
          await Future<void>.delayed(retryDelays[attempt - 1]);
          if (_closed) {
            rethrow;
          }
        }
      }
      _forwardRequest = null;
      if (_closed) {
        if (handshake && response.statusCode == 200) {
          // Closed while the handshake was in flight: all that matters now is
          // the session it opened, so that it can be terminated.
          _sessionId ??= _parseSessionId(text);
        }
        return;
      }
      if (response.statusCode != 200) {
        _fail(_httpError(response.statusCode, text));
        return;
      }
      if (handshake) {
        if (!_onHandshake(response, text)) {
          return;
        }
      } else {
        _onForwardAnswer(text, sentAt);
      }
      _sentCount += batch.length;
    } catch (e) {
      _forwardRequest = null;
      if (!_closed) {
        _fail(
          e is GrpcError
              ? e
              // The error of the HTTP layer may quote what it could not send, and this request carries the tokens.
              : GrpcError.unavailable(
                  'The stream request failed: ${redactTokens('$e')}',
                ),
        );
      }
      return;
    } finally {
      _sending = false;
    }
    unawaited(_flush());
  }

  /// The headers in the form the handshake carries them: `name:value` lines.
  ///
  /// Throws a [GrpcError] if a name or value contains a line break, which
  /// would let it smuggle another header (for example a token taken from
  /// untrusted input).
  static String _encodeHeaders(Map<String, String> headers) {
    final StringBuffer buffer = StringBuffer();
    headers.forEach((String name, String value) {
      if (name.contains(_lineBreak) ||
          value.contains(_lineBreak) ||
          name.contains(':')) {
        throw GrpcError.invalidArgument(
          'The request header "${name.replaceAll(_lineBreak, ' ')}" is not valid: '
          'header names and values must not contain line breaks',
        );
      }
      buffer.write('$name:$value\r\n');
    });
    return buffer.toString();
  }

  static final RegExp _lineBreak = RegExp(r'[\r\n]');

  /// The session id of a handshake response, or null if it has none.
  static String? _parseSessionId(String text) {
    try {
      for (final Object? chunk in WebChannelChunkParser().add(text)) {
        if (chunk is! List) {
          continue;
        }
        for (final Object? array in chunk) {
          if (array is List && array.length >= 2) {
            final Object? payload = array[1];
            if (payload is List &&
                payload.length >= 2 &&
                payload[0] == 'c' &&
                payload[1] is String) {
              return payload[1] as String;
            }
          }
        }
      }
    } catch (_) {
      // Not a handshake response.
    }
    return null;
  }

  static GrpcError _httpError(int status, String body) {
    try {
      final Map<String, Object?>? error = findErrorJson(jsonDecode(body));
      if (error != null) {
        return grpcErrorFromJson(error);
      }
    } on FormatException {
      // Not JSON, fall through.
    }
    return GrpcError.unavailable(
      'The stream request failed with HTTP status $status',
    );
  }

  /// Reads the session out of the handshake response. Returns false if the
  /// session failed.
  bool _onHandshake(WebHttpResponse response, String text) {
    final List<Object?> chunks;
    try {
      chunks = WebChannelChunkParser().add(text);
    } on FormatException catch (e) {
      _fail(GrpcError.unavailable('Malformed handshake response: $e'));
      return false;
    }
    for (final Object? chunk in chunks) {
      if (chunk is! List) {
        continue;
      }
      for (final Object? array in chunk) {
        if (array is List &&
            array.length >= 2 &&
            array[1] is List &&
            (array[1] as List<Object?>).length >= 2 &&
            (array[1] as List<Object?>)[0] == 'c') {
          final List<Object?> open = array[1] as List<Object?>;
          final Object? sessionId = open[1];
          // Not a string: no session id, which fails the handshake below.
          _sessionId = sessionId is String ? sessionId : null;
          final Object? timeoutHint = open.length > 5 ? open[5] : null;
          // A hint out of range is ignored: a huge one overflowed the
          // Duration, which aborted every back channel request at once.
          if (timeoutHint is int &&
              timeoutHint > 0 &&
              timeoutHint <= _maxBackChannelTimeoutHintMs) {
            _backChannelTimeout = Duration(
              milliseconds: (timeoutHint * 1.5).round(),
            );
          }
        } else {
          _onArray(array);
          if (_closed) {
            return false;
          }
        }
      }
    }
    if (_sessionId == null) {
      _fail(
        const GrpcError.unavailable('The handshake response has no session id'),
      );
      return false;
    }
    final String? httpSessionId = response.headers['x-http-session-id'];
    if (httpSessionId != null && httpSessionId.isNotEmpty) {
      _httpSessionId = httpSessionId;
    }
    if (!_handshakeHeaders.isCompleted) {
      _handshakeHeaders.complete(response.headers);
    }
    if (!_sessionOpened.isCompleted) {
      _sessionOpened.complete();
    }
    unawaited(_runBackChannel());
    return true;
  }

  Future<void> _runBackChannel() async {
    while (!_closed) {
      bool receivedData = false;
      bool failed = false;
      final int requestedAfter = _lastArrayId;
      bool resumed = false;
      final WebHttpRequest request = _http.send(
        'GET',
        _url(<String, String>{
          'RID': 'rpc',
          'SID': _sessionId!,
          'AID': '$_lastArrayId',
          // 0: the response may be streamed in chunks. 1: long polling, the
          // response ends once it carries data.
          'CI': _longPolling ? '1' : '0',
          if (_longPolling && longPollingTimeoutMs != null)
            'TO': '$longPollingTimeoutMs',
          'TYPE': 'xmlhttp',
        }),
      );
      _backRequest = request;
      _backRequestSentAt = DateTime.now();
      _armBackChannelTimer(request);
      _armLongPollingDetection(request);
      try {
        final WebHttpResponse response = await request.response;
        if (_closed) {
          return;
        }
        if (response.statusCode != 200) {
          // 400 is "Unknown SID": the server no longer has the session. An
          // error body is short; a longer one is not read to its end.
          String text;
          try {
            text = await response.readAll(maxLength: _maxErrorBodyLength);
          } on GrpcError {
            request.abort();
            text = '';
          }
          _fail(_httpError(response.statusCode, text));
          return;
        }
        final WebChannelChunkParser parser = WebChannelChunkParser();
        await for (final String text in response.body) {
          if (_closed) {
            // The session is being terminated, which makes the server end
            // this response: it is read to its end rather than cut off.
            continue;
          }
          _armBackChannelTimer(request);
          for (final Object? chunk in parser.add(text)) {
            if (chunk is! List || _closed) {
              continue;
            }
            for (final Object? array in chunk) {
              receivedData = true;
              _receivedBackChannelData = true;
              _backChannelRetries = 0;
              _detectionTimer?.cancel();
              _clearDeadBackChannelTimer();
              if (!resumed && _isNewArray(array)) {
                resumed = true;
                if (!_resumesAfter(array, requestedAfter)) {
                  break;
                }
              }
              _onArray(array);
              if (_closed) {
                break;
              }
            }
          }
        }
      } on FormatException catch (e) {
        if (!_closed) {
          _fail(GrpcError.unavailable('Malformed stream response: $e'));
        }
        return;
      } catch (_) {
        // A network error or the timeout below: counted as an empty request.
        failed = true;
      }
      _backRequestSentAt = null;
      _clearDeadBackChannelTimer();
      if (_closed) {
        return;
      }
      if (_restartingBackChannel) {
        // Made again at once, and counted as a retry, as the closure
        // WebChannel does (`maybeRetryBackChannel_`).
        _restartingBackChannel = false;
        if (++_backChannelRetries >= _maxEmptyBackChannelRequests) {
          _fail(const GrpcError.unavailable('The stream connection was lost'));
          return;
        }
        continue;
      }
      if (failed &&
          !_switchedToLongPolling &&
          _backChannelRetries < retryDelays.length) {
        // The request is made again with the last array id that arrived: the
        // server sends what the client missed, so a cut loses nothing.
        await Future<void>.delayed(retryDelays[_backChannelRetries]);
        if (_closed) {
          return;
        }
      }
      if (_switchedToLongPolling) {
        // The request was given up to try long polling, not a failure.
        _switchedToLongPolling = false;
        continue;
      }
      if (!receivedData) {
        _backChannelRetries++;
      }
      if (_backChannelRetries >= _maxEmptyBackChannelRequests) {
        _fail(const GrpcError.unavailable('The stream connection was lost'));
        return;
      }
    }
  }

  /// Handles the answer to a forward request: `[backChannelPresent,
  /// lastArrayId, outstandingBytes]`. Port of `handlePostResponse_` of the
  /// closure WebChannel (webchannelbase.js), with the 6 second timer of
  /// closure-net. An answer of another shape is ignored.
  void _onForwardAnswer(String text, DateTime sentAt) {
    final List<Object?> values;
    try {
      final List<Object?> chunks = WebChannelChunkParser().add(text);
      final Object? first = chunks.isEmpty ? null : chunks.first;
      if (first is! List ||
          first.length != 3 ||
          first.any((Object? value) => value is! int)) {
        return;
      }
      values = first;
    } on FormatException {
      return;
    }
    if (_closed) {
      return;
    }
    if (values[0] == 0) {
      _onBackChannelMissing(sentAt);
      return;
    }
    final int lastServerArrayId = values[1]! as int;
    final int outstandingBytes = values[2]! as int;
    // Not too many bytes outstanding, not long polling, and not after a
    // retry (`shouldRetryBackChannel_`).
    if (lastServerArrayId > _lastArrayId &&
        outstandingBytes < _outstandingBytesRetryCutoff &&
        !_longPolling &&
        _backChannelRetries == 0 &&
        _deadBackChannelTimer == null) {
      _deadBackChannelTimer = Timer(deadBackChannelTimeout, () {
        _deadBackChannelTimer = null;
        _retryBackChannel();
      });
    }
  }

  /// The server says it has no back channel request of this session. Port of
  /// `handleBackchannelMissing_` of the closure WebChannel: the request in
  /// flight is made again if it was sent well before the forward request
  /// (otherwise it may just not have reached the server yet).
  void _onBackChannelMissing(DateTime forwardSentAt) {
    final DateTime? backSentAt = _backRequestSentAt;
    if (backSentAt != null &&
        backSentAt.add(rttEstimate).isBefore(forwardSentAt)) {
      _clearDeadBackChannelTimer();
      _retryBackChannel();
    }
  }

  /// Aborts the back channel request in flight; [_runBackChannel] makes it
  /// again at once, with the last array id that arrived (`onBackChannelDead_`
  /// and `maybeRetryBackChannel_` of the closure WebChannel).
  void _retryBackChannel() {
    final WebHttpRequest? request = _backRequest;
    if (_closed || _backRequestSentAt == null || request == null) {
      return;
    }
    _restartingBackChannel = true;
    request.abort();
  }

  void _clearDeadBackChannelTimer() {
    _deadBackChannelTimer?.cancel();
    _deadBackChannelTimer = null;
  }

  /// Aborts [request] if the server stays silent for too long (it sends a
  /// `noop` now and then, so silence means the connection is dead).
  void _armBackChannelTimer(WebHttpRequest request) {
    _backChannelTimer?.cancel();
    _backChannelTimer = Timer(_backChannelTimeout, request.abort);
  }

  bool _switchedToLongPolling = false;

  /// See [autoDetectLongPolling].
  void _armLongPollingDetection(WebHttpRequest request) {
    if (!autoDetectLongPolling || _longPolling || _receivedBackChannelData) {
      return;
    }
    _detectionTimer?.cancel();
    _detectionTimer = Timer(longPollingDetectionTimeout, () {
      if (_closed || _receivedBackChannelData || _longPolling) {
        return;
      }
      _longPolling = true;
      _switchedToLongPolling = true;
      request.abort();
    });
  }

  /// Whether [array] is an `[arrayId, payload]` the client does not have yet.
  bool _isNewArray(Object? array) =>
      array is List &&
      array.length >= 2 &&
      array[0] is int &&
      (array[0] as int) > _lastArrayId;

  /// Checks that the first new [array] of a back channel answer is the one
  /// after [requestedAfter], the `AID` of the request: the server sends again
  /// what the client did not acknowledge. Otherwise fails the stream and
  /// returns false.
  ///
  /// The WebChannel of the JS SDK (closure-net) takes any array id above the
  /// last one, and so does [_onArray] within an answer. But an answer that
  /// does not start after `AID` means the server no longer has the arrays in
  /// between, and asking again would not bring them back. The emulator
  /// (v1.22.0) answered `AID=0` from array 47 after a stalled back channel;
  /// one of the lost arrays confirmed a target (`ADD`), without which the
  /// client ignores every change of that target, and the listener got no
  /// snapshot any more. A new stream adds its targets again.
  bool _resumesAfter(Object? array, int requestedAfter) {
    final int arrayId = (array! as List<Object?>)[0]! as int;
    if (arrayId == requestedAfter + 1) {
      return true;
    }
    _fail(
      GrpcError.unavailable(
        'The stream lost messages: asked for the messages after '
        '$requestedAfter, the server answered from $arrayId',
      ),
    );
    return false;
  }

  /// Handles one `[arrayId, payload]` of the server.
  void _onArray(Object? array) {
    if (array is! List || array.length < 2 || array[0] is! int) {
      return;
    }
    final int arrayId = array[0] as int;
    if (arrayId <= _lastArrayId) {
      // An array the server sent again (for example after a back channel
      // request was cut) was already delivered: drop it, as the WebChannel of
      // the JS SDK does since firebase-js-sdk #9242 (closure-net).
      return;
    }
    _lastArrayId = arrayId;
    final Object? payload = array[1];

    Object? message;
    if (payload is List) {
      if (payload.isEmpty) {
        return;
      }
      final Object? first = payload[0];
      if (first == 'noop' || first == 'c') {
        return;
      }
      if (first == 'stop' || first == 'close') {
        _fail(const GrpcError.unavailable('The server closed the stream'));
        return;
      }
      message = first;
    } else if (payload is Map) {
      // A "server message" envelope, for example
      // {"__sm__": {"status": [[{"error": {...}}]]}}.
      final Object? envelope = payload['__sm__'];
      if (envelope is Map && envelope.isNotEmpty) {
        final Object? data = envelope.values.first;
        message = data is List && data.isNotEmpty ? data.first : data;
      } else {
        message = payload;
      }
    }

    final Map<String, Object?>? error = findErrorJson(message);
    if (error != null) {
      _warnIfDatabaseNotFound(error);
      _fail(grpcErrorFromJson(error));
      return;
    }
    if (message is Map) {
      _messages.add(message.cast<String, Object?>());
    }
  }

  /// Port of the "Database not found" warning of the JS SDK
  /// `WebChannelConnection` (firebase-js-sdk #9472).
  void _warnIfDatabaseNotFound(Map<String, Object?> error) {
    final Object? message = error['message'];
    final String databaseId = _database.substring(
      _database.lastIndexOf('/') + 1,
    );
    if (error['status'] == 'NOT_FOUND' &&
        message is String &&
        message.contains('database') &&
        message.contains('does not exist') &&
        message.contains(databaseId)) {
      Log.w(
        'WebChannelStream',
        "Database '$databaseId' not found. Please check your project configuration.",
      );
    }
  }

  void _fail(GrpcError error) {
    if (_closed) {
      return;
    }
    _messages.addError(error);
    unawaited(_shutdown());
  }

  Future<void> _shutdown() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _backChannelTimer?.cancel();
    _detectionTimer?.cancel();
    _clearDeadBackChannelTimer();
    _outgoing.clear();
    if (!_handshakeHeaders.isCompleted) {
      _handshakeHeaders.complete(const <String, String>{});
    }

    unawaited(_endSession());
    await _messages.close();
  }

  /// Tells the server that the session is over, see [released].
  Future<void> _endSession() async {
    try {
      final Future<void>? flushing = _flushing;
      if (flushing != null) {
        // A request in flight is left to finish: the handshake names the
        // session to terminate, and a message is delivered, not cut off.
        await flushing.timeout(
          releaseTimeout,
          onTimeout: () => _forwardRequest?.abort(),
        );
      }
      final String? sessionId = _sessionId;
      if (sessionId != null) {
        final WebHttpRequest terminate = _http.send(
          'GET',
          _url(<String, String>{
            'SID': sessionId,
            'RID': '${_requestId++}',
            'TYPE': 'terminate',
          }),
        );
        await terminate.response
            .then((WebHttpResponse response) => response.body.drain<void>())
            .timeout(releaseTimeout, onTimeout: terminate.abort);
      }
    } catch (_) {
      // Best effort: the server also drops sessions that go silent.
    } finally {
      // Without a session there is nothing the server could still send.
      _backRequest?.abort();
      _released.complete();
    }
  }
}
