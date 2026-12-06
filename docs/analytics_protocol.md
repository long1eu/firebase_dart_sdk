# Analytics: the Measurement Protocol, as documented

The wire facts that `firebase_analytics_dart` relies on, taken from Google's documentation of the GA4
Measurement Protocol. [analytics_spec.md](analytics_spec.md) marks each fact it needs with **(measure)**, and
this document answers each one with a source and the date the source was last updated. No request was sent to
any Google Analytics endpoint to write it. Where the documentation leaves a question open, this document
says so, and the production verification kit (spec section 10, step 6) is where it gets answered.

## Sources

All pages were read on 2026-11-28, in both the "gtag.js" (web stream) and "Firebase" (app stream) variants
where the page has the switch (`?client_type=gtag` and `?client_type=firebase`).

| Short name | Page | Last updated |
|---|---|---|
| [REF] | [Measurement Protocol reference](https://developers.google.com/analytics/devguides/collection/protocol/ga4/reference?client_type=gtag) | 2026-11-10 |
| [SEND] | [Send Measurement Protocol events](https://developers.google.com/analytics/devguides/collection/protocol/ga4/sending-events?client_type=gtag) | 2026-11-10 |
| [VALIDATE] | [Validate events](https://developers.google.com/analytics/devguides/collection/protocol/ga4/validating-events?client_type=gtag) | 2026-11-10 |
| [VERIFY] | [Verify implementation](https://developers.google.com/analytics/devguides/collection/protocol/ga4/verify-implementation?client_type=gtag) | 2026-06-15 |
| [LIMITS] | [Event collection limits](https://support.google.com/analytics/answer/9267744) (Analytics Help) | no date shown |
| [AUTO] | [Automatically collected events](https://support.google.com/analytics/answer/9234069) (Analytics Help) | no date shown |
| [EVENTS] | [Recommended events reference](https://developers.google.com/analytics/devguides/collection/ga4/reference/events) | not recorded |
| [ANDROID] | [`FirebaseAnalytics` Android reference](https://firebase.google.com/docs/reference/android/com/google/firebase/analytics/FirebaseAnalytics) | 2026-07-08 |

The Analytics Help pages do not show a last-updated date; for those the read date is the only date.

## 1. Endpoints

| Use | URL | Source |
|---|---|---|
| Collect | `https://www.google-analytics.com/mp/collect` | [REF] |
| Collect, EU | `https://region1.google-analytics.com/mp/collect` ("if you want your data to be collected in the EU") | [REF] |
| Validation | the same hosts with the path `/debug/mp/collect`; "all other request fields are the same" | [VALIDATE] |

- Method `POST` only, over HTTPS, with `Content-Type: application/json` [REF], [SEND].
- Query parameters, web stream: `api_secret` (required; "private to your organization", created under
  Admin > Data Streams > the stream > Measurement Protocol) and `measurement_id` (the `G-…` id of the
  stream) [REF].
- Query parameters, app stream: `api_secret` and `firebase_app_id` [REF, Firebase variant].
- **Responses.** "The Measurement Protocol returns a 2xx status code if the HTTP request is received. The
  Measurement Protocol doesn't return an error code if the payload is malformed, or if the data is incorrect
  or not processed by Google Analytics." The page adds: "If you don't get a 2xx status code, correct any
  errors in your HTTP request. Don't retry the same request." [REF]
- **Rate.** At most 100 million non-conversion requests per hour per property; past that, the protocol
  "silently ignores" non-conversion requests for the rest of the hour [SEND].

**Decision (transport).** 2xx means delivered. Other 4xx responses are not retried: they are the case the
documentation describes, and the batch is dropped with a logged warning. Network errors, 5xx and 429 are
retried with backoff, as the spec says: the documentation's "don't retry" is about a request the server
refused, and a dropped connection or an overloaded server says nothing about the request.

## 2. Validation server

From [VALIDATE]:

- Events sent there "don't show up in reports".
- It does **not** check `api_secret` or `measurement_id` (or `firebase_app_id`). A green validation run
  proves the body, not the credentials.
- Response: `{"validationMessages": [{"fieldPath": …, "description": …, "validationCode": …}]}`, an empty
  array when the body is valid.
- `validationCode` is one of `VALUE_INVALID`, `VALUE_REQUIRED`, `NAME_INVALID`, `NAME_RESERVED`,
  `VALUE_OUT_OF_BOUNDS`, `EXCEEDED_MAX_ENTITIES`, `NAME_DUPLICATED`.
- The page's examples send `validation_behavior: "ENFORCE_RECOMMENDATIONS"`.

DebugView is not fed by the validation server. To see events there, send them to `/mp/collect` with
`"debug_mode": true` (or `1`) and a positive `engagement_time_msec` in the event's `params` [VERIFY]. The
production kit does both: the validation server first, then DebugView.

## 3. Request body

"The size of the JSON POST body must be less than 130kB" [REF]; "the post body must be smaller than 130kB"
[SEND]. The documentation does not say whether kB means 1,000 or 1,024 bytes.

| Field | Type | What the documentation says | Source |
|---|---|---|---|
| `client_id` | string | Required for a web stream. "Identifier for a user instance of a web client." Accepted formats: **recommended**, "two positive numbers, joined by a period"; or the full value of the client ID cookie. | [REF] |
| `app_instance_id` | string | Required for an app stream instead of `client_id`. "Must be retrieved using the Firebase SDK" (`getAppInstanceId()`, `appInstanceID()`, `GetAnalyticsInstanceId()`). No format is documented. | [REF, Firebase] |
| `user_id` | string | Optional. "Can include only utf-8 characters." | [REF] |
| `timestamp_micros` | number | Optional. Unix time in microseconds; set only for events in the past. Overridden by a user property's or an event's own timestamp. | [REF] |
| `user_properties` | object | Optional. Up to 25 per request; each is `{"value": …}`, with an optional `timestamp_micros`. | [REF], [SEND] |
| `user_data` | object | Optional. User-provided data (hashed email and phone). | [REF] |
| `consent` | object | Optional. Section 6. | [REF] |
| `non_personalized_ads` | boolean | Deprecated in favour of `consent.ad_personalization`. | [REF] |
| `user_location` | object | Optional. Section 7. | [REF] |
| `ip_override` | string | Optional. An IP address to derive geography from. Ignored when `user_location` is present. | [REF] |
| `device` | object | Optional. Section 7. | [REF] |
| `user_agent` | string | Optional, **web variant only**. Used to derive device data; ignored when `device` is present. | [REF, gtag] |
| `validation_behavior` | string | `RELAXED` (default) or `ENFORCE_RECOMMENDATIONS`. | [REF] |
| `events[]` | array | Required. Up to 25 per request. | [REF] |
| `events[].name` | string | Required. 40 characters or fewer. | [REF] |
| `events[].params` | object | Optional. Up to 25 per event. | [REF] |
| `events[].timestamp_micros` | number | The event's own time; also listed as a common event parameter. | [SEND], [REF] |

**Timestamps** [SEND]. Precedence: the event's or user property's `timestamp_micros`, then the request's,
then the time the server receives the request. Events and user properties "can be backdated up to 72 hours".
An older timestamp is clamped to 72 hours ago under `RELAXED` and rejected under
`ENFORCE_RECOMMENDATIONS`. Events meant to be joined with events from the SDK or gtag.js "should be received
by Google Analytics within 48 hours".

**`validation_behavior`** [REF]. `RELAXED` "only rejects requests that are malformed … but it ignores
parameters that exceed limits". `ENFORCE_RECOMMENDATIONS` rejects event and item parameters of the wrong type
or over the limits. Google recommends the strict mode for validation and no `validation_behavior` field in
production.

**Decisions (body).**

- Each event carries its own `timestamp_micros`, the time `logEvent` was called. The request-level field is
  not sent. This replaces the spec's "for each request": one batch holds events logged at different times.
- Queued events older than 72 hours are dropped instead of being sent and silently re-dated.
- The client sends no `validation_behavior` in production. The kit sends `ENFORCE_RECOMMENDATIONS` to the
  validation server.
- A batch is cut at 25 events or at 128,000 bytes of UTF-8 JSON, whichever comes first. 128,000 is below
  the 128,084 bytes the validation server accepted (the docs say "130kB"). Strict validation refused bodies of exactly 130,000 and 133,120 bytes
  (2026-11-29, run 6txypr) and of 129,999 (2026-11-30, run um4u3n). The largest the
  validation server accepted was 128,084 bytes, with one ASCII body shape (section 10, question 5). The
  client's cap is just below that.
- `user_data`, `ip_override` and `non_personalized_ads` are not sent.

## 4. Names and limits

From [SEND] "Limitations" and [REF], unless marked otherwise.

| Limit | Value | Constant |
|---|---|---|
| Events per request | 25 | `maxEventsPerRequest` |
| Body size | under 130 kB | `maxBodyBytes = 128000` |
| Parameters per event | 25 | `ProtocolLimits.maxParametersPerRequestEvent`; `AnalyticsLimits.maxParametersPerEvent` is 23, the two the client adds taken off |
| User properties per request | 25 ([SEND] says "per event", [REF] "per request"; the body carries them per request) | `maxUserProperties` |
| Event name | 40 characters; letters, digits and underscores; starts with a letter | `maxEventNameLength` |
| Parameter name, item parameters included | 40 characters; same character rule | `maxParameterNameLength` |
| Parameter value, item parameter values included | 100 characters (500 on a GA4 360 property) | `maxParameterValueLength` |
| User property name | 24 characters | `maxUserPropertyNameLength` |
| User property value | 36 characters | `maxUserPropertyValueLength` |
| Custom parameters per item | 10 | `maxCustomItemParameters` |
| User ID | 256 characters [LIMITS] | `maxUserIdLength` |
| Backdating | 72 hours | `maxEventAge` |

The documentation does not state the character rule for user property names. The client applies the
event-name rule to them as well: the Android SDK documents "1 to 24 alphanumeric characters or underscores"
that "must start with an alphabetic character" [ANDROID].

**Where the pages disagree.**

1. **Custom item parameters:** 10 in [SEND], "up to 27 item-level custom parameters" in [LIMITS]. The client
   enforces 10, the Measurement Protocol's own figure.
2. **Long page parameters:** [LIMITS] allows `page_title` 300, `page_referrer` 420 and `page_location` 1,000
   characters, for tag and SDK collection. [SEND] gives 100 for every parameter value and does not list
   exceptions. The client enforces 100 everywhere. Strict validation accepted a `page_location` of 101
   characters and refused one of 300, with a stated maximum of 256 (2026-11-29 and 2026-11-30, runs 6txypr
   and um4u3n; section 10, question 3). The exception is not in the client yet.
3. **How characters are counted:** [LIMITS] says "the encoded URL character length is used when counting
   character limits", and the limits are the same for single-width and double-width scripts. Whether that
   applies to the JSON body of the Measurement Protocol is not said. The client counts the length of
   `Uri.encodeComponent(value)`, the stricter reading: an ASCII name counts the same either way, and a
   non-ASCII value is never sent longer than either reading allows. Strict validation refused 100 × `ă`
   (2026-11-29, run 6txypr; section 10, question 4), so the server does not count code points either.
   It accepted 50 × `ă` (2026-11-30, run um4u3n), which fits UTF-8 bytes and rules out the encoded form: the
   client's rule is stricter than the server's.

**Items per event.** No page gives a maximum number of `items`. The body limit bounds it.

**Values.** [REF] types `session_id` as "number or string" and `engagement_time_msec` as number. Parameter
value types in general are not specified beyond the recommended events, whose tables use string and number.
The client sends strings and numbers and maps `bool` to `0` or `1`, as the spec says.

### Reserved names

Event names that "are reserved and can't be used" [REF], the same list in both variants:

```
ad_activeview ad_click ad_exposure ad_query ad_reward adunit_exposure app_clear_data
app_exception app_install app_remove app_store_refund app_update app_upgrade
dynamic_link_app_open dynamic_link_app_update dynamic_link_first_open error firebase_campaign
firebase_in_app_message_action firebase_in_app_message_dismiss firebase_in_app_message_impression
first_open first_visit notification_dismiss notification_foreground notification_open
notification_receive notification_send os_update session_start user_engagement
```

"In addition, `ad_impression`, `in_app_purchase` and `screen_view` events are only allowed for App streams"
[REF]. The client targets a web stream (section 5), so for it these three are reserved too.

- Reserved parameter name: `firebase_conversion`. Parameter names cannot begin with `_`, `firebase_`, `ga_`,
  `google_` or `gtag.` [REF].
- Reserved user property names: `first_open_time`, `first_visit_time`, `last_deep_link_referrer`, `user_id`,
  `first_open_after_install`. User property names cannot begin with `_`, `firebase_`, `ga_` or `google_`
  [REF].
- `session_start` is reserved, but "creating a new `session_id` creates a new session without the need to
  send `session_start`" [SEND].

The spec listed `firebase_`, `google_` and `ga_` as reserved event prefixes. The Measurement Protocol pages
document those prefixes for parameter and user property names only. The client refuses them for event names
as well, because the Android SDK reserves them there ("the `firebase_`, `google_` and `ga_` prefixes are
reserved" [ANDROID]); the parity document records it.

## 5. The kind of stream

- An app stream needs an `app_instance_id` that "must be retrieved using the Firebase SDK", with no
  documented format [REF, Firebase]. [VERIFY] says an event is valid only with an `app_instance_id` "that has
  been previously used by the Google Analytics for Firebase SDK".
- A web stream takes a `client_id` in the recommended form "two positive numbers, joined by a period" [REF].
  [VERIFY] says, for the web: "In order for an event to be valid, it must have a `client_id` that has already
  been used to send an event from gtag.js."

**Decision.** The client targets a **web stream** only. A self-generated `app_instance_id` contradicts the
documentation, so the app-stream path is not built. The spec's open question about a 32-hex id is closed by
the documentation, not by measurement.

**Open risk.** The client generates its own `client_id`, as `<random 31-bit positive integer>.<Unix seconds
of first use>`, which matches the documented format. The same sentence in [VERIFY] says a valid event needs
a `client_id` that gtag.js has used. Read literally, events from a client that never ran gtag.js may be
accepted (2xx) and validated (the validation server checks the body only) but not reported. The
documentation does not say what happens to them. This is the first thing the production kit checks:
events with a fresh `client_id` must appear in Realtime and in DebugView. If they do not, the package cannot
work as designed, and the spec goes back for a decision before step 3 ships.

**Measured, 2026-11-28 at 00:52 UTC** (the maintainer's run of `tool/analytics_probe.dart`, run tag 22tjj8, on a
GA4 web stream, with a gtag.js `client_id` as the control, the `device` block left out, and the property's data
filters not checked):

- **Validation:** the server answered 200 with no messages, and all three `/mp/collect` requests got 204.
- **DebugView:** within a minute it showed `probe_start`, `page_view` and `level_up` from the generated
  `client_id`, and the user property `probe_kind`.
- **Realtime:** about a minute and a half later it showed 2 active users, the page "Probe home" with 2 views,
  and the events `page_view` 3, `probe_report` 2, `select_content` 2, `level_up` 1, `probe_start` 1 and
  `session_start` 1. Google Analytics derived `session_start` itself; the probe never sends it. The two
  `probe_report` and two `select_content` events are one from each arm, generated and control.

So events from a `client_id` that gtag.js never used are processed in DebugView and Realtime, despite the
sentence in [VERIFY]. They also reach the standard reports (section 10, question 1). Run
6txypr of 2026-11-29 showed the same in DebugView and Realtime without a control (section 10, question 1).

**GA4 drops gtag requests from data centres (2026-12-06).** GitHub-hosted runs 47664285842 and 47677826087 (Azure,
US) got HTTP 204 for every request, but nothing appeared in Realtime, DebugView or the reports. The same
requests from a home connection (run ids `mac1206-1758-dart` with the Dart client and its `dart:io` user agent,
`mac1206-1758-curl-dartua` and `mac1206-1758-curl-chrome`, sent 17:57 to 17:58 UTC) showed in Realtime (3 users,
Cluj-Napoca, all 7 events including `first_visit` and `session_start`) and in DebugView (3 devices, each with
`linux_example_debug`, the user property `linux_run` visible). So the user agent is not the cause: GA4 accepts the
request and discards it as data-centre traffic. A 204 proves nothing about delivery. The gtag transport is for
apps on users' machines; from servers or CI use the Measurement Protocol (`direct` or `relay`).

## 6. Sessions, engagement and consent

- `session_id` [REF]: "a positive numeric value representing a timestamp, provided as a number or a string",
  in the web variant. The app variant says it "must match the regular expression `^\d+$`" and comes from the
  SDK. The client sends the session's start time in Unix seconds, as a number.
- `engagement_time_msec` [REF]: "the amount of user engagement time since the preceding event".
- Both go in each event's `params`. Without them, events "may still appear in some reports" but do not count
  towards engaged sessions or average engagement time, and "may not be fully reflected in Realtime user
  counts" [REF]. DebugView needs a positive `engagement_time_msec` [VERIFY].
- `consent` [REF]: `ad_user_data` and `ad_personalization`, each `"GRANTED"` or `"DENIED"`. When the field is
  omitted, Google Analytics uses "the consent settings from corresponding online interactions for the client".
  The client sends `consent` only after `setConsent` was called; it sends neither value as a default.

## 7. Device and geography

`device` [REF]: `category` (recommended at a minimum; `desktop`, `tablet`, `mobile`, `smart TV`),
`language` (ISO 639-1, `en` or `en-US`), `screen_resolution` (`WIDTHxHEIGHT`), `operating_system`,
`operating_system_version`, `model`, `brand`, `browser`, `browser_version`. Every sub-field is an optional
string. Both variants document it.

**Measured, 2026-11-28 (the maintainer's run of `tool/analytics_probe.dart`, run tag 22tjj8, on a GA4 web
stream).** The validation server in strict mode (`ENFORCE_RECOMMENDATIONS`) refused a `device` block with
`category`, `operating_system` and `language` only: `VALUE_REQUIRED at device.model`; with `model` added,
`VALUE_REQUIRED at device.browser`. So strict mode treats fields the reference calls optional as required, and
a partial `device` fails it. A block with all nine fields validated cleanly (2026-11-29, run 6txypr; step
1b). Whether every field is required is not known. What the production endpoint (`RELAXED`) does with a
partial block, drop the field, drop the request or keep it, is not documented and not measured. Without `device`, the same run validated
cleanly.

`user_location` [REF]: `city`, `region_id` (ISO 3166-2, `US-CA`), `country_id` (ISO 3166-1 alpha-2),
`subcontinent_id` and `continent_id` (UN M49). `country_id` and `region_id` are recommended at a minimum.

Without `device` or `user_agent`, Google Analytics derives device data "from tagging events using
`client_id`"; without `user_location` or `ip_override`, geography likewise [REF]. A client that never ran
gtag.js has no tagging events, so anything it does not send is not reported. The property's granular
location and device settings apply in every case.

**Decision.** The client sends **no `device` block by default**: a block built from what the platform tells a
Dart program lacks `model` and `browser`, which strict validation requires, and nothing documents that the
production endpoint keeps a partial block. A developer who can fill it may pass one. Strict validation
accepts a full block (2026-11-29, step 1b); whether the reports use it is not measured. The client sends no
`user_agent` and no `ip_override`. It sends `user_location` only if the developer supplies it: guessing a
country from the locale would report the wrong country for travellers and expatriates. Without it,
geography is reported from the IP address of the request if the protocol does that at all, which the
documentation does not say; the kit records what appears. Run 6txypr of 2026-11-29 showed no country in
Realtime (section 10, question 2).

## 8. Screen views

`screen_view` is allowed only for app streams, and [SEND] says "for web streams, use `page_view`
instead". `page_view` is not reserved. [AUTO] lists `page_location`, `page_referrer` and
`engagement_time_msec` as the parameters of the automatic `page_view`, and `page_title` as a default web
parameter. This confirms the spec's proposal: `logScreenView(screenName:, screenClass:)` sends `page_view`
with `page_title` set to the screen name and `page_location` set to `app://<app id>/<screen name>`, the
screen class in a `screen_class` parameter, all within the 100-character value limit of section 4.

## 9. Validation in the client: throw

Under the default `RELAXED` behaviour the server drops parameters that exceed limits and accepts the rest,
and it never answers with an error (sections 1 and 3). A mistake in an event name is invisible until someone
looks at a report. The client therefore **throws** `FirebaseAnalyticsException` for an invalid event,
parameter or user property, before anything is queued. The native SDKs drop and log instead; the parity
document lists the difference.

## 10. What the production kit must answer

The documentation leaves these open. The kit (spec section 10, step 6) records each answer with the date and
the property's settings. The kit is `tool/analytics_probe.dart`: questions 3 to 7 are its validation-only
steps 1b to 1r ([tool/analytics_probe.md](../tool/analytics_probe.md)), and questions 1 and 2 are read in
DebugView, Realtime and the reports after its run.

The runs so far, all by the maintainer on the test web stream:

- **22tjj8**, 2026-11-28 at 00:52 UTC: steps 1 to 4, with a gtag.js `client_id` as the control (section 5).
  Steps 1b to 1j did not exist yet.
- **6txypr**, sent 2026-11-29 at 19:31:47 UTC: steps 1 to 3 and 1b to 1j. No control `client_id`, no data
  filter noted. As always, steps 2 and 3 sent no `device` block, no `user_location` and no `ip_override`.
  Step 1 got HTTP 200 with no validation messages.

- **um4u3n**, 2026-11-30: steps 1 and 1b to 1r with `--validate-only`, so nothing went to `/mp/collect`.
  Step 1 got HTTP 200 with no validation messages. Steps 1b to 1j gave the same verdicts as in 6txypr.

Steps 1k to 1r were added after run 6txypr, for what it left open.

1. Do events with a `client_id` that gtag.js never used appear in Realtime and DebugView? (Section 5. This
   decides whether the package works at all.) **Yes for DebugView and Realtime** (2026-11-28, run 22tjj8;
   section 5). `tool/analytics_probe.dart` asks it, with a `client_id` from gtag.js as a control: without the
   control, a negative answer could also mean a wrong secret or stream, which neither endpoint reports.

   Run 6txypr (2026-11-29) shows the same without a control. DebugView, checked at about 19:33 UTC, showed one
   debug device with `probe_start`, `page_view` and `level_up`, and the user properties `probe_kind` and
   `non_personalized_ads` (the probe does not send the second). Realtime showed 1 active user, the events
   `page_view` 2, `level_up` 1, `probe_report` 1, `probe_start` 1 and `select_content` 1, and the page title
   "Probe home" with 2 views. No `first_visit` and no `session_start` appeared. Run 22tjj8 had one
   `session_start` in Realtime; it also had the control `client_id` from gtag.js, which may be where that came
   from (not checked). So a client that only uses the Measurement Protocol should not expect either event.

   **The standard reports: yes** (checked 2026-12-06): the Measurement Protocol events of runs 22tjj8 and
   6txypr (`probe_start`, `level_up`, `select_content`, `probe_report`, `page_view`) appear in Reports >
   Engagement > Events for Nov 28 to Dec 6.
2. Is geography reported for such a client without `user_location`? (Section 7.) **Not in Realtime**
   (2026-11-29, run 6txypr): the Realtime map showed no country for the user, and "Active users by User
   property" showed no data. **In the reports** (checked 2026-12-06): a client that uses only the Measurement Protocol shows
   Country "(not set)" in Demographics (1 user), while users that came through gtag show Romania.
3. Does the validation server, in strict mode, accept a `page_location` longer than 100 characters?
   (Section 4.) **Yes, up to some maximum below 1,000** (2026-11-29, run 6txypr): 100 characters accepted,
   101 accepted, 1,000 refused with `VALUE_TOO_LONG`. The probe cut the message to 300 characters, so the
   maximum it stated was lost. The client still enforces 100, which is stricter and safe.

   Run um4u3n (2026-11-30): 300, 420, 999 and 1,000 characters were all refused, and each message states
   "longer than max characters [256]". So the maximum is 256 as stated; the lengths between 101 and 300 were
   not tried. It is not the 1,000 of [LIMITS].
4. Does it count a non-ASCII value by code points or by its percent-encoded length? (Section 4.) **Not by
   code points** (2026-11-29, run 6txypr). The control, 101 ASCII characters, was refused: "longer than max
   characters [100]". 100 × `ă` (100 code points, 200 UTF-8 bytes, 600 characters percent-encoded) was
   refused with the same message. So the server counts UTF-8 bytes or the encoded form. The client counts
   the length of `Uri.encodeComponent(value)`, which is at least as strict as either, so it stays.

   Run um4u3n (2026-11-30): 50, 34 and 33 × `ă` (100, 68 and 66 bytes; 300, 204 and 198 percent-encoded) were
   all accepted. That **rules out the encoded form** and fits UTF-8 bytes. Only a two-byte character was tried,
   and 100 ASCII characters were not sent as a control. The client's rule stays safe, but it refuses non-ASCII
   values that the validation server accepts: at most 16 × `ă`, where the server takes at least 50.
5. Is a body of 130,000 bytes accepted, and one of 133,120? (Section 3.) **Neither** (2026-11-29, run
   6txypr): both were refused with `VALUE_OUT_OF_BOUNDS`, "The request size is larger than the maximum size
   supported by Google Analytics." The client now cuts a batch strictly below 128,000 bytes (its checks are
   `>=`); before this run it cut below 130,000.

   Run um4u3n (2026-11-30): 129,999 bytes were refused too, with the same message. The search (step 1r, 9
   requests) **accepted 128,084 bytes and refused 128,358**; the limit is between them. A size is the
   `Content-Length` of the uncompressed JSON. The bodies held only ASCII `view_item_list` events, padded with
   items; other shapes and `/mp/collect` itself were not measured. The client's cap of 128,000 bytes is
   below the largest accepted size.
6. Which `device` fields does strict mode require, and does it accept a block with all nine? (Section 7;
   step 1b of the probe.) **All nine are accepted** (2026-11-29, run 6txypr): no validation messages. With
   run 22tjj8, strict mode requires at least `model` and `browser`. Whether it requires the others is not
   known; no step asks it.
7. Does a web stream keep the A/B testing user properties `firebase_exp_<id>` that Remote Config's hand-off
   sets through `setExperimentProperties`? Their names use the reserved `firebase_` prefix and can pass 24
   characters (section 4), so the stream may drop them without saying so. **No, not over the Measurement
   Protocol** (2026-11-29, run 6txypr): step 1c was refused with `NAME_RESERVED`, "User property has name
   [firebase_exp_1] which starts with reserved prefix [firebase_]". The probe did not send it to
   `/mp/collect`, which answers 2xx either way, so the drop there is inferred, not seen; it is very likely.
   The `setExperimentProperties` hand-off therefore does not reach a web stream over the Measurement
   Protocol. Whether the gtag transport (`/g/collect`) carries them is still open.
