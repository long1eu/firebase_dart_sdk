## Unreleased

- Fixed: `ChatSession.sendMessageStream` stored a reply that was cut. A stream the server, or something in between,
  closed between two events ends without error; the chat stored the half answer and sent it back to the model with
  the next message. When the stream ends and the first candidate got no `finishReason`, the chat now stores nothing
  of that turn, neither the message nor the reply; send the message again to ask again. A reply that calls a
  function is stored as before, also without a finish reason, and automatic functions still run. `sendMessage`
  (not streamed) is unchanged.
- No error is raised for such a stream, as in the official SDKs. The documentation of `Candidate.finishReason`,
  `generateContentStream` and `sendMessageStream` now says that a stream which ended with `finishReason == null`
  was cut.
- A test double that streams a text reply into a chat without a `finishReason` on its last event must add one
  (`"finishReason": "STOP"`), or the turn is not stored.

## 0.1.4

- The response a chat or a failed stream puts together from its events merges their `usageMetadata` field by field, as
  the JS SDK does (firebase-js-sdk #10399): a count that only an earlier event carried is no longer lost.

## 0.1.3

- Server prompt templates: `FirebaseAI.templateGenerativeModel()` gives a `TemplateGenerativeModel` whose
  `generateContent(templateId, inputs: ...)` and `generateContentStream(templateId, inputs: ...)` run a template
  kept on the server; `TemplateToolConfig` carries its grounding context.
- Template chats and template tools: `TemplateGenerativeModel.startChat(templateId, inputs:, history:, maxTurns:)`
  returns a `ChatSession` that sends its history to the template (`history` in the body);
  `templateGenerativeModel(tools:, toolConfig:)` takes `TemplateTool.functionDeclarations` (sent as
  `templateFunctions`, with the parameters as a JSON Schema `inputSchema`) and `TemplateTool.googleMaps()`. A
  `TemplateAutoFunctionDeclaration` runs in a template chat as an `AutoFunctionDeclaration` does in a model's chat.
- `Schema.toJsonSchema()` writes a schema as JSON Schema.
- Automatic function calling: an `AutoFunctionDeclaration` in the model's tools is run by `ChatSession.sendMessage`
  and `sendMessageStream`, the calls of one reply at the same time, at most `startChat(maxTurns:)` times per send
  (10 by default; one more is `function-call-limit`). A function that throws fails the send with
  `function-failed` and its error never reaches the model.
- Two new exception codes: `function-failed` and `function-call-limit`.

## 0.1.2

- Requires firebase_app_dart ^0.3.0.

## 0.1.1

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.0

First release.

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
- Tuned and custom model names, video and speech metadata, multi-speaker speech.
- The app's `FirebaseOptions.apiKeyHeaders` are sent with the API key, so a key limited to the app works.
