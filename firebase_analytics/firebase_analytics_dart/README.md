# firebase_analytics_dart

An unofficial pure-Dart client of Google Analytics for Firebase, over the GA4 Measurement Protocol or, from an app
in users' hands, the protocol of gtag.js. It is
meant for programs the official SDKs do not cover: Windows and Linux desktop apps, command-line tools and Dart
servers.

**Status: in development, not published.** Google's documentation says a web event is valid only with a
`client_id` that gtag.js has already used, and this client makes its own. Such events were seen in Realtime;
whether they reach the standard reports is not checked yet, and the package will not be released unless they do. The plan is in [docs/analytics_spec.md](../../docs/analytics_spec.md), the wire facts with their sources
in [docs/analytics_protocol.md](../../docs/analytics_protocol.md), and the comparison with the official SDKs in
[docs/analytics_parity.md](../../docs/analytics_parity.md).

The [Analytics guide](../../docs/guides/analytics.md) covers setup, delivery and errors.

On Android, iOS, macOS and the web, use FlutterFire's `firebase_analytics`. It collects automatic events,
install attribution and device data that the Measurement Protocol cannot produce.

## Use

```dart
import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

Future<void> main() async {
  final FirebaseApp app = await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: 'my-api-key',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
      measurementId: 'G-XXXXXXXXXX',
    ),
  );
  final FirebaseAnalytics analytics = FirebaseAnalytics(
    app,
    transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
  );
  await analytics.logEvent(name: 'level_up', parameters: <String, Object>{'level': 3});
  await analytics.close();
}
```

## What to know first

- **The transport.** An app in users' hands uses `AnalyticsTransport.gtag(measurementId: …)`, which is
  **experimental** (below): an undocumented endpoint and a format taken from one capture, without a secret. The size
  limits in [docs/analytics_protocol.md](../../docs/analytics_protocol.md) were measured on the Measurement Protocol's validation server, not on gtag.
  Anyone with the
  public measurement id can send events, as to any web site. `AnalyticsTransport.direct(apiSecret: …)` is for
  servers: each Measurement Protocol request needs an API secret of the data stream, which anyone can extract from
  a program shipped to users. `AnalyticsTransport.relay(url)` is for who wants App Check or sign-in in front:
  events go to a server you run, which checks the tokens, adds the secret and forwards the body to Google.
- **A web stream.** Events go to a GA4 web data stream and show as web traffic. App streams need an app
  instance id that only the native SDKs can produce.
- **Invalid events throw** a `FirebaseAnalyticsException`, where the native SDKs drop them silently. The
  protocol accepts invalid data without an error and never reports it.
- **No automatic events.** `first_open`, `session_start` and screen tracking are reserved by the protocol.
  Sessions are carried by `session_id` and `engagement_time_msec` on every event, and `logScreenView` sends
  `page_view`.
- **No device block by default, and no location is guessed.** Strict validation refused a `device` block
  without `model` and `browser`, which a program cannot read; pass a complete `device` if you can fill it,
  and `userLocation` to report a location.
- **State** (client id, user id, user properties, default parameters, consent, the collection switch and
  unsent events) lives in an `AnalyticsStore`: memory by default, or `FileAnalyticsStore` from
  `package:firebase_analytics_dart/io.dart`. A state that cannot be read may hold an opt-out, so the client
  then collects nothing until the collection switch, consent or a reset is set again.
- **At least once.** A request that times out may still have arrived, and its events are sent again: the
  Measurement Protocol cannot recognise a repeated request.

## Experimental: the gtag transport

`AnalyticsTransport.gtag` sends events the way gtag.js does from a web page: to `/g/collect`, with the public
measurement id and no API secret, so an app needs neither a relay nor a secret. Tried on 2026-12-01 with client ids the client made: the events of three
users, with `first_visit` and `session_start`, were seen in Realtime. The standard reports were not checked yet.

```dart
final FirebaseAnalytics gtag = FirebaseAnalytics(
  app,
  transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
);
await gtag.logEvent(name: 'level_up', parameters: <String, Object>{'level': 3});
```

What it costs:

- **Not documented.** Google can change `/g/collect` at any time and without notice. A change shows as missing
  data, not as an error: the endpoint answers 2xx to almost anything.
- **Anyone can send.** The measurement id is public: whoever has it can send events, as to any web site.
- **Web traffic.** As with the other transports, the events land in a web stream and show as web traffic.
- **Terms.** Whether a program other than a browser may send this traffic under the Google Analytics terms is for
  you to judge.
- **No validation server.** The client checks events against the Measurement Protocol's limits; nothing on
  Google's side checks this encoding. The size limits in docs/analytics_protocol.md were measured on the Measurement
  Protocol's validation server, not on gtag.
- **The device talks to Google.** Each request goes from the device to Google, so Google sees its IP address
  and its `User-Agent`, as for a web page; a relay hides both. On the VM the `User-Agent` is the default of
  `dart:io` (`Dart/<version> (dart:io)`), which Google Analytics may filter out as a bot: whether it does is
  not known.
- **No event time.** A request carries no time: an event that waits in the queue or is retried is recorded
  when it arrives.

The format comes from one capture of gtag.js traffic. What the transport sends, where it departs from gtag.js and
what is still unknown are in [docs/analytics_gtag.md](../../docs/analytics_gtag.md).
