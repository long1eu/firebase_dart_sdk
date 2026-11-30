#!/bin/bash
# The slow-body checks on a Linux CI runner. Usage, from the repository root: run_linux_ci.sh <this directory> <output directory>
# Needs dart and unshare (util-linux). Each server and its client run in a network namespace with loopback only, and the
# environment is scrubbed: nothing can reach Google or Apple. Nothing is asserted; the output is the result.
set -euo pipefail
HERE=$(cd "$1" && pwd); mkdir -p "$2"; OUT=$(cd "$2" && pwd); BIN=$(mktemp -d); ROOT=$PWD
for d in apple_relay apple_relay_firebase error_reporting_relay analytics_relay; do
  (cd "$ROOT/examples/$d" && dart pub get >/dev/null && dart compile exe "$(ls bin/*.dart | head -1)" -o "$BIN/$d" >/dev/null); done
dart compile exe "$HERE/client.dart" -o "$BIN/client" >/dev/null
H='Host: x\r\n'; CL='Content-Length: 8000\r\n\r\n'; GET='GET /nope HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n'
one() { # name binary port watch many fdlimit path type env...
  local n=$1 b=$2 p=$3 w=$4 m=$5 fd=$6 path=$7 ct=$8; shift 8; local f="$OUT/$n.txt" c=()
  if [ "$m" -gt 0 ]; then c=("MANY|POST /nope HTTP/1.1\\r\\n$H$CL"); else
    c=("nothing sent|" "stalled header|POST /$path HTTP/1.1\\r\\n${H}X-A: b" "drip header|POST /$path HTTP/1.1\\r\\n${H}X-A: b"
       "404 stalled body|POST /nope HTTP/1.1\\r\\n$H$CL" "404 drip body|POST /nope HTTP/1.1\\r\\n$H$CL" "405 stalled body|PUT /$path HTTP/1.1\\r\\n$H$CL"
       "415 stalled body|POST /$path HTTP/1.1\\r\\n${H}Content-Type: image/png\\r\\n$CL"
       "413 declared, stalled|POST /$path HTTP/1.1\\r\\n${H}Content-Type: $ct\\r\\nContent-Length: 9000000\\r\\n\\r\\n"
       "accepted, stalled body|POST /$path HTTP/1.1\\r\\n${H}Content-Type: $ct\\r\\n$CL" "accepted, drip body|POST /$path HTTP/1.1\\r\\n${H}Content-Type: $ct\\r\\n$CL"
       "accepted, stalled chunked|POST /$path HTTP/1.1\\r\\n${H}Content-Type: $ct\\r\\nTransfer-Encoding: chunked\\r\\n\\r\\n5\\r\\nabc"
       "keep-alive, idle after answer|GET /nope HTTP/1.1\\r\\n$H\\r\\n" "bad request line, stalled body|POST http://[:: HTTP/1.1\\r\\n$H$CL")
    if [ "$b" = apple_relay_firebase ]; then c+=("runtime /__/health, stalled|POST /__/health HTTP/1.1\\r\\n$H$CL" "runtime /__/quitquitquit, stalled|POST /__/quitquitquit HTTP/1.1\\r\\n$H$CL"); fi
  fi
  { echo "# $n"; date -u; dart --version 2>&1; uname -srm; sha256sum "$BIN/$b"; git rev-parse HEAD; echo "ulimit -n $fd; env -i PORT=$p $*; watch=$w many=$m"; printf 'case: %s\n' "${c[@]}"; } > "$f"
  env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin unshare --user --map-root-user --net bash -c '
    ip link set lo up; fd=$1 bin=$2 b=$3 p=$4 w=$5 m=$6 g=$7 log=$8 f=$9; shift 9; n=$1; shift; e=("${@:1:$n}"); shift "$n"
    (ulimit -n "$fd"; exec env -i PORT="$p" "${e[@]}" "$bin/$b") > "$log" 2>&1 & s=$!
    sleep 3; "$bin/client" "$p" "$w" "$m" "$g" "$@" >> "$f" 2>&1
    if kill -0 $s 2>/dev/null; then echo "server process: alive" >> "$f"; kill $s; else echo "server process: ENDED" >> "$f"; fi
  ' _ "$fd" "$BIN" "$b" "$p" "$w" "$m" "$GET" "$OUT/$n.server.log" "$f" $# "$@" "${c[@]}"
}
P=(PROJECT_ID=demo-x PROJECT_NUMBER=123456789 HOST=127.0.0.1); FN=(APPLE_SERVICES_ID=com.example.web FUNCTION_TARGET=applerelay FUNCTION_SIGNATURE_TYPE=http K_SERVICE=applerelay GCLOUD_PROJECT=demo-x)
FORM=application/x-www-form-urlencoded; J=application/json
both() { local b=$1 p=$2 w=$3 path=$4 ct=$5 s=$6; shift 6; one "$b$s" "$b" "$p" "$w" 0 4096 "$path" "$ct" "$@"; one "$b$s+many" "$b" "$p" 1 500 256 "$path" "$ct" "$@"; }
pids=()
both apple_relay 18481 400 apple $FORM "" APPLE_SERVICES_ID=com.example.web & pids+=($!)
both apple_relay_firebase 18482 400 apple $FORM "" "${FN[@]}" & pids+=($!)
both error_reporting_relay 18483 100 errors $J "" "${P[@]}" SERVICES=notes REQUIRE_APP_CHECK=false & pids+=($!)
both error_reporting_relay 18484 100 errors $J +appcheck "${P[@]}" SERVICES=notes & pids+=($!)
both analytics_relay 18485 100 collect $J "" "${P[@]}" GA_MEASUREMENT_ID=G-TEST123456 GA_API_SECRET=dummy REQUIRE_APP_CHECK=false & pids+=($!)
rc=0; for p in "${pids[@]}"; do wait "$p" || rc=1; done
n=$(ls "$OUT"/*.txt | wc -l); echo "result files: $n (10 expected)"; for f in "$OUT"/*.txt; do grep -q "^server process:" "$f" || { echo "INCOMPLETE: $f"; rc=1; }; done; exit $rc
