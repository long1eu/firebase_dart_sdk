// A flow that runs once, and what ties it to the run that built its URL. Pure Dart, so that a
// flow that compiles on the web can name it; not exported.

/// The flow of a URL of `SecureFlow.start` whose run has not told yet whether a browser was
/// given it. The note belongs to that very [Uri] object.
final Expando<RunOnce> _flowOf = Expando<RunOnce>();

/// Whether a flow whose state and nonces are fixed in the object was used: they are good for one
/// request, so the flow runs once.
///
/// Used means that a run gave them away: a browser was given the URL the flow built
/// (`SecureFlow.start`), or a provider app the request. A run that ended before that leaves the
/// flow as it was: one that was refused, whose discovery document could not be fetched, whose
/// port was taken, whose URL could not be built, whose presenter failed before anything fetched
/// the launch address, or whose launch address nobody fetched before the timeout or the cancel.
/// While a run that has built its URL goes on, a new run is refused as well.
///
/// The loopback server tells which it was ([giveUrl], [urlNeverGiven]) by the [Uri] object that
/// `start` returned. A flow that wraps this one and returns another object from its `start`, or
/// a caller of `start` that runs nothing, never tells: the flow then stays used, which is the
/// safe side.
final class RunOnce {
  /// For a flow whose second run throws a [StateError] with this message.
  RunOnce(this._message);

  final String _message;

  /// A browser or a provider app was given the state and the nonces.
  bool _given = false;

  /// The URLs built for runs that have not told yet whether a browser was given them.
  int _pending = 0;

  /// Throws the [StateError] when the flow was used, or a run that has built its URL goes on.
  /// For the start of a run, before anything is fetched or bound.
  void check() {
    if (_given || _pending > 0) {
      throw StateError(_message);
    }
  }

  /// [check], and marks the flow as used: for a request that is handed to a provider app.
  void give() {
    check();
    _given = true;
  }

  /// Returns [url], which the flow built for a run that has not shown it yet: until that run
  /// tells whether a browser was given it, a new run is refused. Throws the [StateError] when the
  /// flow was used.
  Uri pending(Uri url) {
    if (_given) {
      throw StateError(_message);
    }
    _pending++;
    _flowOf[url] = this;
    return url;
  }
}

/// Marks the flow that built [url] as used: its run is about to give [url] to a browser (the
/// loopback server answers the launch address with the redirect to it). Throws the [StateError]
/// of the flow when another run of the same object gave its URL away first; [url] must then not
/// be given. Does nothing for a URL of a flow that can run more than once.
void giveUrl(Uri url) {
  final RunOnce? flow = _flowOf[url];
  if (flow == null) {
    return;
  }
  _flowOf[url] = null;
  flow._pending--;
  if (flow._given) {
    throw StateError(flow._message);
  }
  flow._given = true;
}

/// Tells the flow that built [url] that the run ended and no browser was given it: the loopback
/// server never answered the launch address with the redirect to it. The state, the nonce and
/// the challenge in [url] then never left this program, and the flow can run again.
void urlNeverGiven(Uri url) {
  final RunOnce? flow = _flowOf[url];
  if (flow == null) {
    return;
  }
  _flowOf[url] = null;
  flow._pending--;
}
