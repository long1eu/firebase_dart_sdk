#!/bin/bash
# Throwaway CA and server certificate, made in the job and dropped with it.
set -e; cd "$1"
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 2 -subj "/CN=scratch throwaway CA" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout srv.key -out srv.csr -subj "/CN=fake" 2>/dev/null
printf 'subjectAltName=DNS:firebaseinstallations.googleapis.com,DNS:firebaseremoteconfig.googleapis.com,DNS:firebaseremoteconfigrealtime.googleapis.com\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' > ext
openssl x509 -req -in srv.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 2 -extfile ext -out srv.pem 2>/dev/null
