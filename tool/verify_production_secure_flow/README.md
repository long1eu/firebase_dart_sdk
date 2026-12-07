# secure_flow production verification kit

The unit tests of `secure_flow` and of `firebase_auth_providers_dart` run their browser flows against fake identity
providers and a fake `grecaptcha`. This kit runs them against the **real** services, with your browser and your
sign-ins, and prints `PASS`, `FAIL`, `INCONCLUSIVE` or `SKIPPED` for each check with a one-line explanation:

- `OAuthFlow.discovery` (secure_flow 0.3.0) against Google: the discovery document, PKCE, a nonce, the code exchange
  at the document's `token_endpoint` inside `map`, and a Firebase sign-in with the ID token;
- the discovery cache on disk (`FileOidcConfigurationCache`): whether a second run is served from the file or
  revalidated with a 304;
- the GitHub loopback sign-in of `firebase_auth_providers_dart` and a Firebase sign-in with its access token;
- `AppVerification.recaptchaV2Loopback`: whether Google issues a reCAPTCHA v2 token on a `localhost` page;
- reCAPTCHA Enterprise on a `localhost` page, and whether Firebase accepts the token, when the project protects email
  and password sign-in with it;
- Facebook Login for Devices (`FacebookDeviceFlow`) and a Firebase sign-in with its access token
  (`signInWithFacebookDevice`): no browser on this machine, a code you type on any device;
- Sign in with Apple through your relay (`AppleWebFlow`, `authorizeWithApple`), a Firebase sign-in with the ID token
  and the raw nonce, and `revokeTokenWithAuthorizationCode` with the relay's code and its `redirectUri`;
- that Sign in with Apple without a relay refuses to run and shows nothing (`apple-no-relay`, which needs nothing
  and always runs).

Results of real runs are kept in `reports/` (latest: [2026-11-28](reports/2026-11-28.md)).

It is a small package of its own: `lib/verify_production_secure_flow.dart` holds the checks, `bin/` the command line,
`test/` the unit tests against fakes (`dart test` in this folder). `run.sh` runs it.

## Before you run it: checklist

The kit creates nothing in the cloud. Each check needs what its line below lists, and is `SKIPPED` without it, so
set up only the checks you want. Use a Firebase project you can spare (placeholders below: `my-project` for the
project id).

**Every check that signs in to Firebase** (`google-discovery`, `github`, `facebook-device`, `apple-web`, and the Firebase part of
the reCAPTCHA checks):

- [ ] Firebase console, Project settings, General: note the **project id** and the **Web API key**. The key must
      have no application restriction (a program on a desktop sends no referrer, package name or bundle id); an API
      restriction is fine if it allows the Identity Toolkit API.
- [ ] Firebase console, Authentication, Settings, Authorized domains: `localhost` is listed (it is by default).

**`google-discovery` and `google-discovery-cache`**:

- [ ] Google Cloud console of the same project, Google Auth Platform (APIs and services, Credentials), Clients,
      Create client, application type **Desktop app**. Note its **client id** and **client secret**. A Desktop
      client needs no redirect URI: Google accepts `http://127.0.0.1:<any port>` for it.
- [ ] Google Auth Platform, Audience: if the app is in testing, add the Google account you will sign in with as a
      test user.
- [ ] Firebase console, Authentication, Sign-in method: **Google** enabled. If the Desktop client is in another
      Google Cloud project, add its client id under "Safelist client IDs from external projects".

**`github`**:

- [ ] GitHub, Settings, Developer settings, **OAuth Apps**, New OAuth App (an OAuth App, not a GitHub App).
      Authorization callback URL: exactly `http://127.0.0.1`, with no port and no `/` at the end. GitHub then
      accepts a redirect to `http://127.0.0.1:<any port>`; with `http://127.0.0.1/` it answers "The redirect_uri is
      not associated with this application". Homepage URL: anything, such as `http://127.0.0.1`.
- [ ] Generate a **client secret** in the app, and note it with the **client id**.
- [ ] Firebase console, Authentication, Sign-in method: **GitHub** enabled with that client id and secret. The
      backend checks the access token against the app configured there, and refuses one of another app. An OAuth
      App has one callback URL, so while the project's GitHub provider uses this app, GitHub sign-in through the
      Firebase web handler (`https://my-project.firebaseapp.com/__/auth/handler`) does not work in that project:
      use a test project.
- [ ] If the GitHub account you sign in with shares its email with an account of the project under other providers,
      set the Google variables too: the check then links GitHub to that account and unlinks it again (see "One
      account per email" below).

**`recaptcha-v2`**, one of:

- [ ] the project's own key: set `RECAPTCHA_SITE_KEY=project`, and the kit reads it from the project
      (`v1/recaptchaParams`, which needs the Firebase variables). This is the key Firebase checks phone tokens
      against; its domains follow the authorized domains above, so `localhost` needs no extra step.
- [ ] or a key of your own: Google Cloud console, Security, reCAPTCHA (or the classic reCAPTCHA admin console), a
      **v2 "I'm not a robot" checkbox** key with `localhost` added to its domains (keys do not allow it by default;
      Google advises it only on a development key). Note the **site key**. Firebase does not accept tokens of
      this key; the check only shows whether Google issues one on `localhost`.

**`recaptcha-enterprise`** (optional):

- [ ] Google Cloud console, Security, reCAPTCHA: a **website** key (score based, no checkbox) with `localhost` in
      its domains. Note the **site key**. The kit asks Google for a token with it.
- [ ] To have Firebase check the token as well: Firebase Authentication with Identity Platform, reCAPTCHA
      Enterprise turned on for **email and password** in `ENFORCE` mode, **Email/Password** sign-in enabled, and
      `localhost` in the domains of the web key Firebase uses. Then set `RECAPTCHA_ENTERPRISE_SITE_KEY=project`
      (the kit reads that key from `v2/recaptchaConfig`) or to that same key. The kit signs up one account with a
      random `@example.com` address and a random password, which it deletes again.

**`facebook-device`**:

- [ ] Meta for Developers, a Meta app of type Consumer (or one with Facebook Login) you can spare. Note its **app id**
      (App settings, Basic) and its **client token** (App settings, Advanced, Security, Client token). "Because client
      tokens are embedded in apps, they are not secret" ([Facebook's access token
      guide](https://developers.facebook.com/docs/facebook-login/guides/access-tokens)); the **app secret** never goes
      into the kit.
- [ ] Facebook Login, Settings: **Login from Devices** set to **Yes**.
- [ ] In development mode, the Facebook account you sign in with must have a role in the app (admin, developer or
      tester). `public_profile` is the only permission asked for, so no App Review is needed for the check. (A live
      app that asks for `email` or more may need App Review.)
- [ ] Firebase console, Authentication, Sign-in method: **Facebook** enabled with the same app id and its **app
      secret** (the secret stays in the console).

## Commands

From the repository root. Put every value in the environment: the kit reads credentials from nowhere else, since a
command-line argument would be visible to other users in the process list, and it never prints them. `read -rs`
keeps a secret out of the shell history.

    export FIREBASE_TEST_PROJECT_ID=my-project
    read -rs FIREBASE_API_KEY && export FIREBASE_API_KEY
    export GOOGLE_DESKTOP_CLIENT_ID=1234567890-abc.apps.googleusercontent.com
    read -rs GOOGLE_DESKTOP_CLIENT_SECRET && export GOOGLE_DESKTOP_CLIENT_SECRET
    export GITHUB_CLIENT_ID=Ov23li...
    read -rs GITHUB_CLIENT_SECRET && export GITHUB_CLIENT_SECRET
    export RECAPTCHA_SITE_KEY=project                 # or the site key of a v2 checkbox key
    export RECAPTCHA_ENTERPRISE_SITE_KEY=project      # optional; or the site key of an Enterprise website key
    export FACEBOOK_APP_ID=1234567890123
    read -rs FACEBOOK_CLIENT_TOKEN && export FACEBOOK_CLIENT_TOKEN   # the client token, never the app secret

    tool/verify_production_secure_flow/run.sh                  # prints the plan, does nothing
    tool/verify_production_secure_flow/run.sh --yes            # runs every check whose variables are set
    tool/verify_production_secure_flow/run.sh --yes --only=github,recaptcha-v2

Options: `--yes`, `--only=<check>,...`, `--help`. Run it on a machine with a desktop: each check opens your default
browser (the plan says how many pages). Sign in, tick the checkbox, and come back to the terminal; each page tells
you when it is done. A page that gets no answer ends its check after five minutes. `facebook-device` opens nothing:
it prints `Open https://www.facebook.com/device on any device and enter the code ABC123. Enter a code only if you
asked for it yourself, just now.`; do that (a phone is
fine) before the code expires (seven minutes at Facebook; the check waits up to ten).

Save the report: `... --yes 2>&1 | tee verify_secure_flow_report.txt`. It holds the project id, lengths and error
codes, and no credentials, codes or tokens, except the short Facebook user code you have to read to type it; that
code is useless once the check has ended (it expires within minutes and was already used).

**`apple-web`** (the steps are in [`examples/cloud_functions`](../../examples/cloud_functions/README.md#sign-in-with-apple)):

- [ ] Apple Developer Program, a primary App ID with Sign in with Apple, and a **Services ID** with Sign in with
      Apple, whose Website URLs list the relay's domain and its return URL (`https://apple-relay.example.com/apple`).
- [ ] The reference relay deployed on its own origin at that URL, with `APPLE_SERVICES_ID` set; a `POST` of nothing
      answers `400`.
- [ ] Firebase console, Authentication, Sign-in method: **Apple** enabled with the **Services ID**, and its OAuth code
      flow configuration (team ID, key ID, private key) filled in for the revocation.
- [ ] An Apple account, best one that never signed in to this Services ID, so that the first-time name and email
      come (revoke it under appleid.apple.com, Sign-In and Security, Sign in with Apple, to see it again).
- [ ] `APPLE_SERVICES_ID` (the Services ID) and `APPLE_RETURN_URL` (the relay's return URL). Neither is a secret,
      and Apple's key never goes into the kit.

## What it does to your project

- For `google-discovery`, `github`, `facebook-device`, `apple-web` and a protected `recaptcha-enterprise`, one sign-in each to Firebase
  Authentication. When the backend says the account is new (`isNewUser`), the kit deletes it right after the check
  (`accounts:delete` with the account's ID token), so that the next check does not run into it. An account that
  existed before the run is never deleted, and the line says so; a missing `isNewUser` counts as existing. If a
  deletion fails, the line gives the uid to delete by hand (Authentication, Users).
- For `github`, when the GitHub email already has an account under other providers and the Google variables are
  set: GitHub is linked to that account for the length of the check, then unlinked. See below.
- Google's discovery document is cached in a new private temporary directory, which is removed at the end, also
  after a failure and after Ctrl-C.
- Nothing else: it creates no key, client, provider or other resource, and sends no SMS.

## The checks and how to read them

| id | what it does | what a result means |
| --- | --- | --- |
| `google-discovery` | `OAuthFlow.discovery` with the issuer `https://accounts.google.com` and the Desktop client: PKCE (S256), a state and a nonce; inside `map`, the code is exchanged at `configuration.tokenEndpoint` with the client secret, and the ID token's `nonce`, `aud` and `iss` are checked; then `signInWithCredential` (`signInWithIdp`) with the ID token. | `PASS` names how the document came (`HTTP 200`), the token endpoint it used, and whether the Firebase account is new. The kit also checks that the Firebase ID token is for `FIREBASE_TEST_PROJECT_ID`. `FAIL` with `discovery failed: ...` is the document; `the token endpoint answered HTTP 400 (invalid_client)` is the client id or secret; `invalid-credential` or `invalid-idp-response` from Firebase means the client is not allowed for the project's Google provider. |
| `google-discovery-cache` | A new `OidcDiscovery` on the same cache file fetches the document again, as a second run of a program would. | `PASS` says which: `fresh from the cache file, without a request` (Google sends `max-age=3600`, so this is expected within the hour), or `revalidated ... HTTP 304`. `INCONCLUSIVE`: a conditional request got a new document. `FAIL`: an unconditional request, so the file was not used. `SKIPPED` when `google-discovery` stored no document in the same run. |
| `github` | `authorizeWithOAuthLoopback(OAuthLoopbackProvider.github(...))`: the browser sign-in and the code exchange with the client secret; then `signInWithCredential` (`signInWithIdp`) with the access token. When Firebase answers `account-exists-with-different-credential`, it links GitHub to the existing account and unlinks it again (next section). | `PASS` with the account's state; `PASS ... linked to the existing account <uid>, then unlinked`; or `PASS ... linking needs the google check's credentials` without the Google variables. `INCONCLUSIVE` when the Google sign-in was with another email, landed on a new account, or the account has another GitHub identity linked (`provider-already-linked`): nothing was linked. `FAIL` when the link returns another uid, github.com is missing from the providers afterwards, or the unlink failed. `invalid-credential` from Firebase: the project's GitHub provider has another app's id or secret. |
| `recaptcha-v2` | The token source of `AppVerification.recaptchaV2Loopback()`, called as a phone request would call it, with `RECAPTCHA_SITE_KEY` (or the project's key). | `PASS`: Google issued a token on `localhost`; the line says whether the key is the project's. If the page shows "ERROR for site owner: Invalid domain for site key", `localhost` is missing from the key's domains, and the check ends after the timeout. |
| `recaptcha-enterprise` | `RecaptchaFlow.enterprise` on a `localhost` page. With the Firebase variables, it reads `v2/recaptchaConfig`; when the key is the project's and email and password is under `ENFORCE` or `AUDIT`, the token comes from the client's `recaptchaEnterprise` source during `createUserWithEmailAndPassword`. | `PASS ... Firebase accepted it` under `ENFORCE`: the backend verified the token. Under `AUDIT` the sign-up passes whatever the token, and the line says acceptance is not proven. Otherwise `PASS` means only that Google issued a token, and the line says why Firebase did not check it. `FAIL` with `invalid-recaptcha-token` or `invalid-recaptcha-action`: Firebase refused it. |
| `facebook-device` | `signInWithFacebookDevice(FacebookDeviceFlow(clientAccessToken: '<FACEBOOK_APP_ID>\|<FACEBOOK_CLIENT_TOKEN>'))` with `public_profile`: `device/login` of the pinned Graph API version, the code on the terminal, polling of `device/login_status` (at least every five seconds), then `signInWithIdp` with the access token. | `PASS` names the Graph API version and the account's state. `FAIL` with `invalid-oauth-response, Facebook deviceLoginDisabled ... error 3`: Login from Devices is off. `invalid-oauth-response, Facebook refused HTTP 400 error <n>`: Facebook refused the app id or client token (`error 190` is a wrong token). `timeout`: the code was not entered in time. `ArgumentError (clientAccessToken)`: the app id is not digits, or the client token is malformed. `invalid-credential` from Firebase is expected when the project's Facebook provider is set up with another Meta app (another app id or secret): the backend checks the token against that app. |
| `apple-no-relay` | `canSignInWithApple()` and `authorizeWithApple()` with no relay and a presenter that records what it is shown. Needs no variable, contacts nothing, always runs. | `PASS`: `canSignInWithApple` was false, and `authorizeWithApple` threw `operation-not-supported-in-this-environment` with nothing shown. `FAIL` otherwise. |
| `apple-web` | `authorizeWithApple(relay: AppleRelay(servicesId: APPLE_SERVICES_ID, returnUrl: APPLE_RETURN_URL))` with `name` and `email` (`response_mode=form_post`): the browser shows Apple's page, the relay hands the answer to the loopback listener; then `signInWithCredential` with the ID token and the raw nonce, and `revokeTokenWithAuthorizationCode(code, redirectUri: APPLE_RETURN_URL)`. | `PASS` says that `aud` was the Services ID and the nonce matched, whether the token had an email, whether Apple sent the first-time `user`, the account's state, and that the revocation passed. `FAIL ... revokeTokenWithAuthorizationCode with redirectUri: <code>`: the sign-in worked and the revocation did not (check the code flow configuration). `INCONCLUSIVE`: Apple sent no code. `invalid-credential`: the Apple provider's Services ID is not `APPLE_SERVICES_ID`. `timeout`: no answer came back; note whether the relay page submitted by itself, needed its button, or the browser showed a prompt or a warning, with the browser, its version and the OS. |

## One account per email

A project set to one account per email address answers a GitHub sign-in with `account-exists-with-different-credential`
(`needConfirmation`) when an account with the same email exists under other providers (Google, a password, an OpenID
Connect provider). Firebase accepted the GitHub credential, but signs in to that account only once GitHub is linked
to it. The `github` check then:

1. Without `GOOGLE_DESKTOP_CLIENT_ID` and `GOOGLE_DESKTOP_CLIENT_SECRET`: ends `PASS` with the note "linking needs
   the google check's credentials", changes nothing and names no uid.
2. With them: signs in to the account with Google. It reuses the Google ID token of `google-discovery` when that
   check got one in the same run; otherwise the browser shows one more Google sign-in page. The Google account must
   have the email Firebase named, and the sign-in must land on an account that existed (not a new one); otherwise
   nothing is linked.
3. Links the GitHub credential to that account (`signInWithIdp` with the account's ID token: `linkWithIdp`), and
   checks that the uid stays that of the existing account and that `github.com` is among its providers.
4. Restores the account: removes `github.com` again (`accounts:update` with `deleteProvider`), and only when this
   run linked it. It ends `PASS: GitHub sign-in linked to the existing account <uid>, then unlinked`.

The existing account is never deleted. If the unlink fails, the check ends `FAIL` and the clean-up line gives the
uid whose GitHub provider to remove by hand (Authentication, Users). When GitHub is already linked to the account,
the sign-in lands on it directly: `PASS` as for any account that existed before, with nothing linked or unlinked.

Exit code: 0 when no check failed, 1 when one is `FAIL`, 2 without `--yes` or when no check has its variables, 64
for an unknown option, 130 after Ctrl-C.

What to send back: the whole report, to the maintainer who asked you to run the kit.

## Not verified

- **Whether Firebase accepts a reCAPTCHA v2 token from a `localhost` page.** Only `accounts:sendVerificationCode`
  (and the start of an SMS second factor) takes a v2 token, and a real phone number gets an SMS. A test phone
  number of the console needs no proof at all, so a token sent with it proves nothing. The kit stops at "token
  issued"; checking acceptance needs one SMS to a real number, by hand.
- A sign-in that goes through a provider app (`ProviderAppPresenter`) or the console presenter over SSH: the kit
  uses the system browser.
- `facebook-device` with a live-mode Meta app and permissions beyond `public_profile` (App Review), and a person who
  declines on Facebook's page: Facebook documents no error for that, so the check then fails with whatever error
  Facebook sends, or with `timeout` when the code expires.
- Browsers on Windows and Linux: the kit was written on macOS; run it there too if those matter. For `apple-web`,
  record for each browser whether the relay page went back to the app by itself, needed its button, or showed a
  prompt (Chrome's Local Network Access may one day ask before a public page posts to `127.0.0.1`).
- `apple-web` without scopes (still `response_mode=form_post`), the person's cancel on Apple's page (`user-cancelled`), and
  the native sheet on macOS and iOS (its code is revoked without a `redirectUri`): by hand.
- Other OpenID Connect issuers than Google, and `OAuthLoopbackProvider.discover` with Identity Platform providers.
