/// Where a `FirebaseAnalytics` keeps its state between runs: the client id, the user id, user properties,
/// default parameters, consent, the collection switch, the session and the queue of unsent events.
///
/// A store holds strings under keys. The client chooses the keys and prefixes each with the app name and the
/// measurement id, so several clients can share one store.
///
/// Two stores ship: [AnalyticsStore.memory], the default, which forgets everything when the program ends,
/// and `FileAnalyticsStore` of `package:firebase_analytics_dart/io.dart`, which keeps one file per key in a
/// directory. Implement this interface to keep the state anywhere else (a database, the browser's
/// `localStorage`, a Flutter preferences plugin).
///
/// **Use one store object for one storage.** Clients know of each other through the store object they were
/// given: two on the same object take turns (`client-in-use`), while two objects on the same
/// storage (two instances of your own store on one database, two isolates or two processes on one directory)
/// write over each other's queue and state, lose events, and can undo each other's `resetAnalyticsData`. An
/// event is still sent only under the client id it was logged under and with its own user's token.
/// `FileAnalyticsStore` answers the same object for the same directory within an isolate.
///
/// A store that fails does not throw into the client's methods, and it fails closed (decided 2026-12-25).
/// When the state cannot be read (the store throws, or the text is not valid), the read is tried once more.
/// When it fails again the state may hold an opt-out, so the client collects, sends and saves nothing, and
/// leaves the store as it is. `setAnalyticsCollectionEnabled`, `setConsent` and `resetAnalyticsData` each
/// read the state again and, when that works, carry on from the stored state. When it still fails, only a
/// choice of the user about collection writes over it: `setAnalyticsCollectionEnabled` with its value, and
/// `setConsent` with `analyticsStorage` or `resetAnalyticsData` with the collection switch off. Any other
/// `setConsent` changes nothing. So `read` must throw, and not answer null, for a value that exists but
/// cannot be read: null means there is none, a first run. A failed write keeps the state in memory and is
/// tried again with the next change. Both are reported to the client's `onWarning`.
abstract interface class AnalyticsStore {
  /// A store that keeps everything in memory.
  factory AnalyticsStore.memory() = _MemoryAnalyticsStore;

  /// The value stored under [key], or null when there is none.
  Future<String?> read(String key);

  /// Stores [value] under [key]; null removes the key.
  Future<void> write(String key, String? value);
}

final class _MemoryAnalyticsStore implements AnalyticsStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}
