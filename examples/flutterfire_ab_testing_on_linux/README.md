# flutterfire_ab_testing_on_linux

A Flutter Linux desktop app, written against the **official FlutterFire API** (`firebase_core`,
`firebase_remote_config`, `firebase_analytics`), that takes part in a Firebase **A/B Testing** experiment of the
Remote Config kind. Remote Config is done by
[`firebase_remote_config_dart_platform`](../../firebase_remote_config/firebase_remote_config_dart_platform/), Analytics
by [`firebase_analytics_dart_platform`](../../firebase_analytics/firebase_analytics_dart_platform/) over the gtag
transport. To Firebase the app is a **web app** of the project: it runs with that web app's options, and its events go
to that web app's GA4 stream.

> **Not released.** The packages come from the source tree. The gtag transport is **experimental**
> ([docs/analytics_gtag.md](../../docs/analytics_gtag.md)). The first run against the live experiment reached GA4
> Realtime, and the A/B Testing results page counted all 10 users in their variants (see "What was observed").

## What it does

In this order, once per start:

| Step | Where |
| --- | --- |
| `FirebaseAnalyticsDart.configure(transport: AnalyticsTransport.gtag(measurementId:, firebaseInstallationId:))`: the installation id is the one Remote Config fetches with, from `FirebaseRemoteConfigDart.installationIdFor(app)`, sent as `_fid` | `AbRun.start` in `lib/ab_run.dart` |
| `FirebaseRemoteConfigDart.use(analyticsFor: (app) => AbtConnector(app))`: the connector passes the experiments to `setExperimentProperties` and logs `set_firebase_experiment_state` | `AbRun.start`, `AbtConnector` |
| `Firebase.initializeApp` with the web app's options and its `measurementId` | `AbRun.start` |
| `setDefaultEventParameters({'run_id': ...})`, user property `linux_run`, event `linux_abt_start` | `AbRun.run` |
| Remote Config: fetch timeout 30 s, minimum interval 0, defaults `abt_linux_variant = none`, `abt_linux_goal_rate = 0`, custom signal `abt_linux_demo = 1` (sent as the string `"1"`) | `AbRun.run` |
| `fetchAndActivate()`; the activate hands the experiment over: user property `firebase_exp_<n>` = variant id, then `set_firebase_experiment_state` | `AbRun.run` |
| Reads `abt_linux_variant` and its source; logs `linux_abt_variant` (`variant`, `source`; `debug_mode` with `--debug-mode`) | `AbRun.run` |
| Logs `linux_abt_goal` with the probability `abt_linux_goal_rate` when the template gives one, always otherwise (a synthetic goal, so the results page shows a difference) | `AbRun.run` |
| Sends now: `FirebaseAnalyticsDart.clientFor(app).flush()` | `AbRun.run` |
| The report (JSON, no client id, no installation id, no API key) and the exit code | `AbRun.finish` |

What goes to GA4, per installation, each with `run_id` and `ep.origin=firebase`, every request with `_fid`:
`linux_abt_start`, `set_firebase_experiment_state` (carrying `up.firebase_exp_<n>`), `linux_abt_variant`, and
`linux_abt_goal` when drawn. That is what the Firebase JavaScript SDK 12.8 and 13.4 send for the same app
([docs/analytics_gtag.md](../../docs/analytics_gtag.md), section 3, "What the Firebase JavaScript SDK adds").

## The experiment

Project `flutter-sdk` (number `233259864964`), web app `firebase_core_dart`
(`1:233259864964:web:95ef638de4a4693dd583d1`, stream `G-QN4VC4V9SG`):

- Experiment `abt_1`, "Linux A/B demo": Remote Config names it `_exp_abt_1`, so the user property is
  `firebase_exp_abt_1` (a GA4 user-scoped custom dimension exists for it, and "Linux run" for `linux_run`).
- Targeting: that web app, and the custom signal `abt_linux_demo` exactly matching `"1"`. Exposure 100%, equal
  weights.
- `abt_linux_variant` (string): baseline `baseline`, Variant A `variant_a`, default `none`.
  `abt_linux_goal_rate` (number): `0.3` / `0.7`, default `0`.
- Goal: `linux_abt_goal`. No activation event (not supported for web).

## Settings

| Setting | What it is |
| --- | --- |
| `--dart-define=API_KEY=...` | `apiKey` of the web app. Not committed. It must not be limited to HTTP referrers: the app sends none |
| `--dart-define=APP_ID=...`, `PROJECT_ID`, `SENDER_ID` | The web app's `appId`, the project id and number |
| `--dart-define=MEASUREMENT_ID=G-...` | The web app's GA4 stream (also `--measurement-id=G-...`) |
| `--run-id=<id>` | `run_id` of every event and the user property `linux_run`: 1 to 36 letters, digits, `-` or `_`. By default `local-` and six random characters |
| `--exit-when-done` | Exit once everything was sent: 0 if the run succeeded, 1 otherwise |
| `--report=<path>` | Write the report as JSON |
| `--debug-mode` | Add `debug_mode` to `linux_abt_variant`, so the device shows in DebugView with its user properties |

A run **succeeded** when every request (Installations, Remote Config, `/g/collect`) got a 2xx answer, the variant came
from the server (`variantSource` is `valueRemote`), an `up.firebase_exp_*` went out, and the app's events went out
with the run id. The report also has `activated`, `variant`, `goalRate`, `goalLogged`, `experimentsReceived` (what
Remote Config handed to Analytics: `firebase_exp_<n>` to the variant id), `experimentPropertiesSent` (the same as they
went out), `fidSentEverywhere`, and each request's endpoint, status and events.

## Running it on Linux

GA4 drops gtag traffic from cloud data centres (GitHub runners get HTTP 204 and nothing reports), so the run is on a
Linux machine on an ordinary network. You need Flutter with the Linux desktop toolchain, `xvfb-run`,
`dbus-run-session` and `python3`. From the root of the repository:

```sh
API_KEY=<apiKey of the web app> tool/run_ab_on_linux.sh 10 mbp1206
```

It builds the release binary once, runs it 10 times as 10 new installations (`--run-id=mbp1206-i1` to `-i10`, each
with its own `XDG_DATA_HOME`, so a new installation id and a new GA client id), and writes `report<i>.json`,
`installs.log`, `environment.txt` and `summary.md` to `./abt-run-mbp1206` (or `$OUT`). The summary has one row per
installation (variant, source, experiments received and sent, `_fid`, goal, statuses) and the count per variant; the
script exits 1 unless every installation succeeded. `APP_ID`, `PROJECT_ID`, `SENDER_ID` and `MEASUREMENT_ID` default
to the experiment's web app above.

By hand, from this folder:

```sh
flutter pub get
flutter build linux --release --dart-define=API_KEY=... \
  --dart-define=APP_ID=1:233259864964:web:95ef638de4a4693dd583d1 --dart-define=PROJECT_ID=flutter-sdk \
  --dart-define=SENDER_ID=233259864964 --dart-define=MEASUREMENT_ID=G-QN4VC4V9SG
XDG_DATA_HOME=$(mktemp -d) xvfb-run -a dbus-run-session -- \
  build/linux/x64/release/bundle/flutterfire_ab_testing_on_linux --run-id=my-run-1 --exit-when-done --report=report.json
```

### Before the first run: does Remote Config serve the experiment to this SDK?

Web experiments need "Firebase JavaScript SDK v12.8.0 or later", and the fetch carries `sdk_version`; ours sends the
version of `firebase_remote_config_dart` (`0.1.2`). This check makes one installation and fetches with both versions
and the same installation id, so both answers are for the same user. It needs `curl` and `python3`:

```sh
API_KEY=<apiKey of the web app>
APP_ID=1:233259864964:web:95ef638de4a4693dd583d1
FID=$(python3 -c 'import os,base64; b=bytearray(os.urandom(17)); b[0]=0x70|(b[0]&15); print(base64.urlsafe_b64encode(bytes(b)).decode()[:22])')
TOKEN=$(curl -s -X POST "https://firebaseinstallations.googleapis.com/v1/projects/flutter-sdk/installations" \
  -H "x-goog-api-key: $API_KEY" -H 'Content-Type: application/json' \
  -d "{\"fid\":\"$FID\",\"appId\":\"$APP_ID\",\"authVersion\":\"FIS_v2\",\"sdkVersion\":\"w:0.6.19\"}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["authToken"]["token"])')
for v in 0.1.2 12.8.0; do
  echo "== sdk_version $v"
  curl -s -X POST "https://firebaseremoteconfig.googleapis.com/v1/projects/233259864964/namespaces/firebase:fetch?key=$API_KEY" \
    -H 'Content-Type: application/json' \
    -d "{\"sdk_version\":\"$v\",\"app_instance_id\":\"$FID\",\"app_instance_id_token\":\"$TOKEN\",\"app_id\":\"$APP_ID\",\"language_code\":\"en-US\",\"custom_signals\":{\"abt_linux_demo\":\"1\"}}" \
    | python3 -c 'import json,sys; r=json.load(sys.stdin); print("abt_linux_variant =", r.get("entries",{}).get("abt_linux_variant")); print("experiments =", r.get("experimentDescriptions"))'
done
```

Both should print `abt_linux_variant = baseline` or `variant_a` (the same for both, one installation) and an
experiment `_exp_abt_1` with its `variantId`. If only `12.8.0` does, the server gates experiments on `sdk_version`: stop
and decide with the owner (send a JavaScript-shaped version, or ask Google). If neither does, check the targeting (the
app, the signal) and that the experiment is running. The check registers one installation in the project and sends
nothing to Analytics.

## Tests

`test/app_test.dart` runs the app against a `MockClient` that answers as Installations, Remote Config (a template with
`abt_linux_variant = variant_a`, `abt_linux_goal_rate = 0.7` and the experiment `_exp_42`, variant `1`) and
`/g/collect` do: nothing leaves the process. It checks that the fetch sends `custom_signals {"abt_linux_demo": "1"}`,
that the variant comes from the server, that Remote Config hands `firebase_exp_42 = 1` to Analytics, that every
`/g/collect` request carries `_fid` equal to the installation id of the fetch, that the four events go out in order
with the run id and `ep.origin=firebase`, that `up.firebase_exp_42` goes out, and that the report holds neither the
installation id, the client id nor the API key. CI runs it in the Flutter job.

```sh
flutter test
```

## What to look for

| Where | What | When |
| --- | --- | --- |
| `summary.md` | every installation succeeded, `variantSource` `valueRemote`, `firebase_exp_abt_1` received and sent, `_fid` yes, about half per variant | end of the run |
| GA4 Realtime | one user per installation; `set_firebase_experiment_state`, `linux_abt_variant`, `linux_abt_goal` | 1 to 5 minutes |
| GA4 DebugView | with `--debug-mode`, the device and its user properties, `firebase_exp_abt_1` among them | seconds |
| GA4 Explore | users by the custom dimension of `firebase_exp_abt_1`, values `0` and `1` | 24 to 48 hours |
| A/B Testing results | users per variant above 0, `linux_abt_goal` per variant | the next day; allow 48 hours |

## What was observed

On 2026-12-06, from 18:28 UTC, on a Linux container (Debian 13, x86_64) on a home network:

- **The `sdk_version` check.** `0.1.2` and `12.8.0` both got the experiment, as `_exp_abt_1` (not `_exp_1`), with
  the same variant for the one installation. The server does not gate experiments on `sdk_version`.
- **`tool/run_ab_on_linux.sh 10 mbp1206`.** 10 of 10 installations succeeded, every one with `variantSource`
  `valueRemote`: baseline 4, `variant_a` 6. Each sent `up.firebase_exp_abt_1` and `_fid` on every `/g/collect`
  request; the statuses of each were 200, 200, 204 and 204. The goal was logged by 4 installations, all
  `variant_a`.
- **GA4 Realtime**, a few minutes later: `set_firebase_experiment_state` and the `linux_abt_*` events, and the user
  property `firebase_exp_abt_1` on the active users.
- **A/B Testing results page**, updated 2026-12-07 08:58: total users 10, baseline 4 and Variant A 6, the same split
  as the runs. For the goal `linux_abt_goal`: baseline 0 of 4, Variant A 4 of 6 (67%), "Variant A is outperforming
  Baseline", p = 0.018. The goal is synthetic (the template sets its rate per variant), so the result shows that the
  page counts Linux installations in their variants, not that one variant is better.
