# firebase_ai_dart

Unofficial pure-Dart client of Firebase AI Logic: Gemini models called through Firebase, with App Check and
Firebase Auth tokens, on the Dart VM (macOS, Windows, Linux, servers, command-line tools) and the web (dart2js
and dart2wasm). It talks to the Firebase AI Logic REST API and the server-sent-event stream of the same API. It
is not a port of a Firebase SDK; its protocol follows the Firebase JavaScript SDK.

Start with `FirebaseAI.googleAI` (the Gemini Developer API) or `FirebaseAI.agentPlatform` (Agent Platform, with
a location).

## Status

An early release. There is no emulator for AI Logic; the tests use a fake server and
`MockClient`. The client has not run against a production project yet: the production verification kit
(`tool/verify_production_ai/`) runs it against one, and every check costs money.

Not yet: Live (WebSocket), Imagen, on-device inference, cached content, microphone and speaker
helpers, and a FlutterFire adapter. Live is planned for 0.2.0.

## Install

```yaml
dependencies:
  firebase_ai_dart: ^0.1.0
  firebase_app_dart: ^0.2.4
```

`firebase_ai_dart` also depends on `_firebase_transport_dart`, an internal package of this repository (the token
rule, the capped send and the stream decoder shared by the products); application code does not import it.

## Set up

Firebase AI Logic has to be turned on for your project (Firebase console, AI Logic), with the backend you use set
up. The app options come from a web app (or any app) registered in the project; the console has no desktop app
type, so desktop and server programs use the same options.

```dart
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

final FirebaseApp app = FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: '<the API key of the app>',
    appId: '1:1234567890:web:0123456789abcdef',
    projectId: 'my-project',
  ),
);
final FirebaseAI ai = FirebaseAI.googleAI(app: app);
final GenerativeModel model = ai.generativeModel(model: '<a model name>');
```

- The constructors send nothing. Two calls give two independent instances: there is no instance cache.
- `model` is required and has no default, because model names change between releases. A name starts with a letter or
  digit, then letters, digits, `.`, `_` and `-`, up to 128 characters in all; a leading `models/` is accepted and
  removed. On Agent Platform a tuned or custom model is also accepted as `publishers/<publisher>/models/<model>` or
  `endpoints/<endpoint>`, each segment following the same rule. A model id that starts with neither `gemini-` nor
  `gemma-` gives the `logger` a warning.
- For Agent Platform use `FirebaseAI.agentPlatform(app: app, location: 'us-central1')`. The location defaults to
  `global`.
- A missing or empty API key or project id is a `StateError` at the first call that needs it, not at
  construction. `FirebaseApp.withOptions` itself refuses an empty app id.
- `ai.close()` aborts the requests in flight (they fail with `ai-closed`), closes the HTTP client if the
  instance created it, and makes later calls fail with `ai-closed`. It runs by itself when the app is deleted.

### App Check and Auth

The instance reads `app.appCheckProvider` and `app.authProvider` at every request, so a provider set later is
used from the next request. An Auth token goes out as `Authorization: Firebase <ID token>`, an App Check token as
`X-Firebase-AppCheck`. Without an App Check provider the header is left out, and the instance logs one `info` line
at its first request (when you pass a `logger`): with App Check enforced for AI Logic such requests are refused.

A pure-Dart program has no device attestation of its own. These packages do not attest a device: you supply the
tokens. The sources a program can use:

- the App Check client of this repository (`firebase_app_check_dart`, see the
  [App Check guide](../../docs/guides/app_check.md)), with a debug provider on machines you control, or a custom
  provider backed by your own server; it has no reCAPTCHA or other attestation provider;
- an `AppCheckTokenProvider` you write, that asks your own server for a token;
- for limited-use tokens (`useLimitedUseAppCheckTokens: true`), a provider that also implements
  `LimitedUseAppCheckTokenProvider` and asks your server for one token per request.

```dart
class ServerTokenProvider extends AppCheckTokenProvider
    implements LimitedUseAppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    // Ask your own server for a session token here.
    return const AppCheckTokenResult('<a token from your server>');
  }

  @override
  Future<AppCheckTokenResult> getLimitedUseToken() async {
    // Ask your own server for a token that is good for one request.
    return const AppCheckTokenResult('<a limited-use token from your server>');
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

void useProvider(FirebaseApp app) {
  app.appCheckProvider = ServerTokenProvider();
}
```

A debug token passes App Check for the whole project. Use one only on machines you control, never inside a
binary you ship: a distributed app uses a custom provider backed by your own server.

When a token cannot be had, the call is not failed by the client: a failed limited-use mint sends the placeholder
token, and a provider that cannot mint limited-use tokens sends no App Check header. Whether the service then
refuses the request depends on your project's App Check enforcement. An Auth token that cannot be had fails the
call (`unauthenticated`, or `unavailable` when the provider does not answer in time); an Auth token longer than
8192 characters fails it with `failed-precondition`.

### Keys per platform

An API key limited to an Android or Apple app works when the app's `FirebaseOptions` name it: [guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/api_keys.md). On Linux and Windows use a key limited to the
Firebase AI Logic API, and on the web one with HTTP referrer restrictions.

`X-Firebase-AppId` is sent only while `app.isAutomaticDataCollectionEnabled` is true, checked at each request.

## Generate

```dart
final GenerateContentResponse response = await model.generateContent(
  <Content>[Content.text('Write a haiku about Dart.')],
);
print(response.text);
print(response.usageMetadata?.totalTokenCount);
```

`generateContent` returns the response. A blocked prompt or a blocked answer is not an exception on receipt:
`response.text` throws a `FirebaseAIException` with the code `response-error` when the prompt was blocked (`promptFeedback.blockReason`) or the first candidate ended
with a blocking finish reason (`SAFETY`, `RECITATION`, `BLOCKLIST`, `PROHIBITED_CONTENT`, `SPII`,
`MALFORMED_FUNCTION_CALL`, the image reasons, `NO_IMAGE`, `LANGUAGE`, `UNEXPECTED_TOOL_CALL`,
`TOO_MANY_TOOL_CALLS`, `MISSING_THOUGHT_SIGNATURE` and `MALFORMED_RESPONSE`). `MAX_TOKENS`, `OTHER` and `STOP`
never throw: the answer is partial but usable and was billed. `thoughtSummary`, `inlineDataParts` and
`functionCalls` never throw: for a blocked response they give `null` or an empty list. To react to a cut-off answer, read
`response.candidates.firstOrNull?.finishReason`. Only the first candidate is examined; the others are in `candidates`.

The model's `safetySettings`, `generationConfig`, `tools` and `toolConfig` can be given per call; a per-call value
replaces the model's value instead of merging with it. `systemInstruction` is set on the model only.

```dart
final GenerativeModel concise = ai.generativeModel(
  model: '<a model name>',
  systemInstruction: Content.system('Answer in one short paragraph.'),
  generationConfig: const GenerationConfig(temperature: 0.4, maxOutputTokens: 400),
);
final CountTokensResponse count = await concise.countTokens(
  <Content>[Content.text('How many tokens is this?')],
);
print(count.totalTokens);
```

`countTokens` sends the model's system instruction, tools and generation configuration too, so the count matches
what `generateContent` would send.

## Stream

```dart
final Stream<GenerateContentResponse> chunks = model.generateContentStream(
  <Content>[Content.text('Tell me a short story.')],
);
await for (final GenerateContentResponse chunk in chunks) {
  print(chunk.text ?? '');
}
```

The stream is lazy: nothing is sent, and no deadline runs, until it is listened to. Every listener starts its own
request (the stream is built with `Stream.multi`), so listen once to pay for one generation. Every event that decodes is emitted, including events that carry
only `usageMetadata` or `promptFeedback`; a chunk without text has `text == null`. A stream that fails after some
chunks ends with an exception whose `response` holds what arrived, so a billed partial answer is not lost.
Cancelling the subscription aborts the request and is not an error.

A stream ends with `deadline-exceeded` when no bytes arrive for `streamIdleTimeout` (180 seconds by default), and
also when no event arrives for that long: keep-alive comment lines do not count as events. `streamIdleTimeout:
null` turns both bounds off; then only the call's `timeout` before the headers and cancelling the subscription
remain.

## Chat

```dart
final ChatSession chat = model.startChat();
final GenerateContentResponse first = await chat.sendMessage(
  Content.text('My favourite number is 42.'),
);
print(first.text);
await for (final GenerateContentResponse chunk in chat.sendMessageStream(
  Content.text('What is my favourite number?'),
)) {
  print(chunk.text ?? '');
}
print(chat.history.length); // 4: two entries per successful turn
```

- **History rule.** A message and its reply are added to `history` together, only when the first candidate has
  parts and does not end with a blocking finish reason. After an exception, a cancel, a timeout, a blocked prompt,
  an empty candidate or a blocking finish reason, the history is unchanged. Replies that end with `MAX_TOKENS` or
  `OTHER` are added. This is one rule for `sendMessage` and `sendMessageStream`.
- **A cut reply.** A stream that ends without error but whose first candidate never got a `finishReason` was closed
  part way: the text is not the whole answer. No error is raised. `sendMessageStream` then leaves the history
  unchanged (the message is not stored either; send it again to ask again), unless the reply calls a function.
- **Sends are serialized.** A send starts only after the previous one finished. `sendMessageStream` takes its
  place in the queue when the stream is listened to; a stream that is never listened to blocks nothing and starts no timer.
  Unlike the stream of `generateContentStream`, it is single-subscription: a second listen throws `StateError`,
  because it would send the message again. A paused subscription keeps its place and stops both idle timers: cancel a
  chat stream the app no longer reads instead of pausing it.
- **Starting from a history.** `startChat(history: ...)` checks that the first content has the role `user`, that
  roles alternate, and that no content is empty; a failure is an `ArgumentError` naming the index. `history` is
  plain data with `toJson` and `Content.fromJson`, so an app can store it: chat history lives in memory only.
- **Cost.** Each turn resends the whole history, so the input tokens of a conversation grow roughly with the square
  of the number of turns. A `countTokens` call before every turn adds a request against the same quota, and with
  limited-use App Check each send also costs one token mint on your server. Cap the turns, or summarize older
  turns into one message and start a new session from that history, and call `countTokens` only when the history
  has grown.
- **Trimming.** The client keeps every turn and never trims. To check the size, call `countTokens(chat.history)`
  on a model created with the chat's settings once the history is not empty (an empty one is an `ArgumentError`),
  and start a new session from a shortened history.
- **Media.** Image and audio replies are kept in the history and re-encoded on every later turn. Drop media turns
  from a history you keep if you do not need them.

## Multimodal input

```dart
import 'dart:typed_data';

final Uint8List png = Uint8List.fromList(<int>[/* the bytes of an image */]);
final GenerateContentResponse described = await model.generateContent(<Content>[
  Content.multi(<Part>[
    const TextPart('What is in this picture?'),
    InlineDataPart('image/png', png),
  ]),
]);
print(described.text);
```

Inline data goes into the request as base64 and is held in memory about 3.7 times over while the request runs: a
20 MB image takes about 75 MB. For large media, use file URIs (`FileData(mimeType, fileUri)`) that the service can
read. Which URI schemes a backend accepts, and the size limit for inline data, are not settled yet; the kit checks
them.

## Function calling

```dart
final GenerativeModel withTools = ai.generativeModel(
  model: '<a model name>',
  tools: <Tool>[
    Tool.functionDeclarations(<FunctionDeclaration>[
      FunctionDeclaration(
        'current_weather',
        'The current weather in a city.',
        parameters: Schema.object(
          properties: <String, Schema>{
            'city': Schema.string(description: 'The name of the city.'),
          },
        ),
      ),
    ]),
  ],
);
final ChatSession toolChat = withTools.startChat();
final GenerateContentResponse asked = await toolChat.sendMessage(
  Content.text('What is the weather in Cluj-Napoca?'),
);
if (asked.functionCalls.isNotEmpty) {
  final GenerateContentResponse answered = await toolChat.sendMessage(
    Content.functionResponses(<FunctionResponse>[
      for (final FunctionCall call in asked.functionCalls)
        FunctionResponse(call.name, <String, Object?>{'sky': 'clear'}, id: call.id),
    ]),
  );
  print(answered.text);
}
```

With a `FunctionDeclaration` the program runs the functions and sends their responses. The model may ask for several
functions in one reply; answer all of them in one `Content.functionResponses`. Send the model's reply back with its
thought signatures: a model reply that loses its signature can end with `MISSING_THOUGHT_SIGNATURE`; the chat
session keeps replies as received.

With an `AutoFunctionDeclaration` the chat runs the function itself. When every function call of a reply names
one, `sendMessage` (and `sendMessageStream`) runs those functions at the same time, sends their results back and
returns the model's next reply:

```dart
final GenerativeModel autoTools = ai.generativeModel(
  model: '<a model name>',
  tools: <Tool>[
    Tool.functionDeclarations(<FunctionDeclaration>[
      AutoFunctionDeclaration(
        'current_weather',
        'The current weather in a city.',
        parameters: Schema.object(
          properties: <String, Schema>{
            'city': Schema.string(description: 'The name of the city.'),
          },
        ),
        callable: (Map<String, Object?> args) async {
          // Look the weather up for args['city'] here.
          return <String, Object?>{'sky': 'clear'};
        },
      ),
    ]),
  ],
);
final ChatSession autoChat = autoTools.startChat();
final GenerateContentResponse weather = await autoChat.sendMessage(
  Content.text('What is the weather in Cluj-Napoca?'),
);
print(weather.text);
```

- **What runs.** Only a chat runs functions; `generateContent` returns the calls as they are. A reply that also
  calls a plain `FunctionDeclaration` is returned to the program, which answers it by hand. The arguments are passed
  as the model sent them, unchecked against `parameters`; the returned map is the `response` the model receives.
- **The cap.** One send runs functions at most `maxTurns` times (`startChat(maxTurns: ...)`, 10 by default, as in
  JS and Android). A reply that asks for more fails the send with `function-call-limit`; the exception's `response`
  holds that reply.
- **Failures.** A function that throws, or returns a value JSON cannot encode, fails the send with
  `function-failed`, its `cause` holding the error. Nothing of the error is sent to the model, which could otherwise
  carry local data out (FlutterFire sends `e.toString()`).
- **History.** The message, each reply with its calls, each set of results and the last reply are added together,
  under the history rule of "Chat" applied to the last reply. After a failure the history is unchanged, but the
  functions that already ran are not undone.
- **Timeouts.** Each request of the exchange has its own deadline from `timeout`. The `abortTrigger` stops the whole
  send; a function already running is not stopped. A stream emits the chunks of every reply, the function calls
  included.

## Server prompt templates

A server prompt template keeps the prompt, the model and its settings on the server (Firebase console, AI Logic);
the program sends the template id and its input variables only:

```dart
final TemplateGenerativeModel templates = ai.templateGenerativeModel();
final GenerateContentResponse greeting = await templates.generateContent(
  'greeting-v1',
  inputs: <String, Object?>{'customerName': 'Ada'},
);
print(greeting.text);
await for (final GenerateContentResponse chunk in templates.generateContentStream(
  'greeting-v1',
  inputs: <String, Object?>{'customerName': 'Ada'},
)) {
  print(chunk.text ?? '');
}
```

- The calls go to `projects/<project>/templates/<id>:templateGenerateContent` (on Agent Platform after
  `locations/<location>/`), with the instance's API key, App Check and Auth, and fail as the calls of a model do:
  `not-found` for a template the project does not have, `invalid-argument` for inputs the template refuses.
- A template id is a letter or digit, then letters, digits, `.`, `_` and `-`, up to 128 characters; anything else
  is an `ArgumentError` before sending. The input values must be JSON data.
- `toolConfig: TemplateToolConfig(retrievalConfig: ...)` gives the grounding context of the template's tools.
- `timeout`, `abortTrigger`, the stream's laziness and its idle bounds are those of `generateContent` and
  `generateContentStream`.

A template chat sends the history with each message; the template places it at its `{{history}}` tag. Template
tools, given to `templateGenerativeModel`, supply the client side of the functions the template lists:

```dart
final TemplateGenerativeModel weatherTemplates = ai.templateGenerativeModel(
  tools: <TemplateTool>[
    TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
      TemplateAutoFunctionDeclaration(
        'fetchWeather',
        parameters: Schema.object(properties: <String, Schema>{'city': Schema.string()}),
        callable: (Map<String, Object?> args) async => <String, Object?>{'sky': 'clear'},
      ),
    ]),
  ],
);
final ChatSession weatherChat = weatherTemplates.startChat(
  'weather-chat-v1',
  inputs: <String, Object?>{'customerName': 'Ada'},
);
final GenerateContentResponse answer = await weatherChat.sendMessage(Content.text('Weather in Cluj?'));
print(answer.text);
```

The guide has the details.

## Structured output

```dart
final GenerativeModel json = ai.generativeModel(
  model: '<a model name>',
  generationConfig: GenerationConfig(
    responseMimeType: 'application/json',
    responseSchema: Schema.object(
      properties: <String, Schema>{
        'title': Schema.string(),
        'minutes': Schema.integer(),
      },
    ),
  ),
);
```

`responseSchema` takes a `Schema` (an OpenAPI subset); `responseJsonSchema` takes a `JsonSchema` that is sent
as given. A schema shapes the answer, but the program still checks what it decodes.

## Safety, thinking and tools

```dart
final GenerativeModel careful = ai.generativeModel(
  model: '<a model name>',
  safetySettings: <SafetySetting>[
    SafetySetting(HarmCategory.dangerousContent, HarmBlockThreshold.low),
  ],
  generationConfig: const GenerationConfig(
    thinkingConfig: ThinkingConfig.withThinkingBudget(1024, includeThoughts: true),
  ),
  tools: <Tool>[Tool.googleSearch()],
);
```

- **Safety.** Ratings are in each candidate's `safetyRatings`. On the Gemini Developer API a `SafetySetting` with a
  `method` is refused before sending (`unsupported`).
- **Thinking.** `ThinkingConfig` sets a budget or a level. Thought parts have `isThought == true`;
  `response.thoughtSummary` joins them.
- **Tools.** `Tool.googleSearch()`, `Tool.codeExecution()`, `Tool.urlContext()` and `Tool.googleMaps()` are passed
  through. Grounding data is in `candidate.groundingMetadata`.
- **Other output.** Image and audio output fields (`responseModalities`, `speechConfig`, `imageConfig`) are passed
  through. `SpeechConfig.multiSpeaker` takes exactly two speakers; give each turn as a `TextPart` with
  `SpeechMetadata(speaker: ...)`. An image answer can be several MB; the response caps are in "Limits".

## Timeouts and cancel

Every call takes a `timeout`. A call that returns a future also takes an `abortTrigger`; a stream has none, and is
stopped by cancelling its subscription:

```dart
import 'dart:async';

final Completer<void> stop = Completer<void>();
final Future<GenerateContentResponse> pending = model.generateContent(
  <Content>[Content.text('Write a long essay.')],
  timeout: const Duration(seconds: 30),
  abortTrigger: stop.future,
);
// Later, for example from a button:
stop.complete();
try {
  await pending;
} on FirebaseAIException catch (e) {
  print(e.code); // cancelled
}
```

- The default deadline is `requestTimeout` (180 seconds, set on `generativeModel`); `timeout` replaces it for one
  call, and for a stream also replaces `streamIdleTimeout`. The deadline starts at the call (for a stream, at the
  listen) and covers the wait for tokens and the time a chat send waits in its queue. For a unary call it lasts
  until the whole body is read; for a stream, until the response headers arrive, and then the idle bounds apply.
- `abortTrigger` completing aborts the request: the call fails with `cancelled`. Cancelling a stream's subscription
  aborts its request and is not an error. **An abort stops this client's work only.** The service may still finish
  the request and bill it.

## Your own HTTP client

`FirebaseAI.googleAI(app: app, httpClient: client)` uses `client` for every request. The client you pass:

- must support `Abortable` requests. One that cannot abort still makes a call fail locally on time, but the
  request runs on and is billed;
- must not retry. A retrying wrapper such as `RetryClient` bills a generation twice;
- must not follow redirects. Redirects are refused whatever the client does: a 3xx answer is `unavailable`.

The instance does not close a client you pass.

## Errors

Every 4xx and 5xx answer is a `FirebaseAIException` (`on FirebaseAIException` is the same class name as in
FlutterFire). It has:

- `code`: `api-not-enabled` (the AI Logic service is not enabled for the project; the message names the console
  page), a canonical code from the server's status (`invalid-argument`, `permission-denied`, `not-found`,
  `resource-exhausted`, `unavailable` and so on), or one of the client's codes: `unauthenticated`,
  `failed-precondition` (also a token over the length limit), `unavailable` (also a transport failure), `unknown`,
  `deadline-exceeded`, `cancelled`, `parse-failed`, `response-too-large`, `response-error`, `unsupported`,
  `ai-closed`, `function-failed` and `function-call-limit`. `firebaseAIExceptionCodes` lists them all;
- `httpStatus`: the HTTP status, or null when the failure happened in the client. That is how you tell a local
  `deadline-exceeded` or `cancelled` from the same code answered by the server;
- `serverStatus` and `serverMessage`: the status name and the text of the server's error (sanitized, at most
  1 KiB);
- `reason`: the machine-readable cause from the server's error details, for example `API_KEY_INVALID`. No code is
  derived from message text, so key your handling on `code` and `reason`, not on `message`;
- `retryAfter`: the delay the server asked for, from `RetryInfo` or a `Retry-After` header, clamped to 24 hours.
  The client never waits on it and never retries;
- `response`: for `response-error`, and for a stream that failed after some chunks, the response so far; for
  `function-call-limit`, the reply whose calls were not run;
- `cause`: for `function-failed`, what the function threw.

A message never contains a token, the API key, a request body, a prompt or a URL with a query.

## Limits

- Response caps (decompressed): 64 MiB for a `generateContent` body, 1 MiB for `countTokens`, 64 KiB for an error
  body (cut, the status's code is kept), 64 MiB for one stream event and 256 MiB for one stream. Past a success cap
  the call fails with `response-too-large`.
- JSON nested deeper than 128 levels fails with `parse-failed`.
- A chat send waits for the previous send of the same session.
- Chat history lives in memory only, and is not trimmed.
- Request size: the client sends what you give it. The service's limit for inline data is not settled yet.
- There are no automatic retries; a retried generation is billed again.
- Live on the web will not be able to send App Check or Auth tokens (0.2.0).

## Security

- **The API key is public.** It ships in every app and can be extracted. Without App Check enforcement, anyone who
  holds the key can run paid Gemini calls on your project, up to its quota.
- **App Check is what limits that.** Turn on enforcement for AI Logic in the project, and give the app a provider
  that gets its tokens from something you control (see "App Check and Auth").
- **Per-user quotas.** A server that calls AI Logic with one key, one App Check identity and one Auth identity looks
  like a single caller, so per-user quotas collapse into one. Where users exist, pass per-user Auth tokens.
- **Logs.** The `logger` receives no token, API key, request body, prompt, response text or function argument.
- **Redirects and hosts.** The client talks to one origin, refuses redirects and refuses answers from another origin.

## Coming from FlutterFire

The names follow the `firebase_ai` plugin of FlutterFire, so most call sites are unchanged. What differs:

- the import, and construction with `app:` and no `Firebase.app()` default;
- no instance cache, and a `close()`;
- `JsonSchema` instead of `JSONSchema`;
- an exception on every 4xx and 5xx answer (a 3xx is never followed: `unavailable`);
- `text` throws for more finish reasons; the other accessors never throw;
- `Content.role` is a `ContentRole` enum, and `Tool` and `Schema` are sealed classes (the constructors are the same);
- the test origin is `FirebaseAI.test(serverOrigin: ...)`, not a parameter of `googleAI`;
- no default model name;
- blocked replies are not added to the chat history;
- a `timeout` on every call, and an `abortTrigger` on every call that returns a future (a stream is cancelled by
  its subscription);
- no public aggregate of a stream: keep the chunks yourself;
- `AutoFunctionDeclaration(name, description, parameters: ..., callable: ...)` takes the name and description
  positionally, as `FunctionDeclaration` does; a function that throws fails the send (`function-failed`) instead of
  sending `e.toString()` to the model; the cap defaults to 10 (`maxTurns`), and the calls of one reply always run
  at the same time;
- `templateGenerativeModel().generateContent(id, inputs: ...)` takes `inputs` optionally; the template tools are
  given to `templateGenerativeModel(tools: ...)` as on Android and iOS, not to `startChat` as in JS, and a template
  chat is a `ChatSession`.

The guide has the details: [docs/guides/ai_logic.md](../../docs/guides/ai_logic.md).

## Web

Requests go through `package:http`'s `BrowserClient` (fetch with a streamed body), so streams arrive chunk by
chunk. The browser sends the same headers as the JavaScript SDK (`x-goog-api-key`, `x-goog-api-client`,
`X-Firebase-AppId`, `X-Firebase-AppCheck`, `Authorization`), which the JavaScript SDK also sends from a browser. Put
`https://firebasevertexai.googleapis.com` in the `connect-src` of your Content-Security-Policy. The web example
`examples/ai_web` of this repository shows a page that streams an answer and stops it.

## More

- Guide: [docs/guides/ai_logic.md](../../docs/guides/ai_logic.md)
- Parity with the JS, Android, iOS and FlutterFire SDKs: [docs/ai_logic_parity.md](../../docs/ai_logic_parity.md)
- Decisions: [docs/ai_logic_decisions.md](../../docs/ai_logic_decisions.md)
- Examples: [example/](example/)
