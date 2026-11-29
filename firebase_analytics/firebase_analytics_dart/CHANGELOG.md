## Unreleased

- Added `AnalyticsErrorCode` and `FirebaseAnalyticsException.errorCode`, the typed form of `code`.
- `errorCode` is a new member of `FirebaseAnalyticsException`; a class that implements it must add it.
- Added `FirebaseAnalytics.test` for the HTTP client, clock and random hooks. The `clock` and `random` parameters on the main constructor are deprecated; `httpClient` stays supported there (a proxy or custom TLS).
- Added `copyWith` to `AnalyticsDevice` and `AnalyticsUserLocation`.

## 0.1.0-dev.1

Not released.

- The client core: `FirebaseAnalytics` with `logEvent`, `logScreenView` (as `page_view`), user id, user
  properties, default parameters, consent, the collection switch, `resetAnalyticsData`, `appInstanceId`,
  `sessionId`, `setAppActive`, `flush` and `close`.
- Validation of names, values and limits of the GA4 Measurement Protocol before an event is queued.
- Sessions and engagement time on every event; batches of up to 25 events and 130,000 bytes; retries with
  exponential backoff on network errors, 401, 403, 408, 429 and 5xx (any other 4xx drops the batch);
  events older than 72 hours dropped.
- Two transports: a relay that carries the App Check and ID tokens, and a direct one with the API secret.
- `AnalyticsStore.memory()` and `FileAnalyticsStore` (`io.dart`).
- `setExperimentProperties`, for integrations: the `firebase_exp_<id>` user properties of Remote Config's
  A/B testing hand-off, outside the rules of `setUserProperty`. Whether a web stream keeps them is not
  verified yet.
- `AnalyticsDevice` and `AnalyticsUserLocation`, sent only when passed to the constructor.
