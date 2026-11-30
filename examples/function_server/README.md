# function_server

## The API

    void main() => guardProcess(
      () => runFunctions(
        (firebase) => neverReturn(() async {
          firebase.https.onRequest(/* literals only */, (_) async => Response(500));
          await serveForEver(handle, ServerOptions(buildId: buildId, serviceTimeout: ...));
        }),
      ),
    );

`main` is this one expression: what is made before `guardProcess` is in another error zone, and its error ends
the process with its text on stderr. `Future<Answer> handle(Exchange x)`; the server knows nothing of what it serves.

- **`Exchange`**. Head: `method`, `path` ('' for a request line with a whole address), `rawQuery`, `query` (null when it
  cannot be decoded), `remoteAddress` (of the connection: a proxy's), `contentLength`, `declaresTooMuch`, and
  `header(name)`: `isPresent`, `isRepeated`, `values`, `single` (the value if it was sent exactly once). Nothing of it
  throws, whatever was sent. Of `content-type`, `date`, `expires`, `host` and `if-modified-since` `dart:io` keeps the last.
  - `read()`, once (a second call throws): a `Body` with `bytes`, whole, or a `refusal` (413, 408, 400; 504 when the request
    has its answer already). `bytes` of a refused body throws. `bodyTime` runs from the head, and `read()` enforces it: who
    awaits something first (a token check) leaves less, or nothing, for the body.
  - `left`: until the watchdog or the end of the process. `draining`: the process ends; start nothing that has an
    effect and does not fit in `left`. `over`: the answer is out.
  - `whenOver(call)`: stop the work (null takes it back), only what belongs to this request. `whenBodyOver(call)`: give
    back what a body held. A second registration of either throws.
  - A client that left is not seen: the work for it goes on, to its end or to the watchdog.
- **`Answer(status, ...)`**, `Answer.json`, `Answer.page`: a whole body, its type, and `retryAfter`, `allow`,
  `contentSecurityPolicy`, `referrerPolicy`: each a parameter, so no header can be named, checked when it is made
  (one line of ASCII; HTML only with a policy). What does not pass throws, and is a 500: give them constants, nothing of
  a request. **`Redirects(origins:, loopback:)`**, made once, `.seeOther(uri)`: the only 303, or null when the address
  is not one of them. `cache-control: no-store`, `nosniff`, `x-build` and the length come with every answer,
  `x-frame-options: DENY` with a page. An empty answer to a request whose body was not read to its end gets the body `{}`
  (and a 204 becomes 200), because `dart:io` would send an empty one only when it closes. No cookies and no CORS: none of the relays has any.
- **`ServerOptions`**, checked, so that contradictory times do not start: `bodyTime + 1 s <= watchdog`,
  `watchdog + answerTime + 1 s <= serviceTimeout`, `answerTime >= 2 s`. `bodyCap` and `answerCap` up to 1 MiB (a
  larger answer is a 500, before its first byte). `timedOut`, `failed`: the 504 and 500 of a function whose callers are
  browsers. `mustEnd`: asked after every answer, also a 500 and a 504. The service timeout is given here once; the
  declaration needs its literal too, so a test of the function compares the two.
- **An answer that started is not cut** by the watchdog or an error: it has `answerTime` from its start, and after that the
  request is over, whatever `dart:io` still waits for (it waits for ever when a client resets after its whole
  request). In a drain it has what is left of it, at least 2 s: after SIGTERM none starts later than 7 s, and the process ends
  by 9.5. What has an effect belongs in an answer to a body that was read whole: only then is there nothing unread
  whose reset could overtake it.
- **All handlers share one error zone**, with what `guardProcess` runs before them: requests can share a future that fails.
  An error that nobody awaits is logged and changes no answer: the handler may have had its effect already, and the
  error may be another request's. Do not keep a zone of your own around a handler.
- **`log(Word, {...})`**: `Word`s, numbers, booleans, and types of everything else. It does not fit where a `void
  Function(String)` is expected, so that nobody's texts come in: `log: (m) {}` there, or a `Word` for each case.

| | body | `bodyTime` | `watchdog` | `answerTime` | service | answers |
|---|---|---|---|---|---|---|
| google_sign_in_relay | 8 KiB | 2 s | 12 s | 2 s | 20 s | JSON |
| apple_relay | 64 KiB | 30 s | 52 s (30 + twice 10 for Apple's keys) | 5 s | 60 s | page, CSP, referrer `origin` |
| error_reporting_relay | 64 KiB | 10 s | 27 s at most | 2 s | 30 s | 204, empty; `retryAfter`, `allow` |
| analytics_relay | 128 KiB | 10 s | 42 s at most | 2 s | 45 s | 204, empty; `retryAfter`, `allow` |

The last three are to be moved. error_reporting_relay's steps (two token checks of 10 s, an access token, a POST of 10 s, and
both again after a 401) do not fit in 27 s: give each what `left` allows, look at `over` before each POST, and cancel
it with `whenOver`, or the watchdog's 504 makes the client send an event again that was taken.

**relay_guard** is a function of `Exchange` there, with no shelf, no context and no adapter (one would drop headers):
`Future<Answer> guard(Exchange x, Future<Answer> Function(Caller caller, Uint8List body) inner)`. It needs: `path`, `method`,
`header('content-type').single`, `declaresTooMuch`; `header('x-firebase-appcheck')` and `header('authorization')`, where
`isRepeated` is a 401, never "absent"; `header('x-forwarded-for').values` joined, or `remoteAddress` without a proxy; `left`
for the checks; `read()`, whose refusal (504 among them) is the answer's status; `Answer(status, retryAfter:, allow:)`. It
lingers no more: the server does, once, for every refusal. Its texts for the log become `Word`s.

## Why

The server for a Cloud Functions for Firebase function in Dart (experimental). The runtime of
`firebase_functions` 0.8.0 has no limit on a request whose body does not come, on a function's path
or on its own (`/__/health`, `/__/quitquitquit`): a few such requests hold every slot of an instance.
So its server is never started. This one is, inside the registration callback, which never returns.

- **Every end of it ends the process**: exit 70; SIGTERM drains for 7 s, answers the rest with 504, and exits 0
  within 10. Four barriers, each enough alone. The handler that is registered is dead code and must answer 500.
- **A body** is listened to from the first moment, kept up to a cap (copied), has its time, and is given to the
  handler whole or not at all: one that broke off, or differs from its declared length, or was dropped for an
  upgrade, is a 400.
- **Every answer** is written whole and at once, with the build id, then the connection stays at most 1 s
  while the client still sends (20 at a time, each counted once), and closes.
- **A watchdog** answers 504, and after `answerTime` the connection is destroyed, whatever the handler does.
- **The log** has types and constants only, 60 lines a minute and 400 in all, of 160
  characters. Nothing a client sends writes one.

It depends on how `dart:io` drains and closes: run its tests, and those of the function, with the SDK the
function is compiled with (3.13.7), on Linux. One function per package, declared once.
