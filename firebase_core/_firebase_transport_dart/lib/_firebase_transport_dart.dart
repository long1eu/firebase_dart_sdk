/// Internal request helpers shared by the `firebase_*_dart` packages.
///
/// **Not for application code.** This library is shared by the packages of
/// this repository. It follows pub's version rules: a change that can break a
/// dependent's compile or behaviour bumps the second number, an addition bumps
/// the third. A product does not expose a type of this library in its public
/// API.
///
/// The exports are grouped by owner; each group names what it takes from its file, so a new
/// public name in a file is a decision here. `package:_firebase_transport_dart/testing.dart` holds
/// what only tests use; `package:_firebase_transport_dart/ws_io.dart` holds the `dart:io`
/// WebSocket connector with its test parameters (VM only).
library;

// Failures: one sealed family, with the status mapping.
export 'src/errors.dart'
    show
        CapExceededException,
        SseEventTooLarge,
        SseException,
        SseMalformed,
        SseStreamTooLarge,
        TokenFailure,
        TokenFetchException,
        TransportError,
        TransportException,
        TransportFailure;
export 'src/rpc_status.dart'
    show
        RpcErrorBody,
        RpcStatus,
        parseRpcErrorBody,
        rpcErrorBodyOf,
        rpcStatusOfFailure;

// Hosts and origins: the rules for where tokens may go.
export 'src/hosts.dart'
    show
        EmulatorHost,
        checkOrigin,
        isHostLabel,
        isLoopbackHost,
        mayCarryTokens,
        tokenOrigin;

// Tokens and headers: what a request carries.
export 'src/headers.dart'
    show
        AuthHeaderStyle,
        FirebaseHeaders,
        apiClientHeader,
        isHeaderValue,
        isTokenText,
        maxTokenLength;
export 'src/tokens.dart'
    show AppCheckOutcome, RequestTokens, TokenKind, TokenSource, applyTokens;

// Sending and reading bodies, with caps.
export 'src/http_rules.dart'
    show
        CappedResponse,
        decodeUtf8Lenient,
        readCapped,
        sanitizeServerText,
        sendCapped,
        sendStreaming;
export 'src/sse.dart' show SseDecoder, SseEvent;

// WebSockets: one connector for every product that holds a socket open.
export 'src/ws_channel.dart'
    show
        WsBinary,
        WsChannel,
        WsClosed,
        WsConnectException,
        WsConnectFailure,
        WsConnector,
        WsError,
        WsEvent,
        WsText;
export 'src/ws_connector.dart'
    show platformWsConnector, wsConnectorSendsHeaders;

// Guarded values: numbers and JSON.
export 'src/bounded.dart' show maxSafeInteger, parseBoundedInt;
export 'src/json_guard.dart'
    show decodeGuardedBytes, decodeGuardedText, exceedsJsonDepth, maxJsonDepth;

// The runtime: the environment and the Dart version, and the one-time log.
export 'src/environment.dart';
export 'src/log_once.dart' show LogOnce;
export 'src/runtime_version.dart';
