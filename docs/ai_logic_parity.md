# AI Logic parity with the JS, Android and iOS SDKs

This document compares the public API and the behaviour of the Firebase AI Logic clients of three official SDKs with `firebase_ai_dart` (`firebase_ai/firebase_ai_dart`), feature by feature:

- **JS**: `packages/ai` of firebase-js-sdk at `a086865` (`@firebase/ai` 3.1.0). It is the reference for the protocol and for request and response shapes.
- **Android**: `ai-logic/firebase-ai` of firebase-android-sdk at `2cfdd03` (firebase-ai 18.2.1).
- **iOS**: `FirebaseAI` of firebase-ios-sdk at `cef246f` (FirebaseAILogic 13.3.0).
- **C++**: firebase-cpp-sdk at `09d2e7a` has no AI Logic client, so it has no column.
- **Dart**: `firebase_ai_dart` 0.1.0 and the `FirebaseAI` it describes. The Dart column states the behaviour of the package; it was checked against the code. The package has not run against a production project yet; `firebase_ai/firebase_ai_dart/tool/verify_production.dart` is the check for that. To read a row quickly, start with the Dart and Notes columns.

The three SDKs were read as source clones on 2026-11-28; their code was read, not run. Line numbers will drift. The reasons for each departure from upstream, the alternative that was rejected and the test that pins it are in [ai_logic_decisions.md](ai_logic_decisions.md); the notes below name them as "Decisions row N", and "decisions P1" to "decisions P3" for the choices that bind Live in 0.2.0. The guide is [guides/ai_logic.md](guides/ai_logic.md).

The Status column compares the Dart behaviour with the SDK named in the cell, or with all three when it names none:

- **same**: the behaviour of the SDK named in the cell, or of all three
- **different**: a deliberate change, with the reason in the notes
- **missing**: not in 0.1.0; the notes say whether it is planned, and for which release
- **won't do**: the notes give the reason

Path shorthand:

- `J:` is JS `packages/ai/src`.
- `A:` is Android `ai-logic/firebase-ai/src/main/kotlin/com/google/firebase/ai`, `AT:` is `A:type`, and `AC:` is the module root `ai-logic/firebase-ai`.
- `I:` is iOS `FirebaseAI/Sources`.

## Summary

150 feature rows in 13 groups.

| Status | Rows |
|---|---|
| same | 76 |
| different | 50 |
| missing | 10 |
| won't do | 14 |

## What the Dart package is for

The official clients are JS (browser and Node), Android, iOS and FlutterFire `firebase_ai`. FlutterFire's package is Dart, but it depends on the Flutter plugins `firebase_core`, `firebase_app_check` and `firebase_auth` and declares only Android, iOS, macOS and web. `firebase_ai_dart` is an AI Logic client for the Dart VM (macOS, Windows, Linux: servers, command-line tools, desktop) and the web (dart2js, dart2wasm), with no Flutter dependency. It talks to the same proxy, `firebasevertexai.googleapis.com`, over REST and server-sent events; no SDK uses gRPC for AI Logic.

## Instance, backends and settings

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Get an instance | `getAI(app, options)` J:api.ts:90 | `FirebaseAI.getInstance(app, backend, useLimitedUseAppCheckTokens)` A:FirebaseAI.kt:247-278 | `FirebaseAI.firebaseAI(app:backend:useLimitedUseAppCheckTokens:)` I:FirebaseAI.swift:48 | `FirebaseAI.googleAI(app:, ...)` or `FirebaseAI.agentPlatform(app:, location:, ...)`; sends nothing; `app` is required | different | FlutterFire's call shape without its default app (decisions, alternatives: "Public API shape"). Configuration is immutable and passed in. |
| Instance cache | one per app and backend J:helpers.ts:31-33; a second `getAI` with another limited-use flag throws `already-initialized` J:api.ts:106-118 | keyed by backend and limited-use flag A:FirebaseAIMultiResourceComponent.kt:60 | keyed by app, backend and flag I:FirebaseAI.swift:199,308 | none: two calls give two independent instances | different | No global instance cache (decisions, alternatives: "Instances"). |
| Gemini Developer API backend | `GoogleAIBackend` J:backend.ts:62-83 | `GenerativeBackend.googleAI()` AT:GenerativeBackend.kt:28 | `Backend.googleAI()` I:Types/Public/Backend.swift:38 | `FirebaseAI.googleAI`; model path `/v1beta/projects/{projectId}/models/{name}` | same | |
| Agent Platform backend | `AgentPlatformBackend(location?)`, default `global` J:backend.ts:94-114, J:constants.ts:22 | `GenerativeBackend.agentPlatform(location = "global")` AT:GenerativeBackend.kt:38 | `Backend.agentPlatform(location: "global")` I:Types/Public/Backend.swift:28 | `FirebaseAI.agentPlatform(location: 'global')`; path `.../locations/{location}/publishers/google/models/{name}` | same | |
| Location check | none | blank or containing `/` throws `InvalidLocationException` AT:GenerativeBackend.kt:39-40 | `fatalError` on empty, whitespace or `/` I:FirebaseAI.swift:274-281 | `ArgumentError` at construction unless it matches `^[a-z0-9]+(-[a-z0-9]+)*$` | different | Decisions row 19: the location goes into the URL path; a thrown error replaces iOS's crash. |
| Required app options | `no-api-key`, `no-project-id`, `no-app-id` J:models/utils.ts:32-47 | read, not checked A:FirebaseAI.kt:116-121 | `fatalError` without project id or API key I:FirebaseAI.swift:236-239 | a missing or empty API key, app id or project id is a `StateError` at the first call that needs it; a malformed one an `ArgumentError` at construction | different | Decisions row 20: an app can construct an instance it never calls. There is no `invalid-app-config` code. |
| Host and API version | `https://firebasevertexai.googleapis.com`, `v1beta` J:constants.ts:24-29 | the same AT:RequestOptions.kt:28-29 | the same in release builds I:Types/Internal/APIConfig.swift:74,106 | the same; the version is one constant | same | Moving to `v1` is a minor release, made after the production verification kit passes on it. |
| Base URL override | `RequestOptions.baseUrl` J:types/requests.ts:455, J:requests/request.ts:99-103 | internal only AT:RequestOptions.kt:28 | DEBUG-only endpoints I:Types/Internal/APIConfig.swift:76-97 | `serverOrigin`, `@visibleForTesting`: https, or http to a loopback host | different (JS) | For tests only; a fixed, checked origin keeps tokens away from other hosts (Decisions row 9). |
| Pre-minted App Check token | `FirebaseServerApp` `settings.appCheckToken` J:models/utils.ts:57-61 | - | - | none; tokens come only from `app.appCheckProvider` | won't do | Dart has no `FirebaseServerApp`; a server installs a custom `AppCheckTokenProvider`. |
| Library version registration | `registerVersion` J:index.ts:44-46 | `LibraryVersionComponent` `fire-ai` A:FirebaseAIRegistrar.kt:59,63 | - (the version goes in the client header only) | none | won't do | No platform logging service; the client header carries the version. |
| Injected HTTP client | - (global `fetch`) | internal engine A:common/APIController.kt:111-124 | internal `URLSession` I:GenerativeModel.swift:88 | `httpClient:`; it must abort, must not retry and must not follow redirects | different | Decisions row 21: needed for tests and proxies on the VM. A retrying client bills a generation twice; the README says so. |
| `close()` | internal `_delete` J:service.ts:59 | - | - | `close()`: idempotent, aborts requests in flight with `ai-closed`, closes the HTTP client it created; runs when the app is deleted | different | Decisions row 22: every client of this repository has a `close()`. |
| Logging | `@firebase/logger` J:logger.ts:20 | `android.util.Log`; Ktor logging in debug builds, redacting the key A:common/APIController.kt:161-165 | `AILog`, `-FIRDebugEnabled` I:AILog.swift | an `AILogger` constructor argument, silent when absent; never a token, the key, a body, a prompt or a response | different | Decisions row 23: Remote Config's pattern; no global switch. |

## Generative model

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Model factory | `getGenerativeModel(ai, params, requestOptions)` J:api.ts:142 | `generativeModel(modelName, generationConfig, safetySettings, tools, toolConfig, systemInstruction, requestOptions)` A:FirebaseAI.kt:70 | `generativeModel(modelName:...)` I:FirebaseAI.swift:81 | `generativeModel(model:, safetySettings, generationConfig, tools, toolConfig, systemInstruction, requestTimeout, streamIdleTimeout)` | same | |
| Default model name | `gemini-3.5-flash-lite` for hybrid only J:constants.ts:42, J:api.ts:163 | none | none | none; `model` is required | won't do | Model names change between releases. |
| Model name rules | Developer API: always `models/{name}`, so `models/x` becomes `models/models/x`; Agent Platform passes other `/` forms through J:models/ai-model.ts:89-111 | string template, no check A:FirebaseAI.kt:116-121 | `fatalError` on empty, whitespace or `/` I:FirebaseAI.swift:256-263 | `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`, optionally prefixed `models/`; anything else `ArgumentError` | different | Decisions row 6. The name goes into the URL path. |
| Tuned and custom model names | other `/` forms kept for Agent Platform J:models/ai-model.ts:102-104 | - | - (refuses `/`) | none: `ArgumentError` | missing | A non-goal of 0.1.0 that "can be added later" with per-segment checks; no phase is set. |
| Model name prefix warning | - | warns unless `gemini-` A:FirebaseAI.kt:123-131 | warns unless `gemini-` or `gemma-` I:FirebaseAI.swift:89-90 | none | missing | Could be added through the `AILogger`. |
| Readable model configuration | `model`, `generationConfig`, `safetySettings`, `tools`, `toolConfig`, `systemInstruction` J:models/generative-model.ts:55-62 | none public A:GenerativeModel.kt:70-72 | none public I:GenerativeModel.swift:29-56 | `model`, the plain name | same (Android, iOS) | |
| Configuration checks at creation | `unsupported` for budget with level, schema with JSON schema, or a schema without a JSON MIME type J:models/generative-model.ts:252-286 | builders throw for budget with level and for schema with JSON schema AT:ThinkingConfig.kt:92-96, AT:GenerationConfig.kt:235-237 | budget and level exclusive by initializer I:Types/Public/ThinkingConfig.swift:61,80 | budget and level exclusive by constructor (`withThinkingBudget`, `withThinkingLevel`); when the model is made, only the model name, the system instruction and the durations are checked; the safety settings, generation configuration, tools and tool configuration are checked at every call, model-level ones included | different | Client checks protect only the client and the URL; copied server rules drift (decisions, alternatives: "Request validation"). A bad model-level value fails at the first call, not at `generativeModel`. |
| Per-call configuration | request fields override the model's J:models/generative-model.ts:143-166 | - | internal only I:GenerativeModel.swift:263 | `safetySettings`, `generationConfig`, `tools`, `toolConfig` per call; they replace the model's values | same (JS) | Replace, not merge, as FlutterFire does. |
| Request timeout | 180 s, `RequestOptions.timeout` J:constants.ts:37, J:types/requests.ts:446-448 | 180 s, `timeoutInMillis` AT:RequestOptions.kt:42 | 180 s, `RequestOptions(timeout:)` I:GenerativeAIRequest.swift:34 | `requestTimeout` 180 s per model; `timeout` per call | same | What the deadline covers differs; see "Transport and bounds". |
| Per-call cancel | `SingleRequestOptions.signal` J:types/requests.ts:477-508 | coroutine cancellation | task cancellation I:GenerativeAIService.swift:128-130 | `abortTrigger` future on every call; the call fails with `cancelled` | same (JS) | The backend may still finish and bill the request; the README says so. |

## Calls

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| `generateContent` | J:models/generative-model.ts:143 | A:GenerativeModel.kt:83-118 | I:GenerativeModel.swift:134,144 | `Future<GenerateContentResponse> generateContent(Iterable<Content> prompt, {safetySettings, generationConfig, tools, toolConfig, timeout, abortTrigger})` | same | |
| Input shortcuts | a string or an array of strings and parts J:requests/request-helpers.ts:120 | `String` and `Bitmap` overloads, JPEG at quality 80 A:GenerativeModel.kt:107,118 | `PartsRepresentable`, images as JPEG I:PartsRepresentable+Image.swift | `Content.text`, `Content.multi`, `Content.inlineData(mimeType, bytes)`, `Content.model`, `Content.functionResponse`, `Content.functionResponses` and `Content.system`; no image codec | different | Decisions row 24: a Dart program has no platform image type; it passes bytes and a MIME type. |
| `generateContentStream` | `{stream, response}` J:models/generative-model.ts:174, J:types/responses.ts:46-49 | `Flow` A:GenerativeModel.kt:129-164 | `AsyncThrowingStream` I:GenerativeModel.swift:164,175 | single-subscription `Stream<GenerateContentResponse>`, with the arguments of `generateContent`; nothing is sent until it is listened to; argument errors are thrown before the stream is returned | same (Android, iOS) | |
| Aggregated stream response | the `response` promise J:requests/stream-reader.ts:94-137 | - | - | internal only | won't do | A public aggregate would fix the merge rules as API (decisions, alternatives: "Stream result"). A failed stream's exception carries it. |
| `countTokens` | J:models/generative-model.ts:229 | A:GenerativeModel.kt:224-257 | I:GenerativeModel.swift:199,208 | `Future<CountTokensResponse> countTokens(Iterable<Content>, {timeout, abortTrigger})` | same | |
| `countTokens` body, Developer API | `{generateContentRequest: {model, contents}}` J:googleai-mappers.ts:121-133 | the wrapper with the model's configuration, roles kept A:common/Request.kt:62-71 | the wrapper with the model's configuration, roles removed, `models/{name}` I:GenerativeModel.swift:208-232 | iOS's shape | same (iOS) | Decisions row 12: the count includes what `generateContent` sends. |
| `countTokens` body, Agent Platform | `{contents}` only J:methods/count-tokens.ts:42-47 | flat fields plus `model` A:common/Request.kt:73-80 | `contents`, `systemInstruction`, `tools`, `generationConfig` I:Types/Internal/Requests/CountTokensRequest.swift:73-83 | iOS's shape | same (iOS) | Decisions row 12. |
| `model` field in the generate body | none J:methods/generate-content.ts:48-60 | sent A:common/Request.kt:35-43 | only for `countTokens` I:GenerateContentRequest.swift:46-50 | none | same (JS, iOS) | The proxy accepts both. |
| `CountTokensResponse` | `totalTokens`, `promptTokensDetails` J:types/responses.ts:569 | AT:CountTokensResponse.kt:31 | missing values decode to 0 and `[]` I:Types/Internal/Requests/CountTokensRequest.swift:42-47 | `totalTokens`, `promptTokensDetails`, `raw` | same | |
| Typed structured output | - | `generateObject(JsonSchema<T>)`, `@Generable` and a KSP generator A:GenerativeModel.kt:184-210, A:annotations | - | none; the app sets `responseSchema` or `responseJsonSchema` and parses `text` | won't do | It needs code generation; Dart gets structured output through `responseSchema` JSON. |
| Checks before sending | chat message shape only J:requests/request-helpers.ts:103-115 | chat role only A:Chat.kt:240-249 | a failed image conversion throws when sent I:ModelContent.swift:22-30 | prompt not empty, every content has a part, no `system` role in a prompt, finite doubles; `ArgumentError`, thrown synchronously by the stream methods | different | Only checks that protect the client or the URL; the server decides the rest. |
| Values JSON cannot encode | `JSON.stringify` writes `null` for NaN and fails on a cycle at send time | - | - | a NaN or infinite number, a cycle, a map key that is not text, or an object with no working `toJson` in a prompt, a function argument or response, a schema or the settings is an `ArgumentError` naming the field and never the value, thrown before anything is sent | different (JS) | Decisions row 32. Android and iOS were not read for this row. |

## Content and parts

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Content and roles | `user`, `model`, `function`, `system` J:types/enums.ts:28, J:types/content.ts:24 | `Content(role = "user", parts)` AT:Content.kt:37 | `ModelContent(role: "user", parts:)` I:ModelContent.swift:132 | `Content(role, parts)` with factories; a null role is omitted | same | |
| System instruction | string, part or content, role `system` J:requests/request-helpers.ts:32 | role forced to `system` A:generativemodel/CloudGenerativeModelProvider.kt:117 | role removed I:GenerativeModel.swift:100-106 | `Content.system(...)`, role `system`; a `system` content in a prompt throws | same (JS, Android) | |
| Text part | J:types/content.ts:76 | AT:Part.kt:47 | I:Types/Public/Part.swift:30 | `TextPart` | same | |
| Inline data part | J:types/content.ts:117 | AT:Part.kt:232 | I:Types/Public/Part.swift:94 | `InlineDataPart(mimeType, bytes)`, base64 on the wire | same | No size check, as upstream; the server enforces its own limit, which the production verification kit measures (`tool/verify_production.dart`, check K12). |
| File data part | J:types/content.ts:168 | AT:Part.kt:452 | I:Types/Public/Part.swift:134 | `FileData(mimeType, fileUri)` | same | The client does not check which URI schemes a backend accepts; the production verification kit asks the server. |
| Function call part | J:types/content.ts:148,233 | AT:Part.kt:315 | I:Types/Public/Part.swift:164 | `FunctionCall(name, args, {id})` | same | |
| Function response part | `{id, name, response, parts}` J:types/content.ts:256-267 | `FunctionResponsePart(name, response, id, parts)` AT:Part.kt:375 | `FunctionResponsePart(name, response, functionId)` I:Types/Public/Part.swift:220 | `FunctionResponse(name, response, {id})`, sent with role `user`; `Content.functionResponse` builds it | same (iOS) | JS and Android also carry multimodal `parts` in a function response; Dart follows iOS. |
| Code execution parts | J:types/content.ts:179,189 | AT:Part.kt:98,146 | I:Types/Public/Part.swift:270,324 | `ExecutableCodePart({language, code})`, `CodeExecutionResultPart({outcome, output})`; the language and outcome are wire strings | same | |
| Thought flag and signature | `thought`, `thoughtSignature` J:types/content.ts:57-61 | `isThought`, `thoughtSignature` AT:Part.kt:34,50-51 | `isThought`, internal signature I:Types/Public/Part.swift:26,39 | `isThought` and `thoughtSignature` on every part, read and written back | same | A reply sent back without its signature can end with `MISSING_THOUGHT_SIGNATURE`. |
| Video metadata | `videoMetadata` J:types/content.ts:131; the Developer API mapper refuses it in responses J:googleai-mappers.ts:174-185 | - | - | none | missing | Not in 0.1.0; no phase set. |
| Speech metadata on text | `speechMetadata` J:types/content.ts:100 | `speechMetadata`, preview AT:Part.kt:52 | internal I:Types/Public/Part.swift:35 | none | missing | Not in 0.1.0; no phase set. |
| Unknown parts | an untyped part before tagging J:types/content.ts:49 | - | dropped with a log I:ModelContent.swift:246-251 | `UnknownPart(data)`, kept and written back unchanged; inline data that is not valid base64 becomes one too; a part with no keys is dropped | different | New part kinds survive a chat round trip (decisions, alternatives: "Unknown response data"). |

## Generation configuration and safety

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| `GenerationConfig` fields | 15 fields J:types/requests.ts:162-239 | the same 15 AT:GenerationConfig.kt:72 | 14, no `responseJsonSchema` I:GenerationConfig.swift:21-60 | the same 15 | same (JS, Android) | |
| `topK` type | a number, rounded with a warning for the Developer API J:googleai-mappers.ts:71-82 | `Int` | `Int` | `int` | same (Android, iOS) | An integer needs no rounding. |
| Thinking configuration | `thinkingBudget`, `thinkingLevel`, `includeThoughts` J:types/requests.ts:843 | builder AT:ThinkingConfig.kt:27 | two initializers I:Types/Public/ThinkingConfig.swift:61,80 | `ThinkingConfig.withThinkingBudget` and `.withThinkingLevel`, `includeThoughts` | same (iOS) | |
| Image configuration | enums: 14 aspect ratios, 4 sizes J:types/enums.ts:295-336 | 10 aspect ratios AT:ImageConfig.kt:28 | 14 aspect ratios I:Types/Public/ImageConfig.swift:31 | `ImageConfig(aspectRatio, imageSize)` as strings | different | Decisions row 25: values are added server-side; a string needs no client release. |
| Response modalities | `TEXT`, `IMAGE`, `AUDIO` J:types/enums.ts:409 | AT:ResponseModality.kt:24 | I:Types/Public/ResponseModality.swift | `ResponseModality { text, image, audio }` | same | |
| Speech configuration, one voice | J:types/requests.ts:950 | AT:SpeechConfig.kt:85 | `SpeechConfig(voiceName:languageCode:)` I:Types/Public/SpeechConfig.swift:48 | `SpeechConfig({languageCode, voiceName})` | same | |
| Multi-speaker speech | `MultiSpeakerSpeechConfig` J:types/requests.ts:962-989 | `MultiSpeakerVoiceConfig`, `SpeakerVoiceConfig` AT:SpeechConfig.kt:31,60 | `SpeechConfig(multiSpeakerVoiceConfig:)` I:Types/Public/SpeechConfig.swift:77 | none | missing | Not in 0.1.0; no phase set. |
| Safety settings | `{category, threshold, method}` J:types/requests.ts:130 | AT:SafetySetting.kt:30 | I:Safety.swift:217 | `SafetySetting(category, threshold, [method])` | same | |
| `method` on the Developer API | `unsupported` before sending J:googleai-mappers.ts:59-69 | `InvalidStateException` before sending A:generativemodel/CloudGenerativeModelProvider.kt:104-112 | no check | `FirebaseAIException('unsupported')` before sending | same (JS, Android) | The production verification kit (check K14) asks the server whether it accepts the field; the refusal is removed if it does. |
| Harm categories | four J:types/enums.ts:34-39 | four plus civic integrity, four image categories and `UNKNOWN` AT:HarmCategory.kt:71-101 | five, with civic integrity I:Safety.swift:240-252 | four; any other string decodes as `unknown`, which cannot be sent | same (JS) | Android's and iOS's extra categories cannot be set. |
| Thresholds and methods | five thresholds, two methods J:types/enums.ts:51-96 | AT:HarmBlockThreshold.kt:23, AT:HarmBlockMethod.kt:26 | I:Safety.swift:152-181 | `HarmBlockThreshold` (five), `HarmBlockMethod` (two) | same | |

## Tools and schema

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Function declarations | `{name, description, parameters}` J:types/requests.ts:531,659 | `Tool.functionDeclarations` AT:Tool.kt:72, AT:FunctionDeclaration.kt:55 | `Tool.functionDeclarations` I:Tool.swift:220, `FunctionDeclaration` I:Tool.swift:41 | `Tool.functionDeclarations([FunctionDeclaration(name, description, {parameters})])` | same | Manual function calling only in 0.1.0. |
| Search, code execution, URL context and Maps tools | J:types/requests.ts:515-520 | AT:Tool.kt:97-154 | I:Tool.swift:242-271 | `Tool.googleSearch()`, `.codeExecution()`, `.urlContext()`, `.googleMaps()`, passed through | same | |
| Tool configuration | mode `AUTO`, `ANY`, `NONE`, `allowedFunctionNames` J:types/requests.ts:768-788 | AT:ToolConfig.kt:27, AT:FunctionCallingConfig.kt:27 | I:Tool.swift:121-148 | `ToolConfig({functionCallingConfig, retrievalConfig})`; `FunctionCallingConfig({mode, allowedFunctionNames})` with `FunctionCallingMode { auto, any, none }` | same | |
| Retrieval configuration | `{latLng, languageCode}` J:types/requests.ts:794 | AT:RetrievalConfig.kt:27 | a `CLLocationCoordinate2D` I:Tool.swift:170 | `RetrievalConfig({latLng: LatLng(latitude:, longitude:), languageCode})` | same | |
| Schema builders | `Schema.string`, `integer`, `number`, `boolean`, `enumString`, `array`, `object`, `anyOf` J:requests/schema-builder.ts:110-160 | adds `long`, `double`, `float` AT:Schema.kt:62-322 | adds `float`, `double` I:Types/Public/Schema.swift:176-450 | `Schema.string`, `enumString`, `integer`, `number`, `boolean`, `array`, `object`, `anyOf` | same (JS) | The number variants are `Schema.number(format:)`. |
| Optional properties | all required unless listed; an unknown name throws `invalid-schema` J:requests/schema-builder.ts:289-331 | `optionalProperties` AT:Schema.kt:228 | an unknown name is `fatalError` I:Types/Public/Schema.swift:404-414 | `required` is the property keys minus `optionalProperties`; `Schema.object` throws `ArgumentError` (name `optionalProperties`) for a name that is not a property | different | JS throws `invalid-schema` and iOS stops with `fatalError`; Dart's error is an `ArgumentError`, matched by exact name. |
| Schema type case | lower case J:types/schema.ts:26 | upper case AT:Schema.kt:67 | upper case I:Types/Internal/DataType.swift:20 | upper case, the proto enum names | same (Android, iOS) | The proxy accepts both (inferred). |
| JSON Schema output | `responseJsonSchema` J:types/requests.ts:162-239 | typed `JsonSchema<T>` AT:JsonSchema.kt:45 | - | `JsonSchema(json)`, sent verbatim | same (JS) | |

## Responses

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Response object | `candidates`, `promptFeedback`, `usageMetadata` J:types/responses.ts:106 | adds `modelVersion`, `inferenceSource` AT:GenerateContentResponse.kt:31-38 | adds `modelVersion` I:GenerateContentResponse.swift:63-80 | `candidates`, `promptFeedback`, `usageMetadata`, `raw` | same (JS) | `raw` keeps fields the version does not model. |
| `modelVersion` | - | AT:GenerateContentResponse.kt:38 | default `unknown-model-version` I:GenerateContentResponse.swift:74-80 | only in `raw` | missing | Not in 0.1.0; readable through `raw`. |
| `text` accessor | text parts joined with `''` J:requests/response-helpers.ts:223 | joined with a space AT:GenerateContentResponse.kt:52 | joined with a space I:GenerateContentResponse.swift:191 | non-thought text parts of the first candidate joined with `''`; null when none | same (JS) | |
| Other accessors | `thoughtSummary()`, `functionCalls()`, `inlineDataParts()` J:requests/response-helpers.ts:152-200 | AT:GenerateContentResponse.kt:63-89 | I:GenerateContentResponse.swift:108-140 | `thoughtSummary`, `functionCalls`, `inlineDataParts` getters | same | Only the first candidate is examined, as in JS. |
| Finish reasons that throw | accessors throw for 16 reasons J:requests/response-helpers.ts:280-302 | any reason but `STOP` throws on receipt, `MAX_TOKENS` included A:common/APIController.kt:498-502 | first candidate not `STOP` throws on receipt I:GenerativeModel.swift:290-294 | JS's rule: the four accessors throw `response-error` for the 16; `MAX_TOKENS`, `OTHER` and `unknown` never throw | same (JS) | Not a departure, as JS is the reference. A billed partial answer stays usable (decisions, alternatives: "Finish reasons"). |
| Blocked prompt | accessors throw on any `promptFeedback` J:requests/response-helpers.ts:138-149 | `PromptBlockedException` on receipt A:common/APIController.kt:497 | `promptBlocked` on receipt I:GenerativeModel.swift:286-288 | with no candidate, the accessors throw only when `blockReason` is set | different | Decisions row 18: every event is emitted, so JS's rule would make `chunk.text` throw on a harmless chunk. |
| Candidate fields | J:types/responses.ts:181-190 | AT:Candidate.kt:47 | I:GenerateContentResponse.swift:197-217 | `index`, `content`, `finishReason`, `finishMessage`, `safetyRatings`, `citationMetadata`, `groundingMetadata`, `urlContextMetadata`, `raw` | same | |
| Candidate index | only candidate 0 gets a default J:requests/response-helpers.ts:111-116 | no index field AT:Candidate.kt:47 | no index field | a missing `index` gets its list position | different (JS) | Decisions row 15. |
| Finish reason values | 19 values J:types/enums.ts:205 | the same plus `UNKNOWN` AT:Candidate.kt:311 | open enum I:GenerateContentResponse.swift:285 | 19 values plus `unknown` | same | |
| Prompt feedback and block reasons | J:types/responses.ts:166, J:types/enums.ts:176 | AT:PromptFeedback.kt:31,53 | I:GenerateContentResponse.swift:376 | `PromptFeedback`, `BlockReason` with `unknown` | same | |
| Safety ratings | J:types/responses.ts:538 | `probabilityScore` defaults to 0 AT:Candidate.kt:169 | I:Safety.swift:24-53 | `SafetyRating` with nullable fields | same (JS) | |
| Developer API safety defaults | invents `HARM_SEVERITY_UNSUPPORTED` and scores of 0 J:googleai-mappers.ts:162-171,212-218 | - | - | missing fields stay null | different (JS) | Decisions row 7. |
| Citations | `citationSources` renamed to `citations` for the Developer API J:googleai-mappers.ts:153-158 | AT:Candidate.kt:217-252 | decodes both keys I:GenerateContentResponse.swift:675-684 | renamed in the backend mapper; `publicationDate` only when year, month and day are valid | same | |
| Grounding metadata | web and Maps chunks, supports, queries, widget token J:types/responses.ts:241-418 | no Maps `text`, no widget token AT:Candidate.kt:468-640 | I:GenerateContentResponse.swift:430 | every JS field | same (JS) | |
| URL context metadata | J:types/responses.ts:425-505 | AT:Candidate.kt:666-730 | I:Types/Public/URLContextMetadata.swift:18 | `UrlContextMetadata`, `UrlRetrievalStatus` with `unknown` | same | |
| Usage metadata | ten fields J:types/responses.ts:117-147 | AT:UsageMetadata.kt:36 | I:GenerateContentResponse.swift:20-59 | the same ten, nullable | same | |
| Unknown fields and values | any string accepted | `UNKNOWN` members, unknown keys ignored A:common/APIController.kt:91-97 | open enums, logged | a field of the wrong type is absent and stays in `raw`; unknown enum strings are `unknown` | same | |

## Streaming

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Endpoint | `:streamGenerateContent?alt=sse` J:requests/request.ts:105-110 | A:common/APIController.kt:245 | I:GenerateContentRequest.swift:79 | the same | same | |
| SSE parsing | one `data:` line per event, a regex J:requests/stream-reader.ts:40 | line by line, `data:` removed A:common/util/ktor.kt:48-54,81-86 | `data:` lines; other lines kept as an error body I:GenerativeAIService.swift:100-119 | the shared `SseDecoder`: full SSE grammar, data over several lines, 64 MiB per event, 256 MiB per stream | different | Decisions row 9: no SDK caps a stream. A document split over several `data:` lines fails JS's regex. |
| UTF-8 and leftover text | strict UTF-8; leftover text is `parse-failed` J:requests/stream-reader.ts:57-59,191-197 | - | leftover text parsed as an error I:GenerativeAIService.swift:117-118 | strict UTF-8; a body ending inside an event is `parse-failed` | same (JS) | |
| Error inside a 200 stream | - | - | non-`data:` lines become an error at the end I:GenerativeAIService.swift:112-119 | an event with a top-level `error` becomes the exception of its envelope; the stream closes | different | Decisions row 27: an error must never be read as a chunk (row 1 for the non-200 case). An event with no `error.code` has `httpStatus` null, like a local failure. |
| Which events are emitted | events without parts, finish reason, citations or URL context are hidden J:requests/stream-reader.ts:164-172 | every chunk | chunks with empty candidates skipped I:GenerativeModel.swift:345-351 | every event that decodes | different (JS, iOS) | Decisions row 3: JS hides the final usage event. |
| Aggregation | last chunk's values, overwritten with undefined; role `user`; empty text parts dropped J:requests/stream-reader.ts:235-315 | - | chat merges adjacent text parts I:History.swift:47 | last non-null value per field; role is the first one seen, else `model`; an empty text part is dropped unless it has a signature; text parts are not merged | different | Decisions row 15. |
| Usage in the aggregate | dropped J:requests/stream-reader.ts:239-241 | - | - | the last non-null one | different | Decisions row 3. |
| Empty part object | `invalid-content` during aggregation J:requests/stream-reader.ts:298-304 | - | - | dropped | different | Decisions row 11: JS fails after the chunks were shown. |
| Non-200 answer to a stream | an error before the body is read J:requests/request.ts:237 | A:common/APIController.kt:427 | whole body parsed as an error I:GenerativeAIService.swift:81-96 | read with a 64 KiB cap, then the error described under "Errors" | same | |
| Stream deadline | the timer is cleared at the headers; nothing bounds the body J:requests/request.ts:307-310 | Ktor request timeout; socket timeout at least 180 s A:common/APIController.kt:154-156 | `timeoutInterval` 180 s I:GenerativeAIService.swift:147 | the call's deadline until the headers, then two idle bounds of `streamIdleTimeout` (180 s): no bytes, and no event; comments do not extend them; a per-call `timeout` replaces the deadline and both idle bounds | different | Decisions row 13: a stalled stream would otherwise hang and block a chat. |
| Stream cancel | `AbortSignal` J:types/requests.ts:508 | coroutine cancellation | task cancellation I:GenerativeAIService.swift:128-130 | cancelling the subscription aborts the request and is not an error; `abortTrigger` emits `cancelled`; `close()` emits `ai-closed` | same | |
| Partial answer on failure | - | - | - | the exception's `response` holds the aggregate of the emitted chunks | different | Decisions row 28: a billed partial answer is not lost. |

## Chat

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Start a chat | `startChat(params)` J:models/generative-model.ts:204 | `startChat(history)` A:GenerativeModel.kt:213 | `startChat(history:)` I:GenerativeModel.swift:181 | `startChat({history, safetySettings, generationConfig})` | same | |
| Per-chat tools, tool config and system instruction | `StartChatParams` J:types/requests.ts:388-393 | - | - | the model's | same (Android, iOS) | A chat may set its own safety settings and generation config only. |
| Send a message | `sendMessage`, `sendMessageStream` J:methods/chat-session.ts:139,151 | A:Chat.kt:68,149 | I:Chat.swift:46-75 | `sendMessage(Content, {timeout, abortTrigger})`, `sendMessageStream(...)` | same | |
| Read the history | async `getHistory()`, waits for sends J:methods/chat-session-base.ts:93-95 | public mutable list A:Chat.kt:51 | get and set I:Chat.swift:30 | `history`: an unmodifiable copy, synchronous | different (Android, iOS) | Decisions row 26: only a successful turn changes the history; an app that wants another history starts a new session. |
| Initial history checks | roles, parts, order and a per-role part table J:methods/chat-session-helpers.ts:25-148 | none | none | first role `user`; roles `user`, `model`, `function`; parts present; turns alternate; no part table | different (JS) | Decisions row 5: JS rejects image and code replies a session itself stored. |
| Message role | sent as `user` J:requests/request-helpers.ts:62 | must be `user`; `function` warns A:Chat.kt:240-249 | a missing role becomes `user` I:Chat.swift:148-155 | `user` or null, else `ArgumentError` | same (Android) | |
| Function responses mixed with other parts | `invalid-content` J:requests/request-helpers.ts:103-108 | - | - | `ArgumentError` | same (JS) | |
| Concurrent sends | queued J:methods/chat-session-base.ts:141-149 | a second send throws `InvalidStateException` A:Chat.kt:251-257 | not serialized; the history has a lock I:History.swift:18 | queued; a stream takes its slot when listened to; deadlines count from the call | same (JS) | A stream never listened to blocks nothing. |
| History update rule | unary appends the message even with no candidate; blocked candidates are appended J:methods/chat-session-base.ts:183-200,216-217, J:methods/chat-session-base.ts:315-336 | appended only on success; any reason but `STOP` throws first A:Chat.kt:93,165-170 | appended on success I:Chat.swift:99-104,131-142 | message and reply appended together, only when the first candidate has parts and no blocking finish reason; `MAX_TOKENS` and `OTHER` replies are appended | different | Decisions row 4: one rule for both send kinds; JS's code contradicts its own documentation. |
| Empty text part in a stored reply | the reply parts are stored as received J:methods/chat-session-base.ts:189-193 | - | - | an empty text part without a `thoughtSignature` is dropped from the reply before it is stored, for both send kinds; a reply of only such parts is not stored; the decoder keeps `TextPart('')` | different (JS) | Decisions row 33. Android and iOS were not read for this row. |
| History size bound | none | none | none | none; the README advises trimming | same | |

## Headers and tokens

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| API key | `x-goog-api-key` J:requests/request.ts:162 | A:common/APIController.kt:267 | I:Extensions/Internal/FirebaseInfo+Headers.swift:44 | `X-Goog-Api-Key` | same | |
| Client header | `gl-js/<v> fire/<v>`, plus `hybrid` J:requests/request.ts:140-156 | `gl-kotlin/<v>-ai fire/<v>` A:GenerativeModel.kt:321 | `gl-swift/5 fire/<v>` I:Constants.swift:21-24 | `gl-dart/<Dart runtime> fire/<packageVersion>` in `X-Goog-Api-Client` | same | The production verification kit (check K13) checks that the server does not treat the version differently. |
| App id header | `X-Firebase-Appid` when data collection is on J:requests/request.ts:163-165 | `X-Firebase-AppId` and `X-Firebase-AppVersion` when on A:common/APIController.kt:271-274 | the same two I:Extensions/Internal/FirebaseInfo+Headers.swift:76-80 | `X-Firebase-AppId` when `isAutomaticDataCollectionEnabled` is true at the request; an empty app id then throws `StateError` | same (JS) | Read per request, so turning data collection off takes effect at once. |
| Platform identity headers | none | `X-Android-Package`, `X-Android-Cert` A:common/APIController.kt:269-270 | `x-ios-bundle-identifier` I:Extensions/Internal/FirebaseInfo+Headers.swift:48 | none | won't do | A value typed by a desktop, server or web build would be a false claim to the key restriction. |
| App Check header | `X-Firebase-AppCheck` J:requests/request.ts:166-176 | A:common/AppCheckHeaderProvider.kt:37-55 | I:Extensions/Internal/FirebaseInfo+Headers.swift:56-67 | `X-Firebase-AppCheck` through `TokenSource` | same | |
| App Check token failure | the token is sent, with a warning J:requests/request.ts:169-174 | sent, logged A:common/AppCheckHeaderProvider.kt:49-55 | sent, logged I:Extensions/Internal/FirebaseInfo+Headers.swift:61-66 | the placeholder or a held token is forwarded, warned once; the call proceeds | same | |
| No App Check provider | no header | no header, logged A:common/AppCheckHeaderProvider.kt:38 | no header | no header; one `info` line at the first request | same | Enforcement is a project setting, so the client does not refuse. |
| Limited-use tokens | `getLimitedUseToken()` J:models/utils.ts:63-65 | `limitedUseToken` A:common/AppCheckHeaderProvider.kt:41-42 | I:Types/Internal/AppCheck.swift:31 | `useLimitedUseAppCheckTokens`; one token per request, every chat send included | same | |
| Failed limited-use mint | the call fails J:models/utils.ts:63-65 | placeholder sent A:common/AppCheckHeaderProvider.kt:49-55 | placeholder sent I:Types/Internal/AppCheck.swift:72-75 | a placeholder token that the provider returns together with an error is sent; a provider that throws sends no header; the call proceeds | different (JS) | Decisions row 17a: the four products share one rule for token failures. |
| Provider that cannot mint limited-use tokens | - | - | throws I:Types/Internal/AppCheck.swift:31-47 | no header, warned once; the call proceeds | different (iOS) | Decisions row 17b. |
| Auth header | `Authorization: Firebase <token>` J:requests/request.ts:178-183 | A:common/AppCheckHeaderProvider.kt:58-66 | I:Extensions/Internal/FirebaseInfo+Headers.swift:70-73 | `Authorization: Firebase <ID token>` | same | |
| Auth token failure | the call fails J:requests/request.ts:178-180 | logged; sent without it A:common/AppCheckHeaderProvider.kt:66 | the call fails I:Extensions/Internal/FirebaseInfo+Headers.swift:70-71 | `unauthenticated` before anything is sent when the provider fails; `failed-precondition` for a token over 8192 characters | same (JS, iOS) | |
| Token wait | none | 10 s for all headers; on timeout none is sent A:common/APIController.kt:291-298, A:common/AppCheckHeaderProvider.kt:33 | none | 10 s per provider: an Auth timeout fails with `unavailable`, an App Check timeout sends no header; the call's deadline covers the wait | different | A slow App Check provider must not remove the user's identity (decisions, alternatives: "Token failures"). |
| After a 401 | nothing | nothing | nothing | the Auth token is invalidated when one was sent; no resend | different | The next request gets a fresh token. A resend could bill twice; the production verification kit (check K10) asks whether the proxy answers 401 after generating. |
| Where tokens may go | any URL, `baseUrl` included | the fixed endpoint | the fixed endpoints | only to the checked origin: https, or http to loopback | different | Decisions row 9. |

## Errors

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Error type | `AIError` with `code` and `customErrorData` J:errors.ts:27-38 | abstract `FirebaseAIException` with subclasses AT:Exceptions.kt:25 | `GenerateContentError` I:GenerateContentError.swift:18-29 | `FirebaseAIException extends FirebaseException`, plugin `firebase_ai`, with `httpStatus`, `serverStatus`, `serverMessage`, `reason`, `retryAfter`, `response` and `cause` | different | Decisions row 29: FlutterFire's class name; one class with codes. |
| Error codes | 15 codes J:types/error.ts:65-113 | classes AT:Exceptions.kt:87-250 | four cases I:GenerateContentError.swift:18-29 | the canonical status codes plus `api-not-enabled`, `parse-failed`, `response-too-large`, `response-error`, `unsupported`, `ai-closed`; `firebaseAIExceptionCodes` lists them | different | JS's single `fetch-error` hides the status (decisions, alternatives: "Error codes"). |
| Non-2xx answers | `fetch-error` with the status J:requests/request.ts:237-289 | by message, status not kept A:common/APIController.kt:427-482 | internal `BackendError` with the status I:Types/Internal/Errors/BackendError.swift:17-21 | every non-2xx is an exception; the code from the envelope's `status`, else from the HTTP status; `httpStatus` kept | different | Decisions row 1 (FlutterFire decodes 4xx bodies as responses). |
| API not enabled | 403 with `SERVICE_DISABLED` and an English link description J:requests/request.ts:250-268 | `SERVICE_DISABLED` with domain `googleapis.com`; a console message for this service A:common/APIController.kt:463-491 | detected and logged I:Errors.swift:37-44 | `api-not-enabled` only for `firebasevertexai.googleapis.com`; another service gives `permission-denied` with `reason` | different (JS) | Decisions row 8. |
| Codes from message text | - | "API key not valid", "quota", location, "genai config not found" A:common/APIController.kt:446-462 | - | never; `reason` from the ErrorInfo detail | different (Android) | Decisions row 8: a reworded message breaks the match. |
| Retry delay | none | none | none | `retryAfter` from `RetryInfo` or `Retry-After`, clamped to 0 to 24 h; never waited on | different | Decisions row 14. |
| HTML 404 on Agent Platform | `fetch-error` | `ServerException` naming the location A:common/APIController.kt:430-436 | parse error | `not-found` with the hint "check the location" | same (Android) | |
| Timeout | `AbortError` "Timeout has expired." J:requests/request.ts:203-209 | `RequestTimeoutException` AT:Exceptions.kt:170 | wrapped in `internalError` I:GenerativeModel.swift:397-402 | `deadline-exceeded`, `httpStatus` null | different | Decisions row 30: one code; a null `httpStatus` tells a local timeout from the server's. |
| Malformed success body | `parse-failed` J:requests/stream-reader.ts:211-216 | `SerializationException` A:common/APIController.kt:494-496 | decoding error | `parse-failed`: not a JSON object, invalid UTF-8, nesting over 128 | same (JS) | |
| Server text in messages | status text, message and details J:requests/request.ts:280-287 | the raw message | the message | `serverMessage`, sanitized, at most 1 KiB; never a token, the key, a body, a prompt or a URL with a query | different | Decisions row 9 (redaction). |
| Request URL in errors | "Error fetching from {url}" J:requests/request.ts:282,300 | - | - | never | different | Decisions row 31: errors never carry the URL, so a `?key=` cannot leak. |

## Transport and bounds

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Unary deadline | cleared at the headers J:requests/request.ts:307-310 | Ktor request timeout A:common/APIController.kt:154 | idle `timeoutInterval` I:GenerativeAIService.swift:147 | from the call until the whole body is read, token wait included | different (JS) | Decisions row 2: a stalled body would otherwise hang. |
| Response caps | none | none | none | 64 MiB for `generateContent`, 1 MiB for `countTokens`; error bodies cut at 64 KiB | different | Decisions row 9. Whether a 4K image fits is checked by the production verification kit (check K12). |
| JSON depth | none | none | none | 128 levels, else `parse-failed` | different | Decisions row 9. |
| Redirects | the `fetch` default | the client default | the `URLSession` default | refused; a 3xx is `unavailable` | different | Decisions row 9. |
| Timer clamp | - | - | - | every timeout is clamped to 2^31 - 1 ms (about 24.8 days) before a timer is made, so a very long value cannot overflow a browser timer | different | No upstream equivalent, so not a departure and no decisions row: a browser fires a longer timer at once. |
| Retries | none | none | none | none | same | A retried generation is billed again. |

## Later phases and not planned

| Feature | JS | Android | iOS | Dart | Status | Notes |
|---|---|---|---|---|---|---|
| Live API | `getLiveGenerativeModel` J:api.ts:210 | `liveModel` A:FirebaseAI.kt:195 | `liveModel` I:FirebaseAI.swift:168 | none in 0.1.0 | missing | Phase 2: 0.2.0 plans it. |
| Live credentials | key in the URL only J:requests/request.ts:115-123 | key in the URL plus token headers A:common/APIController.kt:221-223 | key and tokens in headers I:Types/Internal/Live/LiveSessionService.swift:388-408 | none in 0.1.0 | missing | Phase 2: 0.2.0 plans it. Planned: on the VM the key goes in `x-goog-api-key` with the full header set; on the web it goes in the URL with no tokens, because a browser cannot set upgrade headers (decisions P1 and P2). |
| Server prompt templates | `getTemplateGenerativeModel` J:api.ts:232 | `templateGenerativeModel` A:FirebaseAI.kt:162 | `templateGenerativeModel` I:FirebaseAI.swift:135 | none in 0.1.0 | missing | Phase 2: 0.2.0 plans it. |
| Automatic function calling | `functionReference`, cap 10, calls in parallel J:methods/chat-session-base.ts:152-213,429 | `AutoFunctionDeclaration`, cap 10, throws past it A:Chat.kt:84-86 | - | none in 0.1.0 | missing | Phase 2: 0.2.0 plans it. Planned: a function that throws fails the send, and its error text never reaches the model (decisions P3). |
| Audio conversation helper | `startAudioConversation` J:methods/live-session-helpers.ts:407 | `startAudioConversation` AT:LiveSession.kt:122 | - | none | won't do | Needs platform audio; belongs in a Flutter layer. |
| On-device and hybrid inference | Chrome Prompt API J:methods/chrome-adapter.ts:61, `InferenceMode` J:types/enums.ts:456 | `OnDeviceConfig` A:OnDeviceConfig.kt:40 | - | none | won't do | Neither engine exists for a pure-Dart program. |
| Foundation Models bridge | - | - | `geminiLanguageModel(name:)` I:Extensions/Public/FirebaseAI+GeminiLanguageModel.swift:35 | none | won't do | Apple's framework. |
| Imagen | none | removed AC:CHANGELOG.md:65 | none | none | won't do | Shut down upstream; images come from `responseModalities`. |
| Cached content | read-only `cachedContentTokenCount` J:types/responses.ts:140 | read-only `cachedContentTokenCount` AT:UsageMetadata.kt:41 | read-only `cachedContentTokenCount` I:GenerateContentResponse.swift:26 | read-only `cachedContentTokenCount`; no request API | won't do | No SDK has a cached-content request API; every one only reads the token count. |
| Emulator | none | none | none | none | won't do | No AI Logic emulator exists. |
| DEBUG endpoints and gcloud token | - | - | staging, direct Gemini and Agent Platform endpoints, `FIRGCloudAuthAccessToken` I:Types/Internal/APIConfig.swift:76-97, I:Constants.swift:46 | none | won't do | A client app must not hold a Gemini key or OAuth credentials. |
| Java and Kotlin idioms | - | `*Futures` wrappers A:java, Kotlin builders and DSL | Swift idioms | none | won't do | Language idioms, as on the other tabs. |

