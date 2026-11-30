# google_sign_in_dart_example

Demonstrates how to use `google_sign_in` and `google_sign_in_dart` to provide Google Sign In on desktop (macOS, Windows, Linux).

On Android and iOS the app signs in through the `google_sign_in` plugin, which reads the Firebase app
configuration of your own project: add `android/app/google-services.json` and
`ios/Runner/GoogleService-Info.plist` before you build for those platforms. They are not committed
(see `.gitignore`). On desktop, replace the client ID and the exchange endpoint in `lib/main.dart`
with your own.
