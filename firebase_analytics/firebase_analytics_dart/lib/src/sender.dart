part of 'transport.dart';

/// The result of one attempt to send one request.
@internal
enum SendOutcome {
  /// A 2xx answer.
  delivered,

  /// An answer that says the request will never be accepted (a 4xx other than those of [retry], or a
  /// redirect); the documentation says not to retry it.
  rejected,

  /// A network error, a timeout, 408, 429 or 5xx: worth trying again later.
  retry,

  /// 401 or 403, from a relay that refused the caller, for example an expired App Check or ID token, or none:
  /// worth trying again later, when an attempt carries a valid one. Says nothing about a request that goes
  /// with another token.
  refused,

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
    this.withIdToken = true,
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

  /// Whether a relay request of the batch carries the ID token of the user signed in. False for the events
  /// of nobody, or of a user not known: those go without an `Authorization` header.
  final bool withIdToken;
}

/// One HTTP request of a batch, encoded for the transport.
@internal
class OutgoingRequest {
  OutgoingRequest({
    required this.events,
    required this.body,
    this.contentType,
    this.query = const <String, String>{},
    this.withIdToken = true,
  });

  /// The events the request carries: they leave the queue once it is delivered.
  final List<QueuedEvent> events;

  /// The body; may be empty.
  final List<int> body;

  /// The `Content-Type` header, or null for none.
  final String? contentType;

  /// The query parameters the encoding puts in the URL, besides those of the transport.
  final Map<String, String> query;

  /// See [OutgoingBatch.withIdToken].
  final bool withIdToken;
}

/// What [AnalyticsSender.send] tells `stillWanted` about the ID token of the request: [none] when the
/// request carries none; otherwise the uid that the provider answered both just before the token was asked
/// for and at once after it came, or [untrusted] when it could not be read, is empty, changed in between, or
/// is not the `sub` of a Firebase ID token.
@internal
abstract final class TokenUser {
  /// The request carries no ID token.
  static const String none = '';

  /// The request carries an ID token whose user is not known.
  static const String? untrusted = null;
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
  }) : appId = app.options.appId,
       _client = httpClient ?? http.Client(),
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

  /// The provider of this client: the one place that says whose user and whose token.
  AuthTokenProvider get provider => authProvider ?? app.authProvider;

  /// The app id, read once: reading the options throws once the app was deleted, when the close that follows
  /// still sends the queue.
  final String appId;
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
          withIdToken: batch.withIdToken,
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

  /// Whether a request can carry an ID token: over a relay, by https or to a loopback host. Only then do
  /// the queued events of each user go with that user's token alone.
  bool get carriesIdToken => switch (transport) {
    final RelayTransport relay => _mayCarryTokens(relay.endpoint),
    _ => false,
  };

  /// Sends one request, once.
  ///
  /// The whole attempt (reading the tokens, sending, reading the answer) is bounded by [timeout]; a request
  /// still running then is aborted. [stillWanted] is asked once the tokens are read, just before the request
  /// leaves, with the user of the ID token the request carries (see [TokenUser]): when it answers false
  /// (collection was turned off, consent denied, the queue dropped, the client closed, or the token is not
  /// that of the events' user), nothing is sent and the result is [SendOutcome.skipped].
  ///
  /// A request that times out may still have reached the endpoint, and its events are sent again later: the
  /// Measurement Protocol has no way to recognise a repeated request, so delivery is at least once.
  Future<SendOutcome> send(
    OutgoingRequest request, {
    required Future<bool> Function(String? tokenUser) stillWanted,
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
    Future<bool> Function(String? tokenUser) stillWanted,
    Future<void> abortTrigger,
  ) async {
    final List<int> body = outgoing.body;
    final Uri url;
    Map<String, String> headers = const <String, String>{};
    String? tokenUser = TokenUser.none;
    switch (transport) {
      case final RelayTransport relay:
        url = relay.endpoint.replace(
          queryParameters: <String, String>{
            ...relay.endpoint.queryParameters,
            ...ClientIdentity.streamQuery(measurementId),
          },
        );
        (headers, tokenUser) = await _relayHeaders(
          url,
          withIdToken: outgoing.withIdToken,
        );
      case final DirectTransport direct:
        url = Uri.https(direct.region.host, '/mp/collect', <String, String>{
          ...ClientIdentity.streamQuery(measurementId),
          'api_secret': direct._apiSecret,
        });
      case final GtagTransport gtag:
        // No headers: a gtag request carries no token and no app id, as from a web page.
        url = _gtag!.url(
          gtag.region.host,
          outgoing,
          firebaseInstallationId: await _firebaseInstallationId(gtag),
        );
    }
    if (!await stillWanted(tokenUser)) {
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
      return SendOutcome.refused;
    }
    if (status == 408 || status == 429 || status >= 500) {
      warn(EndpointUnavailable(status));
      return SendOutcome.retry;
    }
    warn(RequestRejected(statusCode: status, bodyBytes: body.length));
    return SendOutcome.rejected;
  }

  /// The headers of a relay request, and the user of the ID token among them (see [TokenUser]).
  Future<(Map<String, String>, String?)> _relayHeaders(
    Uri url, {
    required bool withIdToken,
  }) async {
    final Map<String, String> headers = <String, String>{};
    if (_isHeaderSafe(appId)) {
      headers['X-Firebase-GMPID'] = appId;
    }
    if (!_mayCarryTokens(url)) {
      return (headers, TokenUser.none);
    }
    final String? appCheck = await _appCheckToken();
    if (appCheck != null && _isHeaderSafe(appCheck)) {
      headers['X-Firebase-AppCheck'] = appCheck;
    }
    if (!withIdToken) {
      return (headers, TokenUser.none);
    }
    final (String, String?)? idToken = await _idToken();
    if (idToken != null && _isHeaderSafe(idToken.$1)) {
      headers['Authorization'] = 'Bearer ${idToken.$1}';
      return (headers, idToken.$2);
    }
    return (headers, TokenUser.none);
  }

  /// The uid of [provider], null when it cannot be read or is empty.
  static String? _uidOf(AuthTokenProvider provider) {
    try {
      final String? uid = provider.uid;
      return uid == null || uid.isEmpty ? null : uid;
    } on Object {
      return null;
    }
  }

  /// The uid of [provider], which gave [token], read now: [TokenUser.untrusted] when it cannot be read or
  /// is empty, or when [token] is a Firebase ID token of another user (its `sub` claim).
  static String? _tokenUser(AuthTokenProvider provider, GetTokenResult token) {
    final String? uid = _uidOf(provider);
    if (uid == null) {
      return TokenUser.untrusted;
    }
    final Map<String, dynamic> claims = token.claims;
    final Object? sub = claims['sub'];
    if (claims['firebase'] != null && sub is String && sub != uid) {
      return TokenUser.untrusted;
    }
    return uid;
  }

  /// Tokens go only over https or to a loopback host (design rule 5 of contributing_a_product.md).
  static bool _mayCarryTokens(Uri url) =>
      url.scheme == 'https' || isLoopbackHost(url.host);

  /// Control characters in a header value could split the request; such a value is not sent.
  static bool _isHeaderSafe(String value) =>
      value.isNotEmpty && !value.contains(RegExp(r'[\x00-\x1f\x7f]'));

  /// The ID token of the user signed in, with its user (see [_tokenUser]); null for none.
  Future<(String, String?)?> _idToken() async {
    final AuthTokenProvider provider = this.provider;
    if (provider is FirebaseApp) {
      // The app is its own provider when none was set: nobody can be signed in.
      return null;
    }
    try {
      // Before the token is asked for too: the provider may choose it now, and the user come back by the time
      // it answers.
      final String? before = _uidOf(provider);
      final (String, String?) idToken = await provider
          .getAccessToken(forceRefresh: false)
          // At once after the token, before any other code runs: the user it was read for. A user who comes
          // and goes inside getAccessToken shows only in the token, hence its `sub`.
          .then((GetTokenResult result) {
            final String? after = _tokenUser(provider, result);
            return (
              result.token,
              after == before ? after : TokenUser.untrusted,
            );
          })
          .timeout(tokenTimeout);
      return idToken.$1.isEmpty ? null : idToken;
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

  /// The FID of a gtag transport, asked of its provider until it answers one; null while it answers none,
  /// throws, takes longer than [tokenTimeout] or answers something that is not a FID.
  Future<String?> _firebaseInstallationId(GtagTransport gtag) async {
    final String? known = _fid;
    if (known != null) {
      return known;
    }
    final Future<String?> Function()? provider = gtag.firebaseInstallationId;
    if (provider == null) {
      return null;
    }
    try {
      final String? id = await provider().timeout(tokenTimeout);
      if (id != null && _fidPattern.hasMatch(id)) {
        return _fid = id;
      }
    } on Object {
      // Sent without `_fid`; asked again before the next request.
    }
    return null;
  }

  /// The FID once the provider of a gtag transport answered one.
  String? _fid;

  /// A FID: 22 characters of URL-safe base64.
  static final RegExp _fidPattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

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
