#!/bin/sh
# The predeploy hook of firebase.json: a `firebase deploy` typed by hand is refused. The deploy script
# writes a nonce for one deploy, after it has closed the relay and checked what it builds.
if [ -z "$RELAY_DEPLOY_NONCE" ] || [ ! -f .deploy_nonce ] || [ "$(cat .deploy_nonce)" != "$RELAY_DEPLOY_NONCE" ]; then
  echo 'google_sign_in_relay: deploy it with its deploy script only (README.md)' >&2
  exit 1
fi
rm .deploy_nonce
