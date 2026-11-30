#!/bin/bash
# The slow-body checks on a Linux CI runner. Usage, from the repository root: run_linux_ci.sh <this directory> <output directory>
# Needs dart, passwordless sudo, unshare and setpriv (util-linux) and ip (iproute2). Root only makes a network namespace and
# brings its loopback up; setpriv then drops to the caller's uid and gid, with no groups, no capabilities and no_new_privs,
# before any server or client starts, under env -i. inner.sh proves the isolation from inside and refuses to run without it
# (exit 90). The results are not asserted; the output is the result. Do not weaken the checks to make it run.
set -euo pipefail
HERE=$(cd "$1" && pwd); mkdir -p "$2"; OUT=$(cd "$2" && pwd); BIN=$(mktemp -d); ROOT=$PWD
for d in apple_relay apple_relay_firebase error_reporting_relay analytics_relay; do
  (cd "$ROOT/examples/$d" && dart pub get >/dev/null && dart compile exe "$(ls bin/*.dart | head -1)" -o "$BIN/$d" >/dev/null); done
dart compile exe "$HERE/client.dart" -o "$BIN/client" >/dev/null
HOST_NS=$(readlink /proc/self/ns/net)
# The control: the same connection must work OUTSIDE the namespace, or "unreachable" inside would prove nothing.
if ! timeout 10 bash -c 'exec 3<>/dev/tcp/1.1.1.1/443' 2>/dev/null; then echo "CONTROL FAILED: 1.1.1.1:443 is unreachable from the runner itself"; exit 91; fi
cat > "$BIN/inner.sh" <<'INNER'
die() { echo "ISOLATION FAILED: $*" | tee -a "${f:-/dev/null}" >&2; exit 90; }
host_ns=$1 fd=$2 bin=$3 b=$4 p=$5 w=$6 m=$7 g=$8 log=$9 f=${10} n=${11}; shift 11; e=("${@:1:$n}"); shift "$n"
[ "$(readlink /proc/self/ns/net)" != "$host_ns" ] || die "the same network namespace as the runner"
[ "$(id -u)" != 0 ] || die "running as root"
grep -q '^CapEff:[[:space:]]*0*$' /proc/self/status || die "capabilities are left"
grep -q '^NoNewPrivs:[[:space:]]*1$' /proc/self/status || die "no_new_privs is not set"
links=$(ip -o link show) || die "ip failed"
[ "$(printf '%s\n' "$links" | wc -l)" -eq 1 ] && printf '%s\n' "$links" | grep -q '^1: lo: .*[<,]UP[,>]' || die "links: $links"
r4=$(ip -4 route show default) && r6=$(ip -6 route show default) || die "ip route failed"; [ -z "$r4$r6" ] || die "a default route: $r4$r6"
for a in 1.1.1.1 8.8.8.8 2606:4700:4700::1111; do timeout 5 bash -c "exec 3<>/dev/tcp/$a/443" 2>/dev/null && die "$a is reachable"; done
echo "isolation: verified (ns $(readlink /proc/self/ns/net), uid $(id -u), groups $(id -G))" >> "$f"
(ulimit -n "$fd" || exit 92; exec env -i PORT="$p" "${e[@]}" "$bin/$b") > "$log" 2>&1 & s=$!
sleep 3; "$bin/client" "$p" "$w" "$m" "$g" "$@" >> "$f" 2>&1; rc=$?
if kill -0 $s 2>/dev/null; then echo "server process: alive" >> "$f"; kill $s; else echo "server process: ENDED" >> "$f"; fi
exit $rc
INNER
launch() { # inner.sh and its arguments
  sudo -n unshare --net -- /bin/bash -c 'ip link set lo up && u=$1 g=$2 && shift 2 && exec setpriv --reuid "$u" --regid "$g" --clear-groups --inh-caps=-all --bounding-set=-all --no-new-privs -- env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin /bin/bash "$@"' _ "$(id -u)" "$(id -g)" "$@"
}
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
  launch "$BIN/inner.sh" "$HOST_NS" "$fd" "$BIN" "$b" "$p" "$w" "$m" "$GET" "$OUT/$n.server.log" "$f" $# "$@" "${c[@]}"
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
n=$(ls "$OUT"/*.txt | wc -l); echo "result files: $n (10 expected)"; [ "$n" -eq 10 ] || rc=1; for f in "$OUT"/*.txt; do { grep -q "^server process:" "$f" && grep -q "^isolation: verified" "$f" && grep -q "^good request before: answer=HTTP" "$f"; } || { echo "INCOMPLETE: $f"; rc=1; }; done; exit $rc
