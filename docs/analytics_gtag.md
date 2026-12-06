# Analytics: a gtag transport

The experimental transport of `firebase_analytics_dart` for apps in users' hands; `relay` is for who wants App Check
or sign-in in front, and `direct` is for servers. The gtag transport sends events the
way gtag.js does from a web page: to `/g/collect`, with the public measurement id and no API secret. An app
can then report to Google Analytics without a relay and without shipping a secret.

**Status: built, experimental.** `AnalyticsTransport.gtag(measurementId:, region:)` sends events in the format of
section 3, which comes from one capture of real gtag.js traffic (2026-11-29). The protocol of gtag.js is not
documented; section 5 says what the transport sends, where it departs from gtag.js and what is still unknown.

## 1. Why

- The Measurement Protocol needs an `api_secret` on every request. A secret in an app is not a secret:
  compiling it into a binary hides nothing, since it can be read from the binary or from the traffic. So the
  client offers a relay ([analytics_spec.md](analytics_spec.md), section 5), which an app need not run.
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
| `seg` | `0` on the first two requests, then `1` | the session counts as engaged; it turned `1` when the events' `_et` added up to about 11 s, and stayed `1` after a reload |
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
`user_engagement` with `gcu=1&gcut=3`. Granting them again gave `gcd=13t3t3v2v5l1`, `npa=0`, `dma_cps=a`.

A second capture, of a page whose defaults deny `ad_storage`, `ad_user_data` and `ad_personalization` and grant
`analytics_storage`, gave `gcd=13p3t3p2p5l1` and `dma_cps=-`. Together they give the form of `gcd`:
`13<ad_storage>3<analytics_storage>3<ad_user_data>2<ad_personalization>5l1`, one letter per consent type: `t`
granted by default, `p` denied by default, `u` updated to denied, `v` updated to granted. `dma_cps` was `a` while
`ad_user_data` and `ad_personalization` were both granted, `-` otherwise. What `dma`, `_eu` and the fixed
characters of `gcd` (`1`, `3`, `2`, `5l1`) mean is not derived.

Both pages set a default for all four types, so neither capture shows a type that was never set: `t` was seen only
as "granted by default". What gtag.js writes for a type without a default, and for an update of a type that had
no default, is not captured. The `l` of the fixed tail `5l1` stands in the place of a fifth type and may be
gtag.js's letter for one not set; that too is a guess. The test page takes `?consent=none` (no default at all) and
`?consent=update-only` (no default, then an update) for the capture that will tell.

The second capture is kept as this paragraph only: its requests are not in the test fixture.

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

Events sent from a cloud data centre (a CI runner, a server) are accepted with HTTP 204 and then dropped by GA4:
nothing shows in Realtime, DebugView or the reports, while the same requests from a home connection show (2026-12-06,
[analytics_protocol.md](analytics_protocol.md), section 5). Use the gtag transport in apps on users' machines;
from servers or CI use the Measurement Protocol (`direct` or `relay`).

### Still open

- Whether user properties sent as `up.*`/`upn.*` reach the reports.
- The body limit and the number of lines per request: no scenario reached them.
- The answers to malformed requests.

### What the Firebase JavaScript SDK adds

A second capture, on 2026-12-06, ran the Firebase JavaScript SDK 12.8.0 and 13.4.0 (`firebase/analytics` and
`firebase/remote-config` from `www.gstatic.com/firebasejs/`) in headless Chrome, for a user in a Remote Config
experiment: the capture script answered every Firebase endpoint itself (Installations, the Analytics web config,
the Remote Config fetch with `experimentDescriptions` `[{experimentId: "_exp_42", variantId: "1"}]`) and blocked
every `/g/collect` request, so nothing reached Google. The requests are in
`firebase_analytics/firebase_analytics_dart/test/fixtures/gtag_firebase_capture.json`. Besides what gtag.js sends
alone, both versions sent:

| Parameter | Where | Value |
| --- | --- | --- |
| `_fid` | the query of every request, just before `cid` | the FID, the same as the Remote Config fetch's `app_instance_id` (from `firebase_id` in the SDK's `gtag('config')`) |
| `ep.origin` | every event | `firebase` (from `origin: 'firebase'` in the same `config`) |
| `up.firebase_exp_42` | the first event after activation, `set_firebase_experiment_state` | `1`, the variant id |

The gtag encoder sends `ep.origin=firebase` on every event, and `_fid` when the transport is given
`firebaseInstallationId`. The Remote Config fetch body of the JavaScript SDK has the same fields as ours, with
`sdk_version` its own version and each custom signal value as a string (`{"abt_linux_demo": "1"}`).

That page set no consent default: it sent `gcd=13l3l3l2l1l1` and `npa=1`, which bears on the open question of the
letter of a type never set (section 5). The encoder is unchanged on that point.

## 4. The capture

The owner of the project captures the traffic. This repository sends nothing to Google Analytics endpoints.
The steps are in [tool/gtag_capture.md](../tool/gtag_capture.md): a local test page,
[tool/gtag_capture.html](../tool/gtag_capture.html), runs gtag.js against a test stream, with one button for
each scenario, and the browser's developer tools record the requests. The capture is saved outside the
repository, since it holds the measurement id and the client id.

The first capture was made on 2026-11-29; section 3 holds what it showed. A new capture, with the same page,
is the way to check the transport against a later gtag.js.

By default the page sets a consent default with all four types granted, as in that capture. `&consent=none`
leaves out the `gtag('consent', 'default', …)` call, and `&consent=update-only` leaves it out and adds two steps
that update the consent, to granted and then to denied, with an event after each. They are for the open question
of the letter `gcd` uses for a type never set (section 5).

## 5. Design

### Shape

- `AnalyticsTransport.gtag(measurementId:, region:)`: no secret and no relay. The measurement id is the stream's
  `G-…` id; `FirebaseAnalytics` takes it from the transport when it is given no `measurementId` of its own, and
  throws an `ArgumentError` when it is given a different one. `region` picks the host as for `direct`:
  `www.google-analytics.com`, or `region1.google-analytics.com` for `AnalyticsRegion.eu`.
- The queue, the batching delay, the retries and the stores are those of the other transports. The client still
  chooses a batch as before (the oldest events that share a user context, at most 25 and 128,000 bytes of
  Measurement Protocol JSON) and hands it to the sender.
- One class, `GtagEncoder` (`lib/src/gtag_encoder.dart`), owns the wire format, as `ClientIdentity` owns the
  identifier. It turns a batch into one or more requests. When a batch needs several, each request's events leave
  the queue once it is delivered, and the first request that fails stops the rest, which stay queued. When the
  encoder throws (no input is known to make it), the batch's events are encoded one at a time: an event that
  throws again is dropped with an `EventNotEncoded` warning, which names the event and the type of the error and
  nothing else, and the others are sent. So one event cannot hold back the queue until it expires.
- The answers are read as for the other transports: 2xx delivered; 401, 403, 408, 429 and 5xx kept and retried;
  any other 4xx dropped; redirects not followed. A gtag request carries no header of the client's own: no ID
  token, no App Check token, no `X-Firebase-GMPID`.
- The encoder uses `package:http` and `dart:convert` only, so the transport works on the web (dart2js and
  dart2wasm) as on the VM.

### What a request carries

- `POST https://<host>/g/collect?…`.
- In the query, for every request: `v=2`, `tid`, `_p` (a random 13-digit number, one per run of the client, as
  gtag.js makes one per page load), `_s` (the number of the request within the run, from 1; a retry is a new
  request), `gcs`, `gcd`, `npa`, `dma_cps`, `cid`, `sid`, `sct`, `seg`; `ul` and `sr` when the `device` passed to
  `FirebaseAnalytics` has a language (sent in lower case) or a screen resolution; `uid` when a user id is set; `cu`
  when the event has a `currency`; `_c=1` on `purchase`, as gtag.js sent it.
- One event: its parameters go in the query too, and the body is empty, with no content type. When that query
  would pass 8,000 bytes (a purchase with many items, say), the event goes in the form of several events instead:
  the shared parameters in the query without `en`, the event as one body line, `text/plain;charset=UTF-8`. The
  capture shows that form for several events only; a body of one line is the same format applied to one event,
  not something gtag.js was seen to send. 8,000 bytes is the client's choice, below the 8 KiB that common servers
  and proxies accept; the longest URL `/g/collect` accepts is not known.
- Several events: the query holds what they share, without `en`; the body holds one line per event, joined by
  `\r\n`, each line `key=value&…` percent-encoded as UTF-8 (a space as `%20`), with the content type
  `text/plain;charset=UTF-8`. Events go in one request only when their whole query is the same, so an event with
  a `currency`, the first event of a session or an event of another session goes in a request of its own. A
  request keeps the caps of the Measurement Protocol, 25 events and a body under 128,000 bytes, as conservative
  limits: those of `/g/collect` are not known. The byte cap is on the body as sent, after percent-encoding, which
  makes non-ASCII text up to three times its UTF-8 size, so a batch the client chose by its JSON size can take
  more requests. An event whose own line reaches the cap fits no request: it is dropped with a
  `StoredEventTooLarge` warning, as an event too large for the JSON of a request is.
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
  `gcd=13<ad_storage>3<analytics_storage>3<ad_user_data>2<ad_personalization>5l1` (section 3). The client has no
  default distinct from an update (`setConsent` is the only way to set a consent), so set to granted a type is
  `v`, set to denied `u`; `p` is never sent. A type never set is `t`, and that is an inference: `t` was only
  captured as "granted by default", no capture shows a page without a default, and `l` (seen only in the fixed
  tail) may be gtag.js's letter for a type not set. The wire letter stays `t` until a capture shows otherwise
  (section 4); an unset type also counts as granted in `gcs` and `dma_cps`. `npa=1` while
  `ad_personalization` is denied, `npa=0` otherwise. `dma_cps=a` while `ad_user_data` and `ad_personalization` are
  both granted or never set, `dma_cps=-` otherwise. `dma` and `_eu` are not sent: they say whether the user is in
  the EEA, which the client does not know.
- Whose consent: `ad_storage`, `ad_user_data` and `ad_personalization` are those in force when the event was
  logged, kept with the event. `analytics_storage` is the one in force when the batch is built (granted or never
  set; while it is denied nothing is sent). An event queued by a version before the gtag transport did not keep
  its `ad_storage`; it is sent with the `ad_storage` in force when the batch is built, so a denial made since
  holds. So is an event queued by the first version of the gtag transport while `ad_storage` was never set: that
  version left the field out of the stored event instead of storing it as not set, so the event reads as one that did
  not record it. A stored `ad_storage` that cannot be read is treated the same way.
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
- Each queued event keeps the number of its session, whether it started the session or the client, and whether
  the session was engaged, so an event sent in a later run still carries `_fv`, `_ss`, `_nsi` and its `seg`. An
  event queued by an earlier version has none of these and is sent without `sct`, as an event of an engaged
  session. So is a stored event whose session facts cannot be read: it is still sent.
- `seg` approximates the engaged session of Google Analytics 4: a session is engaged once its engagement time
  (the `_et` of its events) reaches 10 seconds, once it has a second `page_view` or `screen_view`, or once it has
  a key event. The client knows one key event, `purchase`, the only one Google Analytics marked in the capture;
  the key events a property marks for itself are not known to it. The event that makes the session engaged
  carries `seg=1`, as in the capture. Of the engagement the first event of a session carries in `_et`, only the
  part since the client was created or the app last became active (`setAppActive(true)`) counts towards the new
  session, and only when that came after the previous event: that is the engagement of a session that resumed.
  The rest was spent in the session that ended, and an app active all through the gap counts none of it. The state keeps how far the session has come, so a new run
  within the session goes on from there; a state written before the rule existed reads as not known, and the rest
  of that session is sent as engaged, as before.
- **No event time.** `/g/collect` has no parameter for the time of an event, so Google Analytics records an event
  when it arrives. An event that waits in the queue (offline, or retried after a failure, for up to about 72 hours,
  after which events are dropped) is recorded at its arrival, under the session it was logged in (`sid`, `sct`),
  not at the time it was logged. The Measurement Protocol transports send `timestamp_micros`; this one cannot.
- A new run of the client on the same store, within the session (the counterpart of a reload), keeps `cid`,
  `sid` and `sct`, sends no `_ss`, and starts `_s` again at 1 with a new `_p`.

### Where it departs from gtag.js

- **User properties on every request.** gtag.js sends `up.*` once, with the next event after they change. The
  encoder puts the current user properties on the first event of every request: the queue can drop or reorder
  events, so "once" could mean never, and the capture did not show them reaching the reports anyway (section 3).
- **`up.` only.** The client's user properties are strings, so it never sends `upn.`.
- **`seg`.** The client's rule is an approximation (above); gtag.js follows the property's own key events.
- **`_et` on the first event.** gtag.js sent none on its first page view; the client always counts at least 1 ms.
- **Not sent:** `gtm`, `tag_exp`, `rcb`, `frm`, `tfd`, `ngs`, `pscdl`, `uaa` to `uaw`, `dl`, `dt`, `dr` (browser
  state and gtag.js's own build and counters); `dma` and `_eu` (the EEA flags); `gcu` and `gcut`, which gtag.js
  sent on its own `user_engagement` after a consent update; `_ee`, which gtag.js put on every event a page logged,
  since its meaning is not known; the `user_engagement` events gtag.js adds by itself.
- **Device and location.** Only `ul` and `sr`, and only from a `device` passed to the client. The other device
  fields and `userLocation` have no parameter in the capture and are not sent.
- **The device talks to Google.** A request goes from the device straight to Google, so Google sees the device's
  IP address and its `User-Agent`, as it does for a web page; a relay hides both. The client sets no `User-Agent`
  of its own. In a browser it is the browser's; on the VM it is the default of `dart:io`
  (`Dart/<version> (dart:io)`), which Google Analytics may filter out as a bot. Whether it does is not known.

### Still open for the next capture

- The codes of the documented item fields other than `item_id`, `item_name`, `price` and `quantity`
  (`affiliation`, `coupon`, `discount`, `index`, `item_brand`, `item_category` to `item_category5`,
  `item_list_id`, `item_list_name`, `item_variant`, `location_id`, `creative_name`, `creative_slot`,
  `promotion_id`, `promotion_name`). Until then they go as `k<i>`/`v<i>` pairs.
- How a `~` inside an item value is escaped. The encoder leaves the character out.
- Whether `_ee` or `_c` change what Google Analytics reports.
- The longest URL `/g/collect` accepts, and whether it takes one event as a body of one line (section 5 uses one
  above 8,000 bytes of query).
- Whether Google Analytics filters the VM's default `User-Agent` as a bot.
- The `gcd` letter of a consent type that was never set, and of a type updated without a default
  (`tool/gtag_capture.html?consent=none` and `?consent=update-only`). The client sends `t` for a type never set,
  an inference (above); `l` in the fixed tail may be the letter for it.
- `dma_cps` with only `ad_storage` denied: no capture covers it. The client sends `a`, since `dma_cps` follows
  `ad_user_data` and `ad_personalization` only.
- The second capture (`gcd=13p3t3p2p5l1`, section 3) exists only as prose; its requests are not in the fixture.

Known and left as they are:

- An event whose `ad_storage` is not known (queued before the gtag transport, or by its first version with
  `ad_storage` never set) takes the `ad_storage` in force when it is sent, so a grant made after it was logged
  applies to it too.
- The limits of a body, and whether user properties sent as `up.*` reach the reports (section 3).

## 6. Order of work

1. This plan, the capture guide and the test page (this PR).
2. The capture, by the owner, and its results in section 3 and the test fixture (done, 2026-11-29).
3. The encoder and the transport, with tests from the capture, in one PR (done): `GtagEncoder`,
   `AnalyticsTransport.gtag`, and `test/gtag_test.dart` and `test/gtag_fixture_test.dart` of the package.
