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

`Future<Answer> handle(Exchange x)`. The server knows nothing of what it serves.

- **`Exchange`**: `method`, `uri`, `headers`, `header(name)` (null unless sent exactly once), `contentLength`,
  `declaresTooMuch`. `read()`, once, gives a `Body`: `bytes`, whole, or a `refusal` (413, 408, 400; 504 when the
  request has its answer already). `bytes` of a refused body throws, and so does a second `read()`.
  `whenOver(call)`: stop the work, the answer is out (null takes it back). `whenBodyOver(call)`: give back what a
  body held. A second registration of either throws.
- **`Answer(status, ...)`**, `Answer.json`, `Answer.page`, `Answer.seeOther`. A whole body, its type, and
  `retryAfter`, `allow`, `contentSecurityPolicy`, `referrerPolicy`, `location`: each a parameter, so no header can
  be named, and checked when it is made (one line of ASCII; 303 and location together, only to https or the
  loopback; HTML only with a policy). What does not pass throws, and is a 500. `cache-control: no-store`,
  `nosniff`, `x-build` and the length come with every answer, `x-frame-options: DENY` with a page. No cookies and
  no CORS: none of the relays has any.
- **`ServerOptions`**, checked, so that contradictory times do not start: `bodyTime + 1 s <= watchdog`,
  `watchdog + answerTime + 1 s <= serviceTimeout`, `answerTime >= 2 s`. `bodyCap` and `answerCap` up to 1 MiB (a
  larger answer is a 500, before its first byte). `timedOut` and `failed`: the 504 and 500 of a function whose
  callers are browsers. The service timeout is given here once; the declaration needs its literal too, so a test
  of the function compares the two.
- **An answer that started is not cut** by the watchdog or by an error: from its start it has the whole
  `answerTime`, and on SIGTERM none starts after 7 s. What has an effect (a code, a redirect) belongs in
  an answer to a body that was read whole: only then is there nothing unread whose reset could overtake it.
- **All handlers share one error zone**, with what was made before them: requests can share a future that fails.

| | body | `bodyTime` | `watchdog` | `answerTime` | service | answers |
|---|---|---|---|---|---|---|
| google_sign_in_relay | 8 KiB | 2 s | 12 s | 2 s | 20 s | JSON |
| apple_relay | 64 KiB | 30 s | 52 s (30 + twice 10 for Apple's keys) | 5 s | 60 s | page, CSP, referrer `origin`; 303 |
| error_reporting_relay | its own | 10 s | 26 s or less | 2 s | 30 s | 204, empty; `retryAfter`, `allow` |
| analytics_relay | its own | 10 s | 40 s | 2 s | 45 s | 204, empty; `retryAfter`, `allow` |

The last three are to be moved. relay_guard lingers no more then: the server does, once, for every refusal.

## Why

The server for a Cloud Functions for Firebase function in Dart (experimental). The runtime of
`firebase_functions` 0.8.0 has no limit on a request whose body does not come, on a function's path
or on its own (`/__/health`, `/__/quitquitquit`): a few such requests hold every slot of an instance.
So its server is never started. This one is, inside the registration callback, which never returns.

- **Every end of it ends the process**: exit 70; SIGTERM drains for 7 s, answers the rest with 504, and exits 0 within 10. Four barriers, each
  enough alone. The handler that is registered is dead code and must answer 500.
- **A body** is listened to from the first moment, kept up to a cap (copied), has its time, and is given to the
  handler whole or not at all: one that broke off, or differs from its declared length, or was dropped for an upgrade, is a 400.
- **Every answer** is written whole and at once, with the build id, then the connection stays at most 1 s
  while the client still sends (20 at a time, each counted once), and closes.
- **A watchdog** answers 504, and after `answerTime` the connection is destroyed, whatever the handler does.
- **The log** has types and constants only, 60 lines a minute and 400 in all. Nothing a client sends writes one.

It depends on how `dart:io` drains and closes: run its tests, and those of the function, with the SDK the
function is compiled with (3.13.7), on Linux. One function per package, declared once.
