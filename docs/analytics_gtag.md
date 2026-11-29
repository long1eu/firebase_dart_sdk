# Analytics: a gtag transport

A third, optional transport for `firebase_analytics_dart`, next to `relay` and `direct`. It sends events the
way gtag.js does from a web page: to `/g/collect`, with the public measurement id and no API secret. An app
can then report to Google Analytics without a relay and without shipping a secret.

**Status: built, experimental.** `AnalyticsTransport.gtag(measurementId:, region:)` sends events in the format of
section 3, which comes from one capture of real gtag.js traffic (2026-11-29). The protocol of gtag.js is not
documented; section 5 says what the transport sends, where it departs from gtag.js and what is still unknown.

## 1. Why

- The Measurement Protocol needs an `api_secret` on every request. A secret in an app is not a secret:
  compiling it into a binary hides nothing, since it can be read from the binary or from the traffic. So the
  client offers a relay ([analytics_spec.md](analytics_spec.md), section 5), which some users do not want to run.
- gtag.js reports from every web page with only the measurement id, which is public. A Dart client that speaks
  the same protocol needs no secret and no relay.
- The emulation of the Android SDK's own protocol was considered and rejected. It is binary and tied to the
  Firebase installation and the app instance id, it is likely to break with each SDK release, and it means
  emulating a closed SDK rather than a browser.

## 2. What it costs

- **Not documented.** Google can change `/g/collect` at any time and without notice. The transport is opt-in,
  marked experimental, and a change shows as missing data, not as an error: the endpoint answers 2xx to
  almost anything.
- **Web traffic.** As with the Measurement Protocol, the data lands in a web stream and shows as web traffic,
  not as an app.
- **Terms.** Whether a non-browser client may send this traffic under the Google Analytics terms is for each
  user to judge. The README of the transport says so.
- **No validation server.** `/debug/mp/collect` checks Measurement Protocol bodies only. The client keeps its
  own validation (protocol §9) and the limits of protocol §4 until a capture shows different ones.

## 3. What gtag.js sends

From one capture on 2026-11-29: Chrome 158 on macOS, gtag.js served with `gtm=45je6bi0h2v878657400…`. The
`gtm` value changed between two loads of the same page, so it identifies a build, not a protocol version. The
test page is [tool/gtag_capture.html](../tool/gtag_capture.html), and the stream is a test stream. The requests,
with their identifiers replaced, are in
[test/fixtures/gtag_capture.json](../firebase_analytics/firebase_analytics_dart/test/fixtures/gtag_capture.json)
of `firebase_analytics_dart`. The encoder's tests will compare against them. One capture is one browser on one
day, so every rule below holds for that capture and nothing more.

### The request

- `POST https://region1.google-analytics.com/g/collect?…`. The stream's data collection is in the EU region,
  and gtag.js used the regional host. GET was not used. The answer was `204` with an empty body, and
  `Access-Control-Allow-Origin` echoed the page's origin.
- The request has no cookie. The client id lives in the page's own first-party `_ga` cookie, and gtag.js copies it into
  `cid`.
- **One event:** everything is in the query string, and the body is empty (`content-length: 0`, no content
  type).
- **Several events:** the parameters they share are in the query string, with no `en`. The body holds one
  event per line, lines separated by `\r\n`, each line a URL-encoded `key=value&…` list. The content type is
  `text/plain;charset=UTF-8`.
- Headers are the browser's own: `User-Agent`, `sec-ch-ua*`, `Origin`, `Referer`. The client hints repeat
  in the query (below).

### Request-level parameters

| Parameter | Seen | Meaning |
|---|---|---|
| `v` | `2` | protocol version |
| `tid` | `G-…` | measurement id |
| `gtm` | `45je6…` | build of gtag.js |
| `_p` | 13-digit number | page-load id, new on each load of the page |
| `cid` | `<random>.<unix seconds>` | client id; the second part is the first visit |
| `sid` | unix seconds | session id: the start of the session; the same after a reload |
| `sct` | `1` | number of the session for this client |
| `seg` | `0` on the first hit, then `1` | the session counts as engaged |
| `_s` | `1`, `2`, … | number of the request within the page load, not of the event; `1` again after a reload |
| `dl`, `dt`, `dr` | page location, title, referrer | |
| `ul`, `sr` | `en-us`, `2560x1440` | language, screen |
| `uaa`, `uab`, `uafvl`, `uam`, `uamb`, `uap`, `uapv`, `uaw` | `arm`, `64`, brand list, …, `macOS`, `27.2.1`, `0` | the browser's client hints |
| `gcs`, `gcd`, `npa`, `dma`, `dma_cps`, `_eu`, `pscdl`, `gcu`, `gcut` | see "Consent" | consent and EEA flags |
| `frm`, `ngs`, `rcb`, `tag_exp`, `tfd` | | frame, Google signals, internal counters, experiments, ms since the page started |
| `uid` | `capture-user-1` | user id, on every request after `set user_id` |
| `cu` | `EUR` | currency, request-level even though it is an event parameter in gtag |
| `_c` | `1` | on `purchase` only |

### Event-level parameters (in the query for one event, on a body line for several)

| Parameter | Meaning |
|---|---|
| `en` | event name |
| `ep.<name>` | text parameter; `true` is sent as text (`ep.debug_mode=true`) |
| `epn.<name>` | numeric parameter (`epn.capture_number=42`, `epn.value=30`) |
| `up.<name>`, `upn.<name>` | user property, text and number. Sent with the next event only, not repeated on later requests |
| `_et` | engagement time in ms since the last event |
| `_ee` | `1` on every event the page logged (not on the `user_engagement` gtag.js added) |
| `_fv`, `_ss`, `_nsi` | `1` on the first page view of a new client: first visit, session start, new session id |
| `pr1`, `pr2`, … | items, one parameter each: `id<item_id>~nm<item_name>~pr<price>~qt<quantity>`, and a custom item parameter as `k0<key>~v0<value>` |

Of the purchase's parameters, `transaction_id` went as `ep.transaction_id` and `value` as `epn.value`.

### Batching

gtag.js held events for about five seconds and sent those that share the same request-level parameters in one
request. The first event and the five of step 2 went together (6 lines), as did steps 7 and 8 (2 lines).
Each of these flushed at once, in its own request: setting the user id and properties, a consent update, and
`purchase` (whose `cu` and `_c` are request-level).

### Consent

Default all granted: `gcs=G111`, `gcd=13t3t3t2t5l1`, `npa=0`, `dma_cps=a`. Denying `ad_user_data` and
`ad_personalization` gave `gcd=13t3t3u2u5l1`, `npa=1`, `dma_cps=-` on the next event. gtag.js also sent a
`user_engagement` with `gcu=1&gcut=3`. Granting them again gave `gcd=13t3t3v2v5l1`, `npa=0`. The letters of
`gcd` change per consent type (`t` default granted, `u` updated to denied, `v` updated to granted). The full
encoding is not derived from one capture.

### Limits and encoding

- A parameter of 150 characters was sent whole. Any truncation to 100 (protocol §4) happens on the server.
- `ăîșț € 日本` was sent as percent-encoded UTF-8.
- The page set `debug_mode: true` as an event parameter, and gtag.js sent `ep.debug_mode=true`, not `_dbg`.
  DebugView showed `capture_debug` (below), so the event parameter is enough to mark an event for it.

### What Google Analytics showed

Checked about ten minutes after the capture. The property also has other streams, so the totals cover more than
this page; the names are what matters.

- **Realtime** listed every event the page logged: `page_view`, `capture_event`, `capture_batch`,
  `capture_after_user`, `capture_after_deny`, `capture_after_grant`, `purchase`, `capture_debug` and
  `capture_long`. It also listed `user_engagement` and, though gtag.js never sent them by name,
  `first_visit` and `session_start`. Google Analytics derives those two from `_fv` and `_ss`, which the
  Measurement Protocol cannot do (protocol §6). `purchase` counted as a key event.
- **DebugView** showed `capture_debug` and no other event of the page.
- **User properties:** neither Realtime nor DebugView showed `capture_plan` or `capture_level`; DebugView listed
  only `non_personalized_ads`. Whether `up.*` reach the reports once they are registered as custom
  dimensions is open.

### Still open

- Whether user properties sent as `up.*`/`upn.*` reach the reports.
- The body limit and the number of lines per request: no scenario reached them.
- The answers to malformed requests.

## 4. The capture

The owner of the project captures the traffic. This repository sends nothing to Google Analytics endpoints.
The steps are in [tool/gtag_capture.md](../tool/gtag_capture.md): a local test page,
[tool/gtag_capture.html](../tool/gtag_capture.html), runs gtag.js against a test stream, with one button for
each scenario, and the browser's developer tools record the requests. The capture is saved outside the
repository, since it holds the measurement id and the client id.

The first capture was made on 2026-11-29; section 3 holds what it showed. A new capture, with the same page,
is the way to check the transport against a later gtag.js.

## 5. Design

### Shape

- `AnalyticsTransport.gtag(measurementId:, region:)`: no secret and no relay. The measurement id is the stream's
  `G-…` id; `FirebaseAnalytics` takes it from the transport when it is given no `measurementId` of its own, and
  throws an `ArgumentError` when it is given a different one. `region` picks the host as for `direct`:
  `www.google-analytics.com`, or `region1.google-analytics.com` for `AnalyticsRegion.eu`.
- The queue, the batching delay, the retries and the stores are those of the other transports. The client still
  chooses a batch as before (the oldest events that share a user context, at most 25 and 130,000 bytes of
  Measurement Protocol JSON) and hands it to the sender.
- One class, `GtagEncoder` (`lib/src/gtag_encoder.dart`), owns the wire format, as `ClientIdentity` owns the
  identifier. It turns a batch into one or more requests. When a batch needs several, each request's events leave
  the queue once it is delivered, and the first request that fails stops the rest, which stay queued.
- The answers are read as for the other transports: 2xx delivered; 401, 403, 408, 429 and 5xx kept and retried;
  any other 4xx dropped; redirects not followed. A gtag request carries no header of the client's own: no ID
  token, no App Check token, no `X-Firebase-GMPID`.
- The encoder uses `package:http` and `dart:convert` only, so the transport works on the web (dart2js and
  dart2wasm) as on the VM.

### What a request carries

- `POST https://<host>/g/collect?…`.
- In the query, for every request: `v=2`, `tid`, `_p` (a random 13-digit number, one per run of the client, as
  gtag.js makes one per page load), `_s` (the number of the request within the run, from 1; a retry is a new
  request), `gcs`, `npa`, `cid`, `sid`, `sct`, `seg`; `ul` and `sr` when the `device` passed to `FirebaseAnalytics`
  has a language (sent in lower case) or a screen resolution; `uid` when a user id is set; `cu` when the event has a
  `currency`.
- One event: its parameters go in the query too, and the body is empty, with no content type.
- Several events: the query holds what they share, without `en`; the body holds one line per event, joined by
  `\r\n`, each line `key=value&…` percent-encoded as UTF-8 (a space as `%20`), with the content type
  `text/plain;charset=UTF-8`. Events go in one request only when their whole query is the same, so an event with
  a `currency`, the first event of a session or an event of another session goes in a request of its own. A
  request keeps the caps of the Measurement Protocol, 25 events and a body under 130,000 bytes, as conservative
  limits: those of `/g/collect` are not known.
- Each event: `en`; a string or bool parameter as `ep.<name>` (a bool as `true` or `false`); a number as
  `epn.<name>`; `_et`, the engagement time in ms the client already counts; `_fv=1` on the first event of a new
  client, `_ss=1` and `_nsi=1` on the first event of a new session. `session_id` goes as `sid`,
  `engagement_time_msec` as `_et`, `currency` as `cu`. `transaction_id` and `value` need no rule: they are
  `ep.transaction_id` and `epn.value`.
- Items: `pr1`, `pr2`, … one per item, `id<item_id>~nm<item_name>~pr<price>~qt<quantity>` for the four fields the
  capture shows, then every other field, documented or custom, as a pair `k<i><key>~v<i><value>`, `i` counting
  from 0 within the item.
- Consent: `gcs=G1<ad_storage><analytics_storage>`, `1` granted or never set, `0` denied; `analytics_storage` is
  always `1`, since while it is denied the client queues and sends nothing, as for the other transports.
  `npa=1` while `ad_personalization` is denied, `npa=0` otherwise. The consent is the one in force when the event
  was logged.
- `debug_mode`: the client has no debug switch, so nothing is added. An event logged with the parameter
  `debug_mode: true` is sent as `ep.debug_mode=true`, which is what DebugView showed.
- Screens: `logScreenView` sends `page_view` with `page_title` and `page_location` as event parameters
  (`ep.page_title`, `ep.page_location`), as the other transports do. `dl`, `dt` and `dr` are never sent: the
  client has no page, and it does not invent a URL.

### Sessions

- The client keeps its own sessions (a new one after `sessionTimeout` without an event). The state now also counts
  the sessions of the client; `sct` is that number. A state stored before the count existed reads as one session
  when it holds a session and as none otherwise, so an existing installation is not taken for a new client.
  `resetAnalyticsData` sets the count back to none, so the next event is a first visit again.
- Each queued event keeps the number of its session and whether it started the session or the client, so an event
  sent in a later run still carries `_fv`, `_ss` and `_nsi`. An event queued by an earlier version has none of
  these and is sent without `sct`, as an event of an engaged session.
- `seg`: the client has no rule for an engaged session. A session counts as engaged from its second event:
  `seg=0` on the first event of a session, `seg=1` after.
- A new run of the client on the same store, within the session (the counterpart of a reload), keeps `cid`,
  `sid` and `sct`, sends no `_ss`, and starts `_s` again at 1 with a new `_p`.

### Where it departs from gtag.js

- **User properties on every request.** gtag.js sends `up.*` once, with the next event after they change. The
  encoder puts the current user properties on the first event of every request: the queue can drop or reorder
  events, so "once" could mean never, and the capture did not show them reaching the reports anyway (section 3).
- **`up.` only.** The client's user properties are strings, so it never sends `upn.`.
- **`seg`.** gtag.js still sent `seg=0` on its second request (the session was not engaged by its own rule yet);
  the client sends `seg=1` from the second event.
- **`_et` on the first event.** gtag.js sent none on its first page view; the client always counts at least 1 ms.
- **Not sent:** `gtm`, `tag_exp`, `rcb`, `frm`, `tfd`, `ngs`, `pscdl`, `uaa` to `uaw`, `dl`, `dt`, `dr` (browser
  state and gtag.js's own build and counters); `gcd`, `dma`, `dma_cps`, `_eu`, `gcu`, `gcut` (their encoding is not
  derived from one capture); `_ee`, which gtag.js put on every event a page logged, and `_c`, which it put on
  `purchase`, since their meaning is not known; the `user_engagement` events gtag.js adds by itself.
- **Device and location.** Only `ul` and `sr`, and only from a `device` passed to the client. The other device
  fields and `userLocation` have no parameter in the capture and are not sent.

### Still open for the next capture

- The codes of the documented item fields other than `item_id`, `item_name`, `price` and `quantity`
  (`affiliation`, `coupon`, `discount`, `index`, `item_brand`, `item_category` to `item_category5`,
  `item_list_id`, `item_list_name`, `item_variant`, `location_id`, `creative_name`, `creative_slot`,
  `promotion_id`, `promotion_name`). Until then they go as `k<i>`/`v<i>` pairs.
- How a `~` inside an item value is escaped. The encoder leaves the character out.
- Whether `_ee` or `_c` change what Google Analytics reports.
- The longest URL `/g/collect` accepts: a single event goes whole in the query, so an event with many long values
  or items makes a long URL. A refusal with a 4xx drops it, as for any other refused request.
- The limits of a body, and whether user properties sent as `up.*` reach the reports (section 3).

## 6. Order of work

1. This plan, the capture guide and the test page (this PR).
2. The capture, by the owner, and its results in section 3 and the test fixture (done, 2026-11-29).
3. The encoder and the transport, with tests from the capture, in one PR (done): `GtagEncoder`,
   `AnalyticsTransport.gtag`, and `test/gtag_test.dart` and `test/gtag_fixture_test.dart` of the package.
