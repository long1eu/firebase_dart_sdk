/// Unofficial pure-Dart client of Google Analytics for Firebase over the GA4 Measurement Protocol.
///
/// Start with [FirebaseAnalytics]. It sends to a GA4 web data stream through an [AnalyticsTransport]: a
/// relay you run (recommended for apps, since the API secret cannot be kept private on a user's machine),
/// Google directly with the secret (servers and internal tools), or, experimentally, the undocumented
/// protocol of gtag.js without a secret. File storage of the state and the queue is
/// in `package:firebase_analytics_dart/io.dart`.
library;

import 'src/firebase_analytics.dart';
import 'src/transport.dart';

export 'src/consent.dart' show ConsentState, ConsentStatus;
export 'src/device.dart'
    show AnalyticsDevice, AnalyticsUserLocation, DeviceCategory;
export 'src/event_user.dart' show AnalyticsEventUser;
export 'src/exception.dart' show AnalyticsErrorCode, FirebaseAnalyticsException;
export 'src/firebase_analytics.dart' show FirebaseAnalytics;
export 'src/limits.dart' show AnalyticsLimits;
export 'src/options.dart' show AnalyticsOptions;
export 'src/store.dart' show AnalyticsStore;
export 'src/transport.dart'
    show
        AnalyticsRegion,
        AnalyticsTransport,
        DirectTransport,
        GtagTransport,
        RelayTransport;
export 'src/warning.dart'
    show
        AnalyticsWarning,
        AnalyticsWarningHandler,
        EndpointRefused,
        EndpointUnavailable,
        EventNotEncoded,
        EventsExpired,
        EventsHeldForUser,
        IdTokenOfAnotherUser,
        IdTokenUnavailable,
        QueueOverflow,
        RequestFailed,
        RequestRejected,
        RequestTimedOut,
        SendingStopped,
        StoreReadFailed,
        StoreWriteFailed,
        StoredEventTooLarge,
        StoredEventsDropped,
        StoredItem,
        StoredStateField,
        StoredStateRepaired,
        UserUnreadable;
