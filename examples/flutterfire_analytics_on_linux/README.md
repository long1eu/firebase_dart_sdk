# flutterfire_analytics_on_linux

A Flutter Linux desktop app written against the **official FlutterFire API** (`firebase_core` and
`firebase_analytics`), running on Linux, where FlutterFire has no Analytics implementation of its own. The work is
done by [`firebase_analytics_dart`](../../firebase_analytics/firebase_analytics_dart/) through
[`firebase_analytics_dart_platform`](../../firebase_analytics/firebase_analytics_dart_platform/), which Flutter
registers before `main()` on Linux. Apart from `pubspec.yaml`, the only sign of it is one call at start,
`FirebaseAnalyticsDart.configure(transport: ...)`, which says where the events go.

> **Not released.** Neither package is on pub.dev yet, so this example takes them from the source tree. The gtag
> transport it uses is **experimental**: it speaks the undocumented protocol of gtag.js
> ([docs/analytics_gtag.md](../../docs/analytics_gtag.md)), which Google can change without notice.

When it starts, the app logs a few events with a run id, sends them at once, and shows each request it made, the
events in it and Google's answer. With `--exit-when-done` it then exits, 0 if every request was accepted, which is
how CI runs it.

| What | Where |
| --- | --- |
| `FirebaseAnalyticsDart.configure` with `AnalyticsTransport.gtag(measurementId:)`: no API secret, no relay | `ExampleRun.start` in `lib/example_run.dart` |
| `Firebase.initializeApp(options: ...)` with the measurement id (Linux has no native configuration file) | `ExampleRun.start` |
| `setDefaultEventParameters({'run_id': ...})`, `setUserProperty(name: 'linux_run')`, `logScreenView`, `logEvent` (three custom events, one with `debug_mode`), `logLogin` | `logExampleEvents` in `lib/example_events.dart` |
| Sending now: `FirebaseAnalyticsDart.clientFor(app).flush()` (the official API has no flush) | `ExampleRun.send` |
| What went on the wire: an `http.Client` that wraps the real one and decodes each `/g/collect` body | `lib/recording_client.dart`, shown by `lib/analytics_page.dart` |
| The report (JSON, no client id) and the exit code | `ExampleRun.finish` |

The events, in the order they reach Google Analytics, each with `run_id`:

| Call | Sent as | Parameters besides `run_id` |
| --- | --- | --- |
| `logScreenView(screenName: 'linux_example_home')` | `page_view` (a web stream has no `screen_view`) | `page_title`, `page_location` (`app://<app id>/linux_example_home`), `screen_class`; the first event also carries the user property `linux_run` |
| `logEvent(name: 'linux_example_start')` | `linux_example_start` | `platform: linux` |
| `logLogin(loginMethod: 'linux_example')` | `login` | `method` |
| `logEvent(name: 'linux_example_debug')` | `linux_example_debug` | `debug_mode: true`, so this one event shows in DebugView |
| `logEvent(name: 'linux_example_done')` | `linux_example_done` | `events_logged: 5` |

## What Analytics on Linux does and does not do

The full comparison is [docs/analytics_parity.md](../../docs/analytics_parity.md); the adapter's
[README](../../firebase_analytics/firebase_analytics_dart_platform/README.md#how-it-differs-from-the-native-plugins)
lists how it differs from the native plugins. In short:

- **It sends what the app logs, and nothing else.** There are no automatic events: no `first_open`,
  `user_engagement`, `app_update` or screen tracking. Over gtag the first event of a client and of a session carry
  the flags gtag.js sends (`_fv`, `_ss`), from which Google Analytics itself derives `first_visit` and
  `session_start`; the client never sends those names.
- **No attribution, no device data.** There is no install referrer, no advertising id, no campaign data and no
  device block (model, OS version) unless the app passes `configure(device: ...)`. Audiences and predictive
  metrics that need app-stream data do not apply.
- **The data is web traffic of a web data stream.** The client cannot send to an app stream (that needs the
  native SDK's `app_instance_id`); `screen_view`, `ad_impression` and `in_app_purchase` are refused.
- **Invalid events throw** a `FirebaseException`, where the native SDKs drop them and log a line.
- **User properties** go out as `up.<name>`. In the one capture of gtag.js traffic, neither Realtime nor DebugView
  showed user properties; whether they reach the reports once registered as custom dimensions is open
  ([docs/analytics_gtag.md](../../docs/analytics_gtag.md), section 3).
- **The measurement id is public.** Anyone who has it can send events to the stream, as to any web site's.

## Dependencies

```yaml
dependencies:
  firebase_analytics: ^13.1.0
  firebase_analytics_dart_platform:
    path: ../../firebase_analytics/firebase_analytics_dart_platform
  firebase_core: ^5.1.0
dependency_overrides:
  firebase_analytics_dart:
    path: ../../firebase_analytics/firebase_analytics_dart
  firebase_app_dart:
    path: ../../firebase_core/firebase_app_dart
```

Outside this repository, use the `git:` dependencies of the
[adapter's README](../../firebase_analytics/firebase_analytics_dart_platform/README.md#how-to-enable-it) until the
packages are on pub.dev. `http` is only for the recording client.

## Settings

| Setting | What it is |
| --- | --- |
| `--dart-define=MEASUREMENT_ID=G-...` | The `G-…` id of a GA4 **web** data stream (Admin > Data streams). Required; the argument `--measurement-id=G-...` also works |
| `--run-id=<id>` | Sent as `run_id` with every event and as the user property `linux_run`: 1 to 36 letters, digits, `-` or `_`. By default `local-` and six random characters |
| `--exit-when-done` | Exit once the events were sent: 0 if every request was accepted with every event, 1 otherwise |
| `--report=<path>` | Write the report of the run as JSON: the run id, each request's endpoint, status and events, and the warnings. It holds no client id |

The arguments after `--` are the program's own: pass them to a built binary directly, or to `flutter run` with
`--dart-entrypoint-args`.

## Running it on Linux

You need Flutter with the Linux desktop toolchain (`clang`, `cmake`, `ninja`, `pkg-config`, GTK 3 headers; see
`flutter doctor`). Use a **test** stream: every run adds a user and events to its property. From this folder:

```sh
flutter pub get
flutter run -d linux --dart-define=MEASUREMENT_ID=G-XXXXXXXXXX
flutter build linux --release --dart-define=MEASUREMENT_ID=G-XXXXXXXXXX
build/linux/x64/release/bundle/flutterfire_analytics_on_linux --run-id=my-run-1 --exit-when-done --report=report.json
```

On a machine without a display, run the binary under `xvfb-run -a`. The client keeps its client id and its queue
in `firebase_dart_analytics` under the application support directory, which is under `$XDG_DATA_HOME`: point
`XDG_DATA_HOME` at a new folder to start as a new installation, a new user in Google Analytics.

### Tests

`test/app_test.dart` runs the app against a `MockClient` that answers as `/g/collect` does: nothing reaches Google
Analytics. It checks that every request goes to `/g/collect` with the stream's id and no `api_secret`, that the five
events go out in order with the run id, that the first carries the user property and the first-visit and
session-start flags, that only `linux_example_debug` has `debug_mode`, and that the page shows the result. CI runs
it in the Flutter job (`tool/test_all.sh examples/flutterfire_analytics_on_linux`, which also analyzes the app).

```sh
flutter test
```

## Verification against a real stream

The workflow [`analytics_linux_real.yml`](../../.github/workflows/analytics_linux_real.yml) builds the app for Linux
(release, Flutter 3.47.8) on a GitHub-hosted Ubuntu 26.04 runner and runs it under Xvfb once per new installation
(each with its own `XDG_DATA_HOME`, so its own client id). It has no secrets. It runs by hand only, from `main`:

```sh
gh workflow run analytics_linux_real.yml -R long1eu/firebase_dart_sdk --ref main \
  -f measurement_id=G-QN4VC4V9SG -f installs=3
gh run list -R long1eu/firebase_dart_sdk --workflow analytics_linux_real.yml --limit 1   # its id
gh run watch <run id> -R long1eu/firebase_dart_sdk
gh run download <run id> -R long1eu/firebase_dart_sdk -n analytics-linux-real -D analytics-linux-real
```

`G-QN4VC4V9SG` is the maintainer's test web stream, the one the Analytics probe and the gtag trials sent to. The run
fails unless every installation's `report<i>.json` says every request was accepted. The step summary lists the run
ids, `gh<run id>-<attempt>-i<installation>`, the HTTP statuses and the events. The artifact `analytics-linux-real`
has the reports, the log and the build environment.

Then, in the GA4 property of the stream, within a few minutes (for a run on a GitHub runner, nothing shows: GA4
drops data-centre traffic, see "What was observed"; the list below is for a run from a normal connection):

- **Realtime** (Reports > Realtime): one new user per installation, located where the runner was (a GitHub data
  centre). In "Event count by Event name": `page_view`, `linux_example_start`, `login`,
  `linux_example_debug` and `linux_example_done` once per installation, and `first_visit` and `session_start`, which
  Google Analytics derives. Click an event name, then `run_id`: the values are the run ids of the summary. A user
  property `linux_run` is not expected there (see above).
- **DebugView** (Admin > DebugView): a device per installation, with `linux_example_debug` only, and its `run_id`.
- **Standard reports**, 24 to 48 hours later (Reports > Engagement > Events): the same event names. To filter by
  `run_id` there, register it first as an event-scoped custom dimension (Admin > Custom definitions); it does not
  apply to events sent before.

Record what showed (and what did not) under "What was observed".

## What was observed

**GitHub-hosted runs (2026-12-06): accepted, but dropped by GA4.** Runs 47664285842 (about 15:02 UTC) and
47677826087 of `analytics_linux_real.yml` on a GitHub ubuntu runner (Azure, US): three fresh installs each, every
install one request answered with HTTP 204 carrying five events (`page_view`, `linux_example_start`, `login`,
`linux_example_debug`, `linux_example_done`); run ids `gh47664285842-1-i1` to `-i3` for the first. Nothing appeared in
Realtime, DebugView or the reports: GA4 discards gtag requests from cloud data centres after answering 204.

**From a home connection, the same requests showed (2026-12-06, 17:57 to 17:58 UTC).** Run ids
`mac1206-1758-dart` (the Dart client, with its `dart:io` user agent), `mac1206-1758-curl-dartua` and
`mac1206-1758-curl-chrome` (curl with a Chrome user agent). Realtime: 3 users in Cluj-Napoca and all 7 events,
`first_visit` and `session_start` included. DebugView: 3 devices, each with `linux_example_debug`, and the user
property `linux_run` visible. So the user agent is not the cause. The standard reports of these runs were not
looked at.

**This example, built for Linux and run on a Linux machine on a home connection (2026-12-06, 18:07 UTC).** Release
build on Debian 13 x86_64 (a container on a home server), three fresh installs under `xvfb`, run ids
`mbp1206-1807-i1` to `-i3`, each one request answered with HTTP 204. Realtime: the three users in Cluj-Napoca, with
`page_view`, `linux_example_start`, `login`, `linux_example_debug`, `linux_example_done`, `first_visit` and
`session_start` once each, and the three run ids under `linux_example_start` > `run_id`. DebugView: one device per
installation, each with `linux_example_debug` once and the user property `linux_run` set just before it.

**The real check** needs a machine that is not in a data centre: build and run the example by hand on a Linux
desktop or VM, with the flags of the workflow.

```sh
cd examples/flutterfire_analytics_on_linux
flutter build linux --release --dart-define=MEASUREMENT_ID=G-QN4VC4V9SG
export XDG_DATA_HOME="$(mktemp -d)"   # a new directory is a new installation and client id
build/linux/x64/release/bundle/flutterfire_analytics_on_linux \
  --run-id=mine-$(date -u +%H%M) --exit-when-done --report=report.json
```

Then look in Realtime and DebugView as above. The workflow proves the build and the requests, not the reports.

### Limits

This sends to a real stream over an undocumented endpoint, so the results depend on Google's servers at the time of
the run. Not tried: the relay and direct transports, consent (`setConsent`), `setAnalyticsCollectionEnabled`,
events queued while offline and sent in a later run, a real desktop session, other distributions, an ARM machine,
and Windows.
