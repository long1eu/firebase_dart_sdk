# function_server

The server for a Cloud Functions for Firebase function in Dart (experimental). The runtime of
`firebase_functions` 0.8.0 has no limit on a request whose body does not come, on a function's path
or on its own (`/__/health`, `/__/quitquitquit`): a few such requests hold every slot of an instance.
So its server is never started. This one is, inside the registration callback, which never returns.

It knows nothing of what it serves: a handler gets an `Exchange` (method, address, headers, and a
body that is whole or refused) and answers with a status and JSON.

    void main() => guardProcess(
      () => runFunctions(
        (firebase) => neverReturn(() async {
          firebase.https.onRequest(/* literals only */, (_) async => Response(500, body: '{}'));
          await serveForEver(handle, const ServerOptions(buildId: buildId));
        }),
      ),
    );

- **Every end of it ends the process**: exit 70; SIGTERM drains for 8 s and exits 0. Four barriers, each
  enough alone. The handler that is registered is dead code and must answer 500.
- **A body** is listened to from the first moment, kept up to a cap (copied), has 2 s, and is given to the
  handler whole or not at all: one that broke off, or differs from its declared length, is a 400.
- **Every answer** is written whole and at once, with the build id, then the connection stays at most 1 s
  while the client still sends (20 at a time), and closes.
- **A watchdog** answers 504 after 12 s, and 2 s later the connection is destroyed, whatever the handler does.
- **The log** has types and constants only, 60 lines a minute and 400 in all. Nothing a client sends writes one.

It depends on how `dart:io` drains and closes: run its tests, and those of the function, with the SDK the
function is compiled with (3.13.7), on Linux. One function per package, declared once.
