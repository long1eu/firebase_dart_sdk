# flutterfire_provider_web

Integration tests in Chrome of `FlutterFireAuthTokenProvider`
(`cloud_firestore_dart_flutterfire`) against the real `firebase_auth_web` plugin and the Auth
emulator, for the web behaviour that fakes did not reproduce:

1. A spurious end of `idTokenChanges()` (the plugin closes its controller when an
   `idTokenChanges()` listener and then a `userChanges()` listener cancel): the provider listens
   again and keeps following the user.
2. The app is deleted and created again under the same name, with another user: the old provider
   is closed (`uid`, `isClosed`, `getAccessToken`, `waitForCurrentUser`) and never returns a token;
   the new app's listeners and a new provider keep working.
3. The same with the same user: the old provider is closed too.
4. Sign-in, refresh, switch of users, sign-out: every token's `sub` is the provider's `uid`.
5. A `userChanges()` listener of the old app cancelled before the delete: asking the old provider
   after the recreate, or disposing it as the first call (5b), leaves the new app's `userChanges()`
   and `idTokenChanges()` open.

The dependency ranges are those of `cloud_firestore_dart_flutterfire`; `pubspec.lock` records the
`firebase_auth_web` version the run used. No real Firebase project is used: the app options are
fake and the project is `demo-provider-web`.

## Run it

Needs Flutter, Chrome, a [ChromeDriver](https://googlechromelabs.github.io/chrome-for-testing/)
of the same major version as Chrome, Java and the Firebase CLI. From this directory:

```sh
firebase emulators:start --only auth --project demo-provider-web   # Auth on 127.0.0.1:9099
chromedriver --port=4444 &
flutter pub get
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/provider_test.dart \
  -d web-server --browser-name=chrome --driver-port=4444
```

`firebase emulators:start` needs a `firebase.json` with an `auth` emulator on port 9099, in the
directory it runs in. `--dart-define=AUTH_HOST=...` and `--dart-define=AUTH_PORT=...` point the
tests at another emulator. Lines that start with `[provider-web]` in the output say what the plugin
and the provider did.
