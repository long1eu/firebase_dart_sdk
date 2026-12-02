part of 'transport.dart';

/// The result of one attempt to send one request.
@internal
enum SendOutcome {
  /// A 2xx answer.
  delivered,

  /// An answer that says the request will never be accepted (a 4xx other than those of [retry], or a
  /// redirect); the documentation says not to retry it.
  rejected,

  /// A network error, a timeout, 401, 403, 408, 429 or 5xx: worth trying again later.
  ///
  /// 401 and 403 come from a relay that refused the caller, for example an expired App Check or ID token;
  /// the events wait until a later attempt carries a valid one.
  retry,

  /// Not sent: the batch was no longer wanted when the request was about to leave.
  skipped,
}

/// The events the client chose to send together, with their Measurement Protocol body.
@internal
class OutgoingBatch {
  OutgoingBatch({
    required this.clientId,
    required this.events,
    required this.json,
    this.consent = const ConsentState(),
  });

  /// The client id the events go under.
  final String clientId;

  /// The events, oldest first; they share one [EventContext].
  final List<QueuedEvent> events;

  /// The UTF-8 JSON body of a Measurement Protocol request with all of [events].
  final List<int> json;

  /// The consent in force when the batch was built. The gtag encoding uses it for what an event did not
  /// record: `analytics_storage`, and `ad_storage` for an event queued by an earlier version.
  final ConsentState consent;
}

/// One HTTP request of a batch, encoded for the transport.
@internal
class OutgoingRequest {
  OutgoingRequest({
    required this.events,
    required this.body,
    this.contentType,
    this.query = const <String, String>{},
  });

  /// The events the request carries: they leave the queue once it is delivered.
  final List<QueuedEvent> events;

  /// The body; may be empty.
  final List<int> body;

  /// The `Content-Type` header, or null for none.
  final String? contentType;

  /// The query parameters the encoding puts in the URL, besides those of the transport.
  final Map<String, String> query;
}

/// A queued event that no request carries, with the warning its caller reports when it drops the event.
@internal
typedef DroppedEvent = ({QueuedEvent event, AnalyticsWarning warning});

/// What [AnalyticsSender.requests] made of a batch.
@internal
class EncodedBatch {
  EncodedBatch(this.requests, [this.dropped = const <DroppedEvent>[]]);

  /// The requests, in the order they are to be sent.
  final List<OutgoingRequest> requests;

  /// The events of the batch in none of [requests]: the caller drops them from the queue.
  final List<DroppedEvent> dropped;
}

/// Sends request bodies over a transport. It never reads, logs or rethrows anything that could carry the
/// API secret: the URL of a direct request holds it, and the message of an HTTP client error can quote the
/// URL, so only error types are reported.
@internal
class AnalyticsSender {
  AnalyticsSender({
    required this.transport,
    required this.app,
    required this.measurementId,
    required this.warn,
    this.authProvider,
    http.Client? httpClient,
    AnalyticsDevice? device,
    Random? random,
    this.timeout = const Duration(seconds: 30),
    this.tokenTimeout = const Duration(seconds: 10),
  }) : _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _gtag = transport is GtagTransport
           ? GtagEncoder(
               measurementId: measurementId,
               device: device,
               random: random ?? Random.secure(),
             )
           : null;

  final AnalyticsTransport transport;
  final FirebaseApp app;

  /// Whose ID token a relay request carries; the provider of [app] when null.
  final AuthTokenProvider? authProvider;
  final String measurementId;
  final AnalyticsWarningHandler warn;
  final Duration timeout;

  /// How long a token provider may take before the request goes without that token.
  final Duration tokenTimeout;
  final http.Client _client;
  final bool _ownsClient;

  /// The wire format of a gtag transport; null for the others, which send the Measurement Protocol body.
  final GtagEncoder? _gtag;

  /// The largest part of an answer that is read before it is dropped.
  static const int maxResponseBytes = 16 * 1024;

  /// The requests that carry [batch] over the transport, in the order they are to be sent, and the events of
  /// [batch] that no request carries, each with the warning to report when the caller drops it. Never
  /// throws.
  ///
  /// The gtag encoding leaves out an event too large for a request of its own ([StoredEventTooLarge]). When
  /// it throws, the events are encoded one at a time: one that throws again is left out
  /// ([EventNotEncoded]), so it cannot hold back the events queued after it, and the others are sent.
  EncodedBatch requests(OutgoingBatch batch) {
    final GtagEncoder? gtag = _gtag;
    if (gtag == null) {
      return EncodedBatch(<OutgoingRequest>[
        OutgoingRequest(
          events: batch.events,
          body: batch.json,
          contentType: 'application/json',
        ),
      ]);
    }
    final List<DroppedEvent> dropped = <DroppedEvent>[];
    List<OutgoingRequest> encode(List<QueuedEvent> events) => gtag.encode(
      batch.clientId,
      events,
      consent: batch.consent,
      onTooLarge: (QueuedEvent event) =>
          dropped.add((event: event, warning: const StoredEventTooLarge())),
    );
    try {
      return EncodedBatch(encode(batch.events), dropped);
    } on Object {
      dropped.clear();
    }
    final List<OutgoingRequest> requests = <OutgoingRequest>[];
    for (final QueuedEvent event in batch.events) {
      try {
        requests.addAll(encode(<QueuedEvent>[event]));
      } on Object catch (error) {
        // Only the type and the event's name: the message could quote the event's parameters.
        dropped.add((
          event: event,
          warning: EventNotEncoded(
            eventName: event.name,
            errorType: error.runtimeType,
          ),
        ));
      }
    }
    return EncodedBatch(requests, dropped);
  }

  /// Sends one request, once.
  ///
  /// The whole attempt (reading the tokens, sending, reading the answer) is bounded by [timeout]; a request
  /// still running then is aborted. [stillWanted] is asked once the tokens are read, just before the request
  /// leaves: when it answers false (collection was turned off, consent denied, the queue dropped or the client
  /// closed meanwhile), nothing is sent and the result is [SendOutcome.skipped].
  ///
  /// A request that times out may still have reached the endpoint, and its events are sent again later: the
  /// Measurement Protocol has no way to recognise a repeated request, so delivery is at least once.
  Future<SendOutcome> send(
    OutgoingRequest request, {
    required Future<bool> Function() stillWanted,
  }) async {
    final Completer<void> abort = Completer<void>();
    try {
      return await _attempt(request, stillWanted, abort.future).timeout(
        timeout,
        onTimeout: () {
          if (!abort.isCompleted) {
            abort.complete();
          }
          warn(RequestTimedOut(timeout));
          return SendOutcome.retry;
        },
      );
    } on Object catch (error) {
      // Only the type: the message of a ClientException quotes the URL, which holds the secret.
      warn(RequestFailed(error.runtimeType));
      return SendOutcome.retry;
    }
  }

  Future<SendOutcome> _attempt(
    OutgoingRequest outgoing,
    Future<bool> Function() stillWanted,
    Future<void> abortTrigger,
  ) async {
    final List<int> body = outgoing.body;
    final Uri url;
    Map<String, String> headers = const <String, String>{};
    switch (transport) {
      case final RelayTransport relay:
        url = relay.endpoint.replace(
          queryParameters: <String, String>{
            ...relay.endpoint.queryParameters,
            ...ClientIdentity.streamQuery(measurementId),
          },
        );
        headers = await _relayHeaders(url);
      case final DirectTransport direct:
        url = Uri.https(direct.region.host, '/mp/collect', <String, String>{
          ...ClientIdentity.streamQuery(measurementId),
          'api_secret': direct._apiSecret,
        });
      case final GtagTransport gtag:
        // No headers: a gtag request carries no token and no app id, as from a web page.
        url = _gtag!.url(gtag.region.host, outgoing);
    }
    if (!await stillWanted()) {
      return SendOutcome.skipped;
    }
    final http.AbortableRequest
    request = http.AbortableRequest('POST', url, abortTrigger: abortTrigger)
      // The protocol never redirects, and a redirect could carry tokens or the secret to another host.
      // In a browser, fetch reports a redirect as an error, so there it is retried until the events age
      // out instead of being dropped; it is still never followed.
      ..followRedirects = false
      ..headers.addAll(headers)
      ..bodyBytes = body;
    final String? contentType = outgoing.contentType;
    if (contentType != null) {
      request.headers['Content-Type'] = contentType;
    }
    final http.StreamedResponse response = await _client.send(request);
    await _drain(response);
    final int status = response.statusCode;
    if (status >= 200 && status < 300) {
      return SendOutcome.delivered;
    }
    if (status == 401 || status == 403) {
      warn(EndpointRefused(status));
      return SendOutcome.retry;
    }
    if (status == 408 || status == 429 || status >= 500) {
      warn(EndpointUnavailable(status));
      return SendOutcome.retry;
    }
    warn(RequestRejected(statusCode: status, bodyBytes: body.length));
    return SendOutcome.rejected;
  }

  Future<Map<String, String>> _relayHeaders(Uri url) async {
    final Map<String, String> headers = <String, String>{};
    final String appId = app.options.appId;
    if (_isHeaderSafe(appId)) {
      headers['X-Firebase-GMPID'] = appId;
    }
    if (!_mayCarryTokens(url)) {
      return headers;
    }
    final String? appCheck = await _appCheckToken();
    if (appCheck != null && _isHeaderSafe(appCheck)) {
      headers['X-Firebase-AppCheck'] = appCheck;
    }
    final String? idToken = await _idToken();
    if (idToken != null && _isHeaderSafe(idToken)) {
      headers['Authorization'] = 'Bearer $idToken';
    }
    return headers;
  }

  /// Tokens go only over https or to a loopback host (design rule 5 of contributing_a_product.md).
  static bool _mayCarryTokens(Uri url) =>
      url.scheme == 'https' || isLoopbackHost(url.host);

  /// Control characters in a header value could split the request; such a value is not sent.
  static bool _isHeaderSafe(String value) =>
      value.isNotEmpty && !value.contains(RegExp(r'[\x00-\x1f\x7f]'));

  Future<String?> _idToken() async {
    final AuthTokenProvider provider = authProvider ?? app.authProvider;
    if (identical(provider, app)) {
      // The app is its own provider when none was set: nobody can be signed in.
      return null;
    }
    try {
      final GetTokenResult result = await provider
          .getAccessToken(forceRefresh: false)
          .timeout(tokenTimeout);
      return result.token.isEmpty ? null : result.token;
    } on FirebaseNoSignedInUserException {
      return null;
    } on FirebaseApiNotAvailableException {
      return null;
    } on Object catch (error) {
      // An event is not worth failing over; the relay decides what a request without a token gets.
      warn(IdTokenUnavailable(error.runtimeType));
      return null;
    }
  }

  Future<String?> _appCheckToken() async {
    final AppCheckTokenProvider? provider = app.appCheckProvider;
    if (provider == null) {
      return null;
    }
    try {
      final AppCheckTokenResult result = await provider
          .getToken(forceRefresh: false)
          .timeout(tokenTimeout);
      return result.token.isEmpty ? null : result.token;
    } on Object {
      return null;
    }
  }

  // With listen rather than `await for`: compiled to JavaScript, `await for` resumes outside the zone it
  // started in, which a zone-driven clock (the tests' fake_async) never reaches.
  static Future<void> _drain(http.StreamedResponse response) {
    final Completer<void> done = Completer<void>();
    int read = 0;
    late final StreamSubscription<List<int>> subscription;
    subscription = response.stream.listen(
      (List<int> chunk) {
        read += chunk.length;
        if (read >= maxResponseBytes && !done.isCompleted) {
          done.complete(subscription.cancel());
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) {
          done.completeError(error, stack);
        }
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete();
        }
      },
      cancelOnError: true,
    );
    return done.future;
  }

  /// Closes the HTTP client when the sender created it.
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}
