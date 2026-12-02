# Firebase AI Logic production verification kit

`firebase_ai_dart` has no emulator to test against: the Firebase CLI has none for AI Logic. This kit sends real
requests to Firebase AI Logic for a **real** project and prints, for each check, `PASS`, `FAIL`, `INCONCLUSIVE` or
`SKIPPED` with a one-line explanation and, where the check records facts, indented lines with them. It answers what
the unit tests cannot: that the proxy accepts the requests the client sends, what its streams look like byte for
byte, and which errors it gives.

**Every check costs money.** Each one runs at least one paid Gemini request on the project; K11 sends very large
requests. Run the kit only with the project owner's approval for that run.

The code is `firebase_ai/firebase_ai_dart/tool/verify_production.dart`; `run.sh` here runs it from the right
directory. It is modelled on the Remote Config kit (`tool/verify_production_remote_config`).

## Before you run it

1. Use a project with Firebase AI Logic enabled for the backend you check: the Gemini Developer API, Agent Platform
   (Vertex AI), or both (Firebase console, AI Logic).
2. Register a web app in the project (project settings, "Your apps"). It gives you the **app id** and the
   **API key**. Use a key without application restrictions, or one whose API restrictions allow the Firebase AI Logic
   API. The kit's options hold no package name, certificate or bundle id, so a key restricted to Android or iOS apps is
   refused.
3. Choose a **model** that the backend serves, for example a current Gemini Flash model. There is no default.
4. The project must not enforce App Check for AI Logic, except for the K9 run (below).

Optional checks need more:

| Check | Needs |
| --- | --- |
| K7, third case | a second project whose Gemini Developer API is **not** set up in AI Logic: `--unconfigured-project-id=<id>` and its API key in `FIREBASE_AI_UNCONFIGURED_API_KEY` |
| K9 | a separate run: the owner turns App Check enforcement on for AI Logic before it and off after it, and the run passes `--app-check-enforced`. That run sends only K9; every other check is `SKIPPED`, since it would be refused. For the "consumed token" case, a limited-use App Check token that was already used once, in `FIREBASE_AI_CONSUMED_APP_CHECK_TOKEN` |
| K10 | an ID token of a test user, fetched and then revoked (revoke the user's refresh tokens or disable the user) before the run, in `FIREBASE_AI_REVOKED_ID_TOKEN` |
| K11 | `--large-requests`: an inline PNG image of about 21 MiB (random pixels, stored uncompressed) and a history of about 1.2 million tokens. Expensive if the server accepts them |
| K12 | `--image-model=<model>`: a model that answers images. It asks for one 4K image |

## What it does to your project

- It sends generate, stream and count requests to the models named, as the app given. It changes nothing in the
  project.
- It never prints the API key or a token. It prints the project id, the app id, model names, HTTP statuses,
  `error.status`, ErrorInfo `reason` and `domain`, and server messages cut to 160 characters (K7, K11).
- The API key is read from `FIREBASE_API_KEY` only; there is no command-line option for it, because an argument
  shows in the process list and the shell history. Without the variable the kit stops with a usage message.
- Against the real project it sends nothing without `--yes`: without it, it prints the plan and exits 2.

## Commands

From the repository root (the folder that holds `tool/` and `firebase_ai/`):

    export FIREBASE_TEST_PROJECT_ID=my-project
    export FIREBASE_TEST_APP_ID=1:123456789:web:abc123
    read -rs FIREBASE_API_KEY && export FIREBASE_API_KEY         # paste the key; not echoed, not in history

    tool/verify_production_ai/run.sh --model=gemini-x                  # prints the plan, sends nothing
    tool/verify_production_ai/run.sh --yes --model=gemini-x            # Gemini Developer API
    tool/verify_production_ai/run.sh --yes --model=gemini-x --backend=agent-platform --location=us-central1
    tool/verify_production_ai/run.sh --yes --model=gemini-x --backend=google-ai --backend=agent-platform

Options: `--project-id`, `--app-id` (instead of the variables), `--model` (required),
`--backend google-ai|agent-platform` (default `google-ai`; give it twice for both), `--location` (default `global`,
used only with `agent-platform`), `--image-model`, `--unconfigured-project-id`, `--app-check-enforced`,
`--large-requests`, `--yes`, `--help`.

Save the report: `... --yes | tee verify_ai_report.txt`. It holds the project id and the app id, and no credentials.

Exit code: 0 when no check failed, 1 when one is `FAIL`, 2 for a missing or invalid option (checked with the
client's own rules: project id, model names, location) or a missing `--yes`, 64 for an unknown option.

## The checks and how to read them

The checks run in this order for each backend. K8 (a browser CORS check) does not exist: the kit is a VM program.

| id | check | what a result means |
| --- | --- | --- |
| K1 | generateContent | `generateContent` with `maxOutputTokens: 10` answers with a candidate. The indented lines record whether a `fileUri` with `gs://`, `https://` and YouTube was accepted; they never fail the check. |
| K2 | stream bytes | A plain `?alt=sse` request: the escaped bytes of the first event (line ends and `data:` spacing), the number of events and how many carried `promptFeedback` without candidates. Then the client streams the same prompt, a second paid generation, and the line gives how many chunks it emitted. `INCONCLUSIVE` when the raw answer had fewer than two events; `FAIL` when the client emitted none. |
| K3 | countTokens | The backend's count body with and without a system instruction; `PASS` when the instruction is counted. The two backends take different count bodies, so run the kit with both `--backend` values to check both. |
| K4 | stream timing with thinking | A plain stream with a thinking budget: time to headers, to the first event, the longest gap between events and the SSE comment lines. These set `streamIdleTimeout` (180 s by default). |
| K5 | two-turn chat | Two sends; `PASS` when the history then has four entries. |
| K6 | structured output | `responseSchema` (upper-case types) and `responseJsonSchema`; `PASS` when both answers are the requested JSON object. |
| K7 | error answers | An unknown model must give `not-found` from the server. The indented lines record the code, status and `reason` for it, for an invalid API key, and (optional) for a project whose Developer API is not configured, with `domain` (Developer API runs only). `FAIL` when the unknown model does not give `not-found` from the server, or the invalid key is accepted or fails in the client. |
| K9 | App Check enforcement | Only in a `--app-check-enforced` run, with enforcement on: a request with no token, with the placeholder token and (optional) with a consumed limited-use token. `PASS` when all are refused; `INCONCLUSIVE` when one was accepted (enforcement can take minutes to apply). |
| K10 | revoked ID token | A request with the revoked token. `PASS` on a 401 without `usageMetadata`; `FAIL` on a 401 with `usageMetadata` (billed work before a 401); `INCONCLUSIVE` when accepted or refused with another status. |
| K11 | size and context limits | The answers, with the server message, to an inline image of about 21 MiB and to a history over the context window, so the inline-size error and the context-window error can be told apart. `FAIL` only when the client failed locally instead of reporting the server's answer. |
| K12 | 4K image size | The body size of a 4K image answer. `FAIL` when it is over the client's 64 MiB cap. |
| K13 | client version header | The same request with `x-goog-api-client: gl-dart/<runtime> fire/3.1.0` (the JS SDK's version) and with this package's version; only the `fire/` part differs. `FAIL` when the statuses differ; `INCONCLUSIVE` when one of them is a 429 or 5xx. |
| K14 | safety method on the Developer API | A plain request with `safetySettings[].method`, which the client refuses locally (`unsupported`). `PASS` when the server refuses it with 400 `INVALID_ARGUMENT`; `FAIL` when the server accepts it, which means the client refusal should be removed; `INCONCLUSIVE` on any other refusal. Skipped on Agent Platform. |

A check that needs an option that was not given is `SKIPPED`.

What to send back: the whole report, to the maintainer who asked you to run the kit.

## Not verified

- Anything on the web: the browser tests run against a local server (`tool/test_browser_ai.sh`), and
  `examples/ai_web` is a page you can open by hand.
- Limited-use App Check tokens minted by a real provider, and Auth tokens of a signed-in user, through the client:
  the kit sends tokens only in plain requests (K9, K10).
- Live (WebSocket), server prompt templates and automatic function calling: they are not in 0.1.0.
