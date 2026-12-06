#!/usr/bin/env bash
# Builds examples/flutterfire_ab_testing_on_linux (release) and runs it N times, each time as a new
# installation (its own XDG_DATA_HOME, so a new Firebase installation id and a new Analytics client id), under
# Xvfb. Run it on a Linux machine whose traffic GA4 keeps: GA4 drops gtag traffic from cloud data centres
# (GitHub runners), so the real run is on a machine on an ordinary network. Needs Flutter with the Linux desktop
# toolchain, xvfb-run, dbus-run-session and python3.
#
#   API_KEY=... tool/run_ab_on_linux.sh [installs] [run prefix]
#
# API_KEY is the browser key of the web app (not committed; it must not be limited to HTTP referrers). The other
# options default to the experiment's web app in the maintainer's project and can be overridden by APP_ID,
# PROJECT_ID, SENDER_ID and MEASUREMENT_ID. Reports, the log and a summary go to $OUT (default
# ./abt-run-<prefix>). Exits 1 unless every installation's report says succeeded.
set -euo pipefail

installs="${1:-10}"
prefix="${2:-abt$(date -u +%m%d-%H%M)}"
: "${API_KEY:?Set API_KEY to the apiKey of the web app}"
APP_ID="${APP_ID:-1:233259864964:web:95ef638de4a4693dd583d1}"
PROJECT_ID="${PROJECT_ID:-flutter-sdk}"
SENDER_ID="${SENDER_ID:-233259864964}"
MEASUREMENT_ID="${MEASUREMENT_ID:-G-QN4VC4V9SG}"

root="$(cd "$(dirname "$0")/.." && pwd)"
example="$root/examples/flutterfire_ab_testing_on_linux"
out="${OUT:-$PWD/abt-run-$prefix}"
mkdir -p "$out"
{ uname -srm; git -C "$root" rev-parse HEAD; flutter --version; } > "$out/environment.txt" 2>&1

(
  cd "$example"
  flutter pub get > /dev/null
  flutter build linux --release \
    --dart-define=API_KEY="$API_KEY" --dart-define=APP_ID="$APP_ID" \
    --dart-define=PROJECT_ID="$PROJECT_ID" --dart-define=SENDER_ID="$SENDER_ID" \
    --dart-define=MEASUREMENT_ID="$MEASUREMENT_ID"
)
app="$example/build/linux/x64/release/bundle/flutterfire_ab_testing_on_linux"

for i in $(seq 1 "$installs"); do
  run_id="$prefix-i$i"
  data="$(mktemp -d)"
  echo "== install $i, run id $run_id, $(date -u +%FT%TZ)"
  XDG_DATA_HOME="$data" timeout 120 xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session -- \
    "$app" --run-id="$run_id" --exit-when-done --report="$out/report$i.json" \
    || echo "== install $i exited with $?"
  rm -rf "$data"
done 2>&1 | tee "$out/installs.log"

python3 - "$out" "$installs" <<'EOF' | tee "$out/summary.md"
import json, sys, collections
out, n = sys.argv[1], int(sys.argv[2])
counts, failed = collections.Counter(), 0
print('| run id | variant | source | experiments received | up.firebase_exp_* sent | _fid | goal | statuses | ok |')
print('| --- | --- | --- | --- | --- | --- | --- | --- | --- |')
for i in range(1, n + 1):
    try:
        r = json.load(open(f'{out}/report{i}.json'))
    except Exception as e:
        failed += 1
        print(f'| install {i} | no report ({type(e).__name__}) | | | | | | | no |')
        continue
    counts[r['variant']] += 1
    failed += 0 if r['succeeded'] else 1
    statuses = ', '.join(str(q['status']) for q in r['requests'])
    print(f"| {r['runId']} | {r['variant']} | {r['variantSource']} | {json.dumps(r['experimentsReceived'])} "
          f"| {json.dumps(r['experimentPropertiesSent'])} | {'yes' if r['fidSentEverywhere'] else 'no'} "
          f"| {'yes' if r['goalLogged'] else 'no'} | {statuses} | {'yes' if r['succeeded'] else 'no'} |")
print()
print('Per variant: ' + ', '.join(f'{k} {v}' for k, v in sorted(counts.items())))
print(f'{n - failed} of {n} installations succeeded.')
sys.exit(1 if failed else 0)
EOF
