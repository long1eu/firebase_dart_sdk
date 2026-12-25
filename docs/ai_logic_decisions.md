# AI Logic decisions

The decisions behind `firebase_ai_dart` (`firebase_ai/firebase_ai_dart`): where the package differs from the official
SDKs and FlutterFire, why, and which alternatives were considered and rejected.
[remote_config_decisions.md](remote_config_decisions.md) is the model of this document. The comparison with the other
SDKs, feature by feature, is in [ai_logic_parity.md](ai_logic_parity.md); the guide is
[guides/ai_logic.md](guides/ai_logic.md).

The rule behind every row: protocol, request shapes and response shapes follow the Firebase JavaScript SDK; the Dart API
follows FlutterFire; token handling follows the shared App Check seam of `firebase_app_dart` and
`_firebase_transport_dart`. A departure needs a written reason.

The first part lists the departures from upstream. Row numbers are stable and the parity page links to them; rows 10
and 16 are not used, because the decisions that carried those numbers concern Live and are now P1 and P2 in the second
part. The second part lists the decisions that bind Live in 0.2.0. The third part lists the alternatives that were
considered for the rest of the design. Each row describes what the code in 0.1.0 does.

Path shorthand for upstream code:

| Short | Meaning |
|---|---|
| `JS/` | `packages/ai/src/` of firebase-js-sdk 3.1.0 (`a086865`) |
| `AND/` | `ai-logic/firebase-ai/src/main/kotlin/com/google/firebase/ai/` of firebase-android-sdk, firebase-ai 18.2.1 (`2cfdd03`) |
| `IOS/` | `FirebaseAI/Sources/` of firebase-ios-sdk, FirebaseAILogic 13.3.0 (`cef246f`) |
| `FF/` | `packages/firebase_ai/firebase_ai/lib/src/` of FlutterFire, firebase_ai 5.2.0 (`bbdc38e`) |

## Departures from upstream

### Row 1. Every 4xx and 5xx answer is an exception

**Decision.** Every 4xx and 5xx answer is a `FirebaseAIException` with the HTTP status, the server's
status, the reason and a sanitized message. A 3xx is never followed: on the VM it is `unavailable`
with no HTTP status (row 9).

**Why.** FlutterFire decodes any status below 500 as a response (`FF/client.dart:75-81`), so a non-JSON 4xx becomes a
`FormatException`; its stream yields an error body as a chunk (`FF/client.dart:98`).

**Rejected.** FlutterFire's decoding.

**Pinned by.** `errors_test.dart`, group "each status class with a JSON, a non-JSON and a cut body"
and group "a 3xx on the VM → unavailable with httpStatus null"; `stream_test.dart`, tests "stream
400 is an exception" and "a non-JSON 500 on a stream is an exception with the status code".

### Row 2. The unary deadline covers the body

**Decision.** The deadline of a unary call lasts until the whole body is read.

**Why.** JS clears its timer when the headers arrive (`JS/requests/request.ts:306-310`), so a stalled body hangs
forever.

**Rejected.** JS's timer.

**Pinned by.** `timeout_test.dart`, tests "headers stalled: a unary call ends at its deadline" and
"stalled unary body times out".

### Row 3. The aggregate keeps usage; every event is emitted

**Decision.** The internal aggregate of a stream merges the `usageMetadata` of the events field by field, the later
event winning, and every event that decodes is emitted.

**Why.** The merge is what JS does since firebase-js-sdk #10399 (its aggregate had no `usageMetadata` before). JS's
stream hides usage-only events (`JS/requests/stream-reader.ts:164-172`), which hides the final usage event.

**Rejected.** JS's filtering.

**Pinned by.** `stream_test.dart`, tests "every event emitted, in order, also usage-only and
promptFeedback-only events", "usage of the last event" and "usage counts of earlier events are kept"; `backend_mapping_test.dart`, group
"promptFeedback and usageMetadata".

### Row 4. One history rule for unary and stream sends

**Decision.** A chat appends the message and the reply together, only when the first candidate has parts and no
blocking finish reason. The same rule holds for `sendMessage` and `sendMessageStream`. Row 36 adds one case for a
stream only: a reply that was cut.

**Why.** JS's unary send appends the user message even when no candidate came back
(`JS/methods/chat-session-base.ts:173,217`). JS also appends blocked candidates, against its own documentation
(`:88-92` against `:183-194`). The next send would replay a blocked answer.

**Rejected.** JS's code. Android never appends a candidate whose finish reason is not `STOP`, because its `validate()`
throws first (`AND/common/APIController.kt:493-502`); here `MAX_TOKENS` and `OTHER` replies are appended, because their
accessors do not throw.

**Pinned by.** `chat_test.dart`, group "history after success, error, cancel and timeout";
`backend_mapping_test.dart`, test "a stream and a chat send the aggregate into the history: the same
rules".

### Row 5. No per-role part table in history validation

**Decision.** `startChat(history:)` checks the first role, the alternation of roles and that no content is empty. It
does not check which part types each role may carry.

**Why.** JS rejects model `inlineData` in a restored history (`JS/methods/chat-session-helpers.ts:34-40`), although image
and code-execution replies put such parts in the history. A fixed table drifts from the server.

**Rejected.** JS's table.

**Pinned by.** `chat_test.dart`, group "the initial history rules".

### Row 6. `models/<name>` gives `models/<name>`

**Decision.** A model name with a leading `models/` is accepted, and the prefix is removed. On Agent Platform, two
resource forms for tuned and custom models are also accepted and kept: `publishers/<publisher>/models/<model>` and
`endpoints/<endpoint>`, each segment matching the plain-name pattern. They go after
`projects/<project>/locations/<location>/`, as JS sends them. Other `/` forms are an `ArgumentError`, and on the
Gemini Developer API every `/` form but `models/` is.

**Why.** JS sends `models/models/x` on the Developer API (`JS/models/ai-model.ts:89-91`). JS passes any other `/` form
into the Agent Platform path unchecked (`JS/models/ai-model.ts:96-111`), so a name such as
`projects/other/locations/l/...` or one with `..` would build another resource's path; the two fixed shapes and the
per-segment pattern keep the name inside the instance's project and location. The Developer API path has no place for
them: JS prefixes every name with `models/` there.

**Rejected.** JS's unchecked pass-through; a fully qualified `projects/...` form, which would let a name pick the
project and location.

**Pinned by.** `model_name_test.dart`, groups "name table, $backend" and "tuned and custom model
names", and test "Developer API: models/<name> does not double the prefix"; the refused forms in
the tests "${_describe(name)} is refused" and "Agent Platform: ${_describe(name)} is refused before
any request".

### Row 7. Missing safety fields stay null

**Decision.** On the Developer API, a missing `severity`, `probabilityScore` or `severityScore` decodes as null.

**Why.** JS invents `HARM_SEVERITY_UNSUPPORTED` and scores of 0 (`JS/googleai-mappers.ts`
`mapGenerateContentCandidates`).

**Rejected.** JS's invented defaults.

**Pinned by.** `backend_mapping_test.dart`, group "missing severity is null".

### Row 8. No code from message text

**Decision.** The exception code comes from the envelope's status and the HTTP status, never from message text. The
machine-readable cause is `reason`, from the first `ErrorInfo` detail. `api-not-enabled` is set only for
`SERVICE_DISABLED` of the AI Logic service.

**Why.** Android and FlutterFire match English messages (`FF/error.dart:152` onwards), which breaks on any rewording.
JS matches a link description (`JS/requests/request.ts:256-262`).

**Rejected.** Matching message text or link descriptions.

**Pinned by.** `errors_test.dart`, groups "api-not-enabled" and "reason from ErrorInfo", and test
"no code is derived from message text".

### Row 9. Caps, a bounded SSE decoder, a depth guard, refused redirects, fixed origin, redaction

**Decision.** Success bodies, error bodies, stream events and streams have size caps; JSON nesting over 128 levels is
refused; the SSE decoder is bounded; redirects are never followed; the origin is fixed at construction; messages and
logs carry no token, key, body, prompt or response text.

**Why.** JS reads `response.json()` with no cap; FlutterFire's line splitter has no cap (`FF/client.dart:102`).

**Rejected.** Caps an app may change: a setting apps can set badly. Raising a cap is a patch release.

**Pinned by.** `security/limits_test.dart`, groups "each cap with an endless body", "a gzip body
served by HttpServer stops at the cap", "exact SSE caps" and "the JSON depth guard";
`sse_test.dart`, group "SseEventTooLarge and SseStreamTooLarge → response-too-large";
`security/hosts_test.dart`, groups "the origin table" and "redirects refused";
`security/leakage_test.dart`, groups "part 1: one marker through every token path" and "the API key,
a prompt, a function argument and server text"; `errors_test.dart`, group "a 3xx on the VM →
unavailable with httpStatus null".

### Row 11. An empty part object is dropped

**Decision.** A part with no keys at all is dropped from a response instead of failing the whole stream.

**Why.** JS throws `invalid-content` during aggregation (`JS/requests/stream-reader.ts:298-304`), after the chunks were
shown.

**Rejected.** JS's failure.

**Pinned by.** `response_test.dart`, test "a part with no keys is dropped, one with any key is kept"
and "empty part dropped: a unary reply keeps its other parts".

### Row 12. `countTokens` sends what the model sends

**Decision.** `countTokens` sends the model's system instruction, tools and generation configuration, and strips roles
on the Developer API (iOS's bodies). On the Developer API the body is a `generateContentRequest` that also carries the
tool configuration and the safety settings, as `generateContent` sends them; Agent Platform's body leaves those two
out.

**Why.** The count otherwise leaves out what `generateContent` sends. The Developer API counts the role text as prompt
tokens.

**Rejected.** JS and FlutterFire bodies, which send contents only (and, on the Developer API, `model` and `contents`).

**Pinned by.** `request_shape_test.dart`, test "count bodies per backend".

### Row 13. Two idle bounds for a stream

**Decision.** `streamIdleTimeout` (180 seconds, or null for none) gives two bounds: no bytes, and no event. A keep-alive
comment line does not restart the event timer.

**Why.** JS has no deadline once the headers arrive, so a stalled stream hangs forever and blocks a chat. Android and
iOS bound a request by idle time (`AND/common/APIController.kt:153-156`; `IOS/GenerativeAIService.swift:147`).

**Rejected.** Bytes only: a keep-alive comment keeps a stuck stream open. A separate total deadline: one more setting,
and a long answer can legitimately run past any fixed total.

**Pinned by.** `timeout_test.dart`, tests "stream idle timeout", "streamIdleTimeout: null disables
both idle bounds" and group "keep-alive comment does not restart the timer".

### Row 14. `retryAfter`

**Decision.** An exception carries `retryAfter` from `RetryInfo` or a `Retry-After` header, clamped to 24 hours. The
client never waits on it.

**Why.** No SDK reads the server's delay, so a client cannot know how long to wait after a 429.

**Rejected.** Automatic retry: a retried generation is billed again.

**Pinned by.** `errors_test.dart`, group "retryAfter table" and tests "both: RetryInfo wins" and "a
malformed RetryInfo falls back to the header".

### Row 15. Aggregation rules

**Decision.** Candidates are grouped by `index` (absent counts as 0). Per candidate, the finish reason, finish message,
safety ratings, citation metadata and grounding metadata keep the last non-null value, and the URL context metadata the
first non-empty one. Parts are concatenated and text parts are not merged. An empty text part is dropped unless it
carries a `thoughtSignature`. The role is the first non-null one seen, else `model`. A candidate in a response with no
`index` gets its list position.

**Why.** JS overwrites with undefined (`JS/requests/stream-reader.ts:257-265`), defaults the role to `'user'` (`:287`),
drops the signature-bearing empty part (`:295`), and gives only candidate 0 an index
(`JS/requests/response-helpers.ts:111-116`).

**Rejected.** JS's aggregate.

**Pinned by.** `backend_mapping_test.dart`, groups "aggregate field table", "role", "parts" and
"candidates and indexes"; `response_test.dart`, test "a candidate without an index gets its
position".

### Row 17a. A failed limited-use mint sends the placeholder

**Decision.** When minting a limited-use App Check token fails, the call proceeds. A placeholder token that the provider
returns together with its error is sent; a provider that throws sends no App Check header. The call is never failed
for an App Check reason.

**Why.** JS fails the call (the headers are awaited before `fetch`, `JS/requests/request.ts:231`; the limited-use call
rejects, `JS/models/utils.ts:63-65`). Android and iOS send the placeholder, as this client does. Enforcement is the
project's setting, and the products on the shared seam (Functions, App Check and AI Logic) share one
rule.

**Rejected.** Failing locally: AI Logic would differ from the other products on one seam, and the client would decide
what the project's enforcement setting decides.

**Pinned by.** `tokens_test.dart`, tests "limited-use mint failure sends the placeholder" and "a
limited-use mint that throws: no header, the call proceeds"; `tokens_test.dart` of
`_firebase_transport_dart` for the shared rule.

### Row 17b. A provider that cannot mint limited-use tokens sends no header

**Decision.** With `useLimitedUseAppCheckTokens`, a provider that does not implement `LimitedUseAppCheckTokenProvider`
gives no App Check header, and the call proceeds. The instance warns once.

**Why.** iOS throws (`IOS/Types/Internal/AppCheck.swift:31-47`); the same reason as row 17a.

**Rejected.** iOS's throw.

**Pinned by.** `tokens_test.dart`, test "provider without limited-use support sends no header".

### Row 18. With no candidate, `text` throws only with a block reason

**Decision.** With no candidate, `text` throws only when `promptFeedback.blockReason` is set. `thoughtSummary`,
`inlineDataParts` and `functionCalls` never throw: for a blocked response they give `null` or an empty list, and the
reason is read from `promptFeedback` and `candidates`.

**Why.** JS throws on any `promptFeedback` (`JS/requests/response-helpers.ts:139-149`), but JS's stream drops such
chunks (`JS/requests/stream-reader.ts:164-172`). This client emits every event, so JS's rule would make `chunk.text`
throw on a harmless chunk in a plain loop.

**Rejected.** JS's rule.

**Pinned by.** `finish_reason_test.dart`, group "no candidate" and test "no candidate and no
promptFeedback gives null and empty".

### Row 19. The location is checked at construction

**Decision.** `FirebaseAI.agentPlatform` throws `ArgumentError` unless the location matches `^[a-z0-9]+(-[a-z0-9]+)*$`.

**Why.** The location goes into the URL path. JS does not check it; Android throws `InvalidLocationException` for a
blank value or one with `/`, and iOS stops with `fatalError`.

**Rejected.** JS's unchecked path segment, and iOS's crash.

**Pinned by.** `firebase_ai_test.dart`, group "the location pattern".

### Row 20. Missing app options fail at the first call

**Decision.** A missing or empty API key or project id is a `StateError` at the first call that needs it. A
malformed one is an `ArgumentError` at construction. There is no `invalid-app-config` code. An empty app id cannot
reach the client: `FirebaseApp.withOptions` refuses it first.

**Why.** An app can construct an instance it never calls. JS fails with `no-api-key`, `no-project-id` or `no-app-id`
when the model is made, and iOS stops with `fatalError`.

**Rejected.** Failing at construction for a value that is only absent.

**Pinned by.** `firebase_ai_test.dart`, groups "malformed options → ArgumentError at construction" and "a missing or
empty option constructs; the first call throws StateError naming it".

### Row 21. An injected HTTP client

**Decision.** The constructors take `httpClient:`. It must abort, must not retry and must not follow redirects; the
README says so. Only a client the instance created is closed by `close()`.

**Why.** Tests and proxies on the VM need it. JS uses the global `fetch`, and Android and iOS keep their engine
internal. A retrying client bills a generation twice.

**Rejected.** A client hidden inside the package: no fake server in tests, no proxy.

**Pinned by.** Only partly. `firebase_ai_test.dart`, "only an owned client is closed", shows that an injected client
stays usable after `close()`; that the client the instance created is closed is not observed, because the package has
no hook to see it. That a client must abort, not retry and not redirect is a requirement on the caller; no test pins
it.

### Row 22. A public `close()`

**Decision.** `close()` is idempotent, aborts the requests in flight with `ai-closed` and closes the HTTP client the
instance created. It runs when the app is deleted.

**Why.** Every client of this repository has a `close()`. JS has only an internal `_delete`; Android and iOS have none.

**Rejected.** No way to stop an instance's requests other than deleting the app.

**Pinned by.** `firebase_ai_test.dart`, groups "close()" and "the app deletion": idempotence, `ai-closed` for the
requests in flight and later calls, and the close on app deletion. That the client the instance created is closed is
not observed (row 21).

### Row 23. An `AILogger` argument

**Decision.** Logging goes to an `AILogger` passed to the constructor; without one the client is silent. A message
never holds a token, the key, a body, a prompt or a response.

**Why.** Remote Config's pattern: the app decides where the lines go. JS uses `@firebase/logger`, Android
`android.util.Log` and iOS `AILog`, each with a global switch.

**Rejected.** A global log level.

**Pinned by.** `tokens_test.dart`, group "logging" (the `info` line without a provider, logged once;
a logger that throws changes nothing); `security/leakage_test.dart`, part 1 and part 2 (no marker in
any logged line).

### Row 24. Input shortcuts without an image codec

**Decision.** `Content.text`, `Content.multi`, `Content.inlineData(mimeType, bytes)`, `Content.model`,
`Content.functionResponse`, `Content.functionResponses` and `Content.system`. There is no image type and no encoder.

**Why.** A Dart program has no platform image type. Android and iOS take a bitmap and encode it as JPEG; here the app
passes bytes and a MIME type.

**Rejected.** An image dependency to encode bitmaps.

**Pinned by.** No dedicated test; every test builds its prompts with these factories.

### Row 25. Image configuration values are strings

**Decision.** `ImageConfig(aspectRatio, imageSize)` takes strings.

**Why.** JS, Android and iOS each list a different set of aspect ratios (14, 10 and 14). The server adds values; a
string needs no client release.

**Rejected.** An enum that lags the server.

**Pinned by.** `request_shape_test.dart`, group "image configuration" (tests "an aspect ratio and a size"
and "one of the two, and a value the client does not know").

### Row 26. The history is a synchronous copy

**Decision.** `ChatSession.history` returns an unmodifiable copy at once. Only a successful turn changes it.

**Why.** JS's `getHistory()` is async and waits for the sends in flight; Android exposes a mutable list and iOS a
settable property. An app that wants another history starts a new session, whose history is checked
(row 5).

**Rejected.** A mutable or settable history.

**Pinned by.** `chat_test.dart`, "an empty or missing history is allowed, and the history is a copy", and group
"history after success, error, cancel and timeout".

### Row 27. An error event inside a 200 stream is an exception

**Decision.** An event with a top-level `error` ends the stream with the exception of its envelope and aborts the
request. An event without `error.code` has `httpStatus` null.

**Why.** An error must never be read as a chunk (row 1 for the non-200 case). The parity page found no such handling
in JS or Android; iOS turns non-`data:` lines into an error only at the end of the stream.

**Rejected.** Decoding the event as a response with no candidate.

**Pinned by.** `stream_test.dart`, "an error event ends the stream with its envelope and aborts the request" and,
for the event without `error.code`, group "an error event with no error.code (decision row 27, E-N1)"
(`stream_test.dart:554`), whose first test is "the status name gives the code and httpStatus is null".

### Row 28. A failed stream's exception carries the partial answer

**Decision.** When a stream fails after chunks were emitted, the exception's `response` holds their aggregate.

**Why.** The chunks are billed. No SDK keeps them on the error.

**Rejected.** Dropping them: an app that did not keep every chunk loses a billed answer.

**Pinned by.** `stream_test.dart`, group "the partial aggregate on the exception".

### Row 29. One exception class with codes

**Decision.** `FirebaseAIException extends FirebaseException` (plugin `firebase_ai`), with `httpStatus`,
`serverStatus`, `serverMessage`, `reason`, `retryAfter`, `response` and `cause`.

**Why.** The Dart API follows FlutterFire, whose class has this name. JS has `AIError`, Android a class per case, iOS
`GenerateContentError`.

**Rejected.** Android's and FlutterFire's subclasses built from message matching (row 8).

**Pinned by.** `errors_test.dart`, groups "serverMessage sanitized and cut", "httpStatus null for local failures" and
"cause null for token and transport failures", and "every code used is listed in firebaseAIExceptionCodes".

### Row 30. A timeout is `deadline-exceeded` with no HTTP status

**Decision.** A call that runs out of time fails with `deadline-exceeded`, `httpStatus` null.

**Why.** One code for every local deadline; the null status tells it from a server's 504. JS raises an `AbortError`,
Android `RequestTimeoutException`, iOS wraps it in `internalError`.

**Rejected.** A separate timeout type.

**Pinned by.** `timeout_test.dart`, "headers stalled: a unary call ends at its deadline"; `errors_test.dart`, group
"httpStatus null for local failures".

### Row 31. No request URL in errors

**Decision.** Exception messages never hold the request URL.

**Why.** JS writes "Error fetching from {url}". A URL can carry a key, and messages end up in logs and crash reports.

**Rejected.** JS's message.

**Pinned by.** `errors_test.dart`, "messages never hold the API key, the prompt or the request URL".

### Row 32. Values JSON cannot encode are refused before sending

**Decision.** A NaN or infinite number, a cycle, a map key that is not text, or an object with no
working `toJson` in a prompt, a function argument or response, a schema or the settings is an
`ArgumentError` naming the field, thrown before anything is sent. The message holds no value text,
with two exceptions: the number itself (`NaN` or infinity) in a settings field, and the keys of the
app's own maps in the path to a bad value.

**Why.** JS's `JSON.stringify` writes `null` for NaN, so the server receives something else than the app wrote, and
fails on a cycle only at send time.

**Rejected.** Sending what the encoder produces.

**Pinned by.** `validation_test.dart`, group "values that cannot be encoded" and "NaN or infinity in ...".

### Row 33. An empty text part is not stored in the history

**Decision.** An empty text part without a `thoughtSignature` is dropped from a reply before the chat stores it, for
both send kinds; a reply of only such parts is not stored. The decoder itself keeps `TextPart('')`.

**Why.** JS stores the reply parts as received (`JS/methods/chat-session-base.ts:189-193`), although its own stream
reader drops such parts because the backend rejects empty text parts sent back (`JS/requests/stream-reader.ts:292-297`).
Dropping them here makes a unary send store the same turn as a stream send. A part with a signature must survive, as
in row 15.

**Rejected.** Storing the reply as received.

**Pinned by.** `chat_test.dart`, group "the empty-text-part skip, unary replies too".

### Row 34. A multi-speaker configuration takes exactly two speakers

**Decision.** A call whose `SpeechConfig.multiSpeaker` does not list exactly two speakers, or lists a speaker name twice,
is an `ArgumentError` naming the field, thrown before anything is sent.

**Why.** The Firebase AI Logic documentation ("Generate speech with multiple speakers") states that
`MultiSpeakerVoiceConfig` requires 2 core prebuilt voices per request, and sends more speakers to one single-speaker
request each. Speech is billed audio output; a local check names the field instead of a generic `INVALID_ARGUMENT`.
It is the one service rule the package copies (see "Request validation" below); when the service raises the limit,
the constant `_multiSpeakerCount` in `validation.dart` moves with it. No official SDK checks the count
(`JS/types/requests.ts:974-989`, `AND/type/SpeechConfig.kt`, `IOS/Types/Public/MultiSpeakerVoiceConfig.swift`).

**Rejected.** Passing any count through, as the official SDKs do.

**Pinned by.** `speech_video_version_test.dart`, group "multi-speaker speech".

### Row 35. Video metadata on both backends and on file data

**Decision.** `videoMetadata` is a field of `InlineDataPart` and `FileData`, sent on both backends and read back on
both. Offsets are `Duration`s, written as protobuf JSON durations; an offset that is not one decodes as null and stays
in `raw`.

**Why.** JS models it on its inline-data part only (`JS/types/content.ts:117-142`), while the wire puts it on the part,
next to `fileData` too, which is how a long video in storage is clipped. JS's Developer API mapper throws when a
response part has it (`JS/googleai-mappers.ts:174-185`), but a response never carries the request's clip, and that
throw fails the whole answer; the request is what bills the video, and it is sent as written.

**Rejected.** JS's response-side `unsupported` on the Developer API; protobuf strings in the API.

**Pinned by.** `speech_video_version_test.dart`, group "videoMetadata".

### Row 36. A reply cut at the end of a stream is not stored in the history

**Decision.** A stream that ends without error, although no event gave the first candidate a finish reason, raises no
error: `generateContentStream` and `sendMessageStream` end normally, and `finishReason == null` on the last response
that has a candidate is the documented sign that the answer was cut. A chat stores nothing of such a turn, neither the
message nor the reply (nor the calls and results of automatic functions before it), exactly as for the other replies
row 4 does not store. A reply that holds a function call is stored also without a finish reason, and automatic
functions still run for it. A usage-only event after the finish reason changes nothing: the aggregate keeps the last
finish reason seen. A unary `sendMessage` reply without a finish reason is stored as before: its body arrived whole.

**Why.** The server ends every answer with a finish reason. A connection, a proxy or the server itself can close a
200 stream between two events; the SSE reader then sees a clean end. Stored, the half answer went back to the model
with the next message as the model's own finished reply, and the app could not tell. Dropping the message with the
reply keeps the roles alternating and follows row 4; sending the message again asks again.

**Rejected.** An error at the end of such a stream: the official SDKs raise none, and an app that works today against
a server or a proxy that leaves the finish reason out would start to fail after its chunks were shown. Storing the
message alone: two `user` entries in a row at the next send. Not storing a function call without a finish reason:
the function response of the next send would have no call before it, and tool use would break.

**Pinned by.** `chat_cut_reply_test.dart`.

## Choices against Android and iOS that are not departures

JS is the reference for these, so they are rows of [ai_logic_parity.md](ai_logic_parity.md) and not departures:

- **Finish reasons do not throw on receipt.** `generateContent`, every stream chunk and every chat send return the
  response. Only `text` throws `response-error`, for a response with no candidate and a block reason, or for the 16
  blocking finish reasons of JS; `thoughtSummary`, `inlineDataParts` and `functionCalls` give `null` or an empty list
  then. `MAX_TOKENS`, `OTHER`, `STOP` and unknown values never throw. Android and iOS
  throw on receipt, which loses billed partial answers (`MAX_TOKENS`), fails streams after their chunks were shown, and
  breaks deployed apps when the server adds a finish reason.
- **The token rule.** The shared rule of the App Check seam (rows 17a and 17b) and one 401 rule: after a 401 the client
  invalidates the Auth token if it sent one, never resends, and never invalidates App Check.

## Decisions that bind phase 2 (0.2.0)

Phase 2 (Live over WebSocket, server prompt templates, automatic function calling) is planned for 0.2.0. These
decisions are made now so that 0.1.0 does not contradict them. They have no code in 0.1.0.

### P1. Live puts the API key in a header on the VM

**Decision.** On the VM, Live puts the API key in `x-goog-api-key` and not in a `?key=` query, together with the full
header set, as iOS does (`IOS/Types/Internal/Live/LiveSessionService.swift:393-395`). Each connect and each resumption
asks for its own limited-use token.

**Why.** JS and Android put the key in the URL, where proxies and servers log it.

**Rejected.** JS's and Android's form.

### P2. Live on the web puts the API key in the URL and sends no tokens

**Decision.** On the web, Live puts the API key in the URL query and sends no App Check or Auth token.

**Why.** A browser cannot set WebSocket upgrade headers, and the proxy is not known to accept the key in the first
frame. JS does the same (`JS/requests/request.ts:118-123`, `JS/websocket.ts:86`); FlutterFire's web connector drops
its headers (`FF/web_socket_connect_web.dart:17-22`). This is the one exception to "no secret in a URL", and it
concerns the API key only. Before building Live, 0.2.0 first checks whether the proxy accepts the key in the first
frame; if it does, this departure goes away. Whether a project that enforces App Check refuses such a session is
assumed, not verified.

**Rejected.** A VM-only Live, because the web would lose a feature JS ships. A token in the URL, because the proxy
documents no such parameter and it would land in logs.

### P3. Automatic function calling never sends error text to the model

**Decision.** A function that throws, or returns a value `jsonEncode` rejects, fails the send and leaves the history
unchanged. Its error text never goes to the model.

**Why.** JS wraps the error and throws; FlutterFire sends `e.toString()` to the model (`FF/chat.dart:134`), which can
leak local data.

**Built** after 0.1.0 as `function-failed`, with the error as the exception's `cause`; pinned by
`test/auto_function_test.dart` ("failures fail the send and never reach the model (P3)").

### P4. No `web` dependency in 0.1.0; one WebSocket connector

**Decision.** 0.1.0 has no dependency on `package:web`. The WebSocket connector is in `_firebase_transport_dart` (moved from the
Realtime Database package, done); there is no product copy.

## Alternatives considered

| Question | Chosen | Rejected, and why |
|---|---|---|
| Transport | REST and server-sent events; WebSocket for Live | gRPC: no published protos, no SDK uses it, unknown metadata handling, no web |
| Public API shape | FlutterFire's names and call shapes, without its static cache | (a) The JS shape (`getAI`, `getGenerativeModel`, `{stream, response}`): written for promises and async generators, and FlutterFire apps would rewrite every call. (b) A fresh design: the same rewrite, with no gain |
| FlutterFire adapter | none in 0.1.0; the package is used directly | An adapter now: `firebase_ai` is Dart over `package:http`, and its only native call answers `{}` when no plugin exists (`FF/platform_header_helper.dart:38-51`), so an adapter may not be needed |
| Instances | named constructors, one instance per call | FlutterFire's static map (`FF/firebase_ai.dart:62,76`) and JS's `already-initialized` (`JS/api.ts:102-118`): no global state |
| Model layer | hand-written immutable classes with `raw` | (a) Generated from protos: the proxy's protos are not published. (b) Plain maps: no type checks, and FlutterFire apps expect classes |
| Unknown response data | lenient decoding, `raw`, `unknown` enum values, `UnknownPart` | Strict decoding: the API adds fields and enum values between releases, and a strict client breaks on each |
| Request validation | client-protecting checks only, and row 34's speaker checks | Copying server rules (MIME patterns, name patterns, part tables): they drift and reject valid requests |
| Stream result | `Stream<GenerateContentResponse>`; the aggregate stays internal | A public aggregate (JS's `{stream, response}` or a `collect()`): it fixes the merge rules as an API contract |
| Backend differences | port JS's field renames; refuse `SafetySetting.method` locally | Let the server reject everything: the Developer API's citation field would silently decode as absent |
| Error codes | canonical status codes plus a few AI codes; `reason`; `retryAfter` | (a) JS's `fetch-error` for every status. (b) FlutterFire's exception classes, built from message matching |
| History bound | none; apps trim | (a) A count cap: rejects long but valid chats. (b) Automatic trimming: changes what the model sees without the app knowing |
| Blocked replies in history | not appended | JS's code, which appends them: the next send replays a blocked answer |
| Stream liveness | two bounds from `streamIdleTimeout`: no bytes (shared helper), no event (this client) | (a) Bytes only: a keep-alive comment keeps a stuck stream open. (b) A separate total deadline: one more setting, and a long answer can legitimately run past any fixed total |
| Chat stream queue slot | taken on listen | Taken at call time: a stream that is never listened to blocks every later send |
| Stream laziness | the call (deadline, place among the instance's calls) starts at the listen; `generateContentStream` is a `Stream.multi`, a chat stream single-subscription | The call starts when the method is called: a stream that is never listened to keeps a timer that can hold a VM program open |
| Per-call cancel | `timeout` on every call; `abortTrigger` on every call that returns a future; a stream is cancelled by its subscription | `close()` only: stopping one request kills every request of the instance |
| 401 | `invalidate(TokenKind.auth)` when an Auth token was sent; no resend | One resend: could bill twice if the proxy answers 401 after generation (unknown; the production verification kit, check K10, asks); no SDK resends |
| Retries | none; `retryAfter` exposed | Automatic retry: a retried generation is billed again |
| Token failures | the shared rule of the App Check seam | (a) Fail locally when a limited-use token cannot be had (JS on a failed mint, iOS on a missing capability): AI Logic would differ from Functions and App Check on one seam, and the client would decide what the project's enforcement setting decides. (b) Android's single 10 s budget for both tokens: a slow App Check provider would also remove the user's identity |
| Finish reasons | `text` throws, as in JS; the other accessors do not | Android and iOS: throw on receipt, `MAX_TOKENS` included. That loses billed partial answers, fails streams after their chunks were shown, and throws on any finish reason it does not know |
| No-candidate accessors | `text` throws only with a `blockReason`; the other accessors never throw | JS's "any `promptFeedback`": with every event emitted, a harmless chunk would throw in a plain loop (row 18) |
| Data-collection header | follow `app.isAutomaticDataCollectionEnabled` per request | A per-instance flag: an app that turned data collection off would still send the app id |
| Shared helpers | `_firebase_transport_dart` as a prerequisite | Local copies: a third copy of security-critical helpers |
| Identity headers for restricted keys | Owner's decision of 2026-12-01: the `apiKeyHeaders` of the app's `FirebaseOptions`, sent with the key to the production server; nothing on the web | None (the first decision): a value typed by a non-mobile build is a false claim to the key restriction. The values are no proof of who calls; they let a key limited to an app work, as in the native SDKs |
| Tuned and custom models | Agent Platform only, two fixed shapes with each segment checked (row 6) | Passing `/` forms into the path unchecked as JS does: a name could then build another project's or location's path |
| Caps | fixed | Caps an app may change: a setting apps can set badly; raising a cap is a patch release |

## FlutterFire firebase_ai on the shim: probe outcome

Run on 2026-11-28 with `firebase_ai` 5.2.0 (with `firebase_core` 5.2.0, `firebase_auth` 7.1.0, `firebase_app_check`
0.5.2) and Flutter 3.47.8 (Dart 3.13.7), as a throwaway macOS desktop app (this Mac has no Linux display). The Dart
`firebase_core` came from `FirebaseRemoteConfigDart.use(useDartCore: true)`, which installs Remote Config's
`LinuxFirebaseCore`. The Analytics, Storage, Database and Auth `_platform` packages each define a class of that name;
Firestore's `_platform` package installs `DartFirebaseCore` instead, which the probe did not use. Nothing was run on
Linux: every statement below about Linux was read from the code, not observed. Requests went to `tool/ai_fake_server.dart` (project
`demo`); nothing reached Google.

**Pointing it at a server.** `firebase_ai` hard-codes `https://firebasevertexai.googleapis.com` (`base_model.dart`)
and has no emulator setting. Its one seam is the `httpClient` argument of `generativeModel`; the probe passed a client
that rewrote that host to the loopback port and refused every other host. Live (WebSocket) and template models take
no client and were not tried.

**Result.** With both `FirebaseAI.googleAI()` and `FirebaseAI.agentPlatform()`:

- `generateContent`, `countTokens` and `generateContentStream` (`ok`, and `split`, an event split inside a UTF-8
  sequence and the closing CR LF) worked on the shim's core with no extra code.
- The request carried `x-goog-api-key`, `X-Firebase-AppId` and `x-goog-api-client`; on macOS the plugin's native code
  added `x-ios-bundle-identifier`. On Linux `firebase_ai` has no native part: its header channel call fails and is
  caught (answers `{}`); this was read from the code, not observed.
- With `FirebaseAuthDart.use()` (this repository's Auth shim) signed in anonymously against the Auth emulator,
  `firebase_ai` found `FirebaseAuth` through `app.getService` and sent `Authorization: Firebase <ID token>`.
- Errors: `bad-request` gave `ServerException`, `quota` gave `QuotaExceeded`. `disabled` gave `ServerException`, not
  `ServiceApiNotEnabled`, because the fake server's `ErrorInfo` has no `consumer` field, which `firebase_ai` matches
  on. `redirect` gave a `FormatException`: `dart:io` does not follow a 302 for a POST, and `firebase_ai` parses the
  empty body.

**Not covered.** The statements here are read from the code and were not run on Linux. App Check: this repository has no implementation of FlutterFire's `firebase_app_check` for Linux, so
there `firebase_ai` sends no App Check token, and a project that enforces App Check on AI Logic refuses it. A Linux app
that uses only `firebase_ai` also needs some package to install the Dart `firebase_core`; today one comes only with a
product `_platform` package (Remote Config, Auth, Firestore, Storage, Database, Analytics).

**Recommendation.** No `firebase_ai` adapter is needed: FlutterFire's package runs as is on the shim's core, Auth
included. What a Linux FlutterFire AI app lacks is a way to get the Dart core without another product, and App Check.
