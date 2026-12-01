## Unreleased

- The app's `FirebaseOptions.apiKeyHeaders` (an API key limited to an Android or Apple app) are sent with the API key
  with every request. Nothing is sent by a browser build.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- Tuned and custom model names on Agent Platform: `publishers/<publisher>/models/<model>` and `endpoints/<endpoint>`,
  each segment checked; the Gemini Developer API still takes plain names only.
- A `warning` through the `logger` for a model id that starts with neither `gemini-` nor `gemma-`, as Android and iOS
  warn.
- `GenerateContentResponse.modelVersion`; a stream's aggregate takes the last one.
- `VideoMetadata` (`startOffset`, `endOffset`) on `InlineDataPart` and `FileData`, sent and read as protobuf durations.
- `SpeechMetadata` (`speaker`, `style`) on `TextPart`, sent and read.
- `SpeechConfig.multiSpeaker` with `MultiSpeakerVoiceConfig` and `SpeakerVoiceConfig`; a call refuses any count other
  than two speakers, or a repeated speaker name.
- `Content`, every `Part`, `Tool`, `FunctionDeclaration` and `Schema` compare by value: `==` and `hashCode` follow the
  JSON they send (an `InlineDataPart` compares its bytes).

### Breaking (unreleased API)

The package has never been published to pub.dev, so these change the API without a deprecation period.

- `Content.role` is a `ContentRole?` (`user`, `model`, `function`, `system`), not a `String?`. Migration: pass
  `ContentRole.user` where you passed `'user'`, and read `role?.name` or compare with the enum. A response role this
  version does not know is read as `ContentRole.model`.
- `Content(role, parts)` takes an `Iterable<Part>` and copies it, so it is no longer `const`; a list changed afterwards
  no longer changes the content. Migration: drop `const` before `Content(...)`. The `Content.text`, `.multi`, `.model`,
  `.inlineData`, `.functionResponse`, `.functionResponses`, `.system` and `.fromJson` are factory constructors now (the
  call syntax is the same).
- `ExecutableCodePart.language` is a `CodeLanguage?` and `CodeExecutionResultPart.outcome` a `CodeOutcome?`, not
  strings. Migration: `CodeLanguage.python`, `CodeOutcome.ok`, `.failed`, `.deadlineExceeded`, `.unspecified`. A part
  whose language or outcome this version does not know is read as an `UnknownPart` and sent back unchanged.
- `Tool` is a sealed class with the final subclasses `FunctionDeclarationsTool`, `GoogleSearchTool`,
  `CodeExecutionTool`, `UrlContextTool` and `GoogleMapsTool`. `Tool.googleSearch()`, `.codeExecution()`,
  `.urlContext()` and `.googleMaps()` are `const` constructors, and `Tool.functionDeclarations` takes an
  `Iterable<FunctionDeclaration>` and copies it. Migration: none for call sites; `switch` over the subclasses to tell
  tools apart.
- `Schema` is a sealed class with the final subclasses `StringSchema`, `EnumSchema`, `IntegerSchema`, `NumberSchema`,
  `BooleanSchema`, `ArraySchema`, `ObjectSchema` and `AnyOfSchema`; the fields of one shape (`items`, `properties`,
  `optionalProperties`, `enumValues`, `minimum`) are on its subclass only. `Schema.integer` bounds are `int`,
  `Schema.number` bounds `double`; the list arguments are `Iterable`s and are copied. Migration: none for call
  sites; cast or `switch` to read a field. `ThinkingConfig` keeps the FlutterFire constructor names.
- `GenerateContentResponse.thoughtSummary`, `inlineDataParts` and `functionCalls` no longer throw for a blocked prompt
  or candidate: they give `null` or an empty list. `text` still throws `response-error`. Migration: read
  `promptFeedback` and `candidates` for the reason.
- `GenerativeModel.generateContentStream` is lazy: the request, its deadline and its place among the instance's calls
  start at the listen, not at the call. It is built with `Stream.multi`, so every listener starts its own request.
  `ChatSession.sendMessageStream` is lazy in the same way and stays single-subscription (a second listen throws
  `StateError`). Migration: a `timeout` now counts from the listen; listen once to pay for one generation.
- `generateContentStream` and `sendMessageStream` no longer take an `abortTrigger`: a stream is stopped by cancelling
  its subscription, which aborts its request and is not an error. `generateContent`, `countTokens` and `sendMessage`
  keep theirs. Migration: keep the `StreamSubscription` and call `cancel()` (or leave the `await for` loop) instead of
  completing the trigger.
- The `serverOrigin` parameter of `FirebaseAI.googleAI` and `FirebaseAI.agentPlatform` is gone. Migration: tests use
  `FirebaseAI.test(app: ..., serverOrigin: ..., location: ...)` (`@visibleForTesting`; a null `location` is the Gemini
  Developer API).

## 0.1.0

- Both backends: the Gemini Developer API, and Agent Platform with a location.
- `generateContent`, `generateContentStream` (REST and server-sent events, read through a bounded decoder) and
  `countTokens`.
- `ChatSession`: history, unary and streaming sends, and one history rule for both.
- Multimodal input: text, inline data (bytes) and file URIs.
- Manual function calling: declarations, function-call parts in responses, function-response parts in requests.
- Structured output: `responseMimeType`, with `responseSchema` (`Schema`) or `responseJsonSchema` (`JsonSchema`).
- Safety settings and ratings; thinking configuration and thought parts; the Google Search, URL context, code
  execution and Google Maps tools, passed through; image and audio output request fields passed through.
- App Check (session and limited-use) and Firebase Auth headers.
- An error model where every 4xx and 5xx answer is an exception carrying its status, and a 3xx, which is never followed, is `unavailable` with no status (`FirebaseAIException`).
- A per-call `timeout` and `abortTrigger`.
- The VM (macOS, Windows, Linux) and the web (dart2js, dart2wasm).
- Seven example programs, the guide `docs/guides/ai_logic.md`, the decisions and parity documents, the web example
  `examples/ai_web` and a production verification kit.
