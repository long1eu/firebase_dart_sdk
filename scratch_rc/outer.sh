#!/bin/bash
# Root: enters a network namespace with only loopback, the three Google hosts mapped to it, and the
# throwaway CA trusted, all in this mount namespace only; then runs inner.sh as the runner user.
set -ex
WORK=$1; OUT=$2; RUSER=$3
ip link set lo up
sysctl -w net.ipv4.ip_unprivileged_port_start=443
mount --make-rprivate /
cp /etc/hosts "$WORK/hosts"
for h in firebaseinstallations firebaseremoteconfig firebaseremoteconfigrealtime; do echo "127.0.0.1 $h.googleapis.com" >> "$WORK/hosts"; done
mount --bind "$WORK/hosts" /etc/hosts
cp -aL /etc/ssl/certs "$WORK/certs" || true
cp "$WORK/ca.pem" "$WORK/certs/$(openssl x509 -hash -noout -in "$WORK/ca.pem").0"
cat "$WORK/ca.pem" >> "$WORK/certs/ca-certificates.crt"
mount --bind "$WORK/certs" /etc/ssl/certs
{ echo "routes outside loopback:"; ip route; ip -br addr
  if timeout 5 bash -c 'exec 3<>/dev/tcp/1.1.1.1/443' 2>&1; then echo "NETWORK REACHABLE (bad)"; exit 1; else echo "outside network unreachable (good)"; fi; } | tee "$OUT/isolation.txt"
chown -R "$RUSER" "$WORK" "$OUT"
exec setpriv --reuid "$RUSER" --regid "$(id -g "$RUSER")" --init-groups --inh-caps=-all env HOME="/home/$RUSER" bash "$(dirname "$0")/inner.sh" "$WORK" "$OUT"
