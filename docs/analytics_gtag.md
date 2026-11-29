# Analytics: a gtag transport (plan)

A third, optional transport for `firebase_analytics_dart`, next to `relay` and `direct`. It sends events the
way gtag.js does from a web page: to `/g/collect`, with the public measurement id and no API secret. An app
can then report to Google Analytics without a relay and without shipping a secret.

**Status: planned, not built.** The protocol of gtag.js is not documented. A capture of real gtag.js traffic is
in (section 3, 2026-11-29); the transport is built from it in the next step (section 6).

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

## 5. Design, once the capture is in

- `AnalyticsTransport.gtag()`: no secret and no relay; the measurement id as for `direct`.
- The queue, the batching, the retries and the stores stay as they are. Only the encoding of a batch and the
  endpoint change, so the transport is a new encoder behind the existing sender.
- One class owns the wire format, as `ClientIdentity` owns the identifier today. The rest of the package
  does not know which transport is used.
- Tests compare the encoder's output with requests from the capture, with the identifiers replaced.
- The web build keeps working: on the web, the transport is still a plain `package:http` request.
- The README of the package lists the transport under "experimental", with section 2 of this page.

## 6. Order of work

1. This plan, the capture guide and the test page (this PR).
2. The capture, by the owner, and its results in section 3 and the test fixture (done, 2026-11-29).
3. The encoder and the transport, with tests from the capture, in one PR.
