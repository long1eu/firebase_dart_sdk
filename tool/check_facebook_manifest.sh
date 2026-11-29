#!/usr/bin/env bash
# Fails unless the merged AndroidManifest.xml $1 of an app with secure_flow_flutter_facebook keeps
# the plugin's privacy defaults: no Facebook init provider (the SDK starts on the first sign-in), no
# advertising permissions, and auto-init, automatic App Events, advertiser-id collection and the
# SDK's metadata and product-improvement logging off. Used by the CI job
# "secure-flow-flutter-android".
set -euo pipefail
manifest="$1"
status=0
fail() {
  echo "::error::$1 ($manifest)"
  status=1
}
if grep -q 'com.facebook.internal.FacebookInitProvider' "$manifest"; then
  fail "The Facebook init provider is in the manifest: the SDK would start at launch."
fi
for permission in com.google.android.gms.permission.AD_ID \
  android.permission.ACCESS_ADSERVICES_ATTRIBUTION android.permission.ACCESS_ADSERVICES_AD_ID \
  android.permission.ACCESS_ADSERVICES_CUSTOM_AUDIENCE android.permission.ACCESS_ADSERVICES_TOPICS; do
  if grep -q "android:name=\"$permission\"" "$manifest"; then
    fail "The manifest asks for $permission."
  fi
done
for key in AutoInitEnabled AutoLogAppEventsEnabled AdvertiserIDCollectionEnabled \
  AutoLogMetaDataEnabled AutoLogProductImprovementEnabled; do
  # A meta-data element spans lines: read each one as a record, cut at the end of its tag, then
  # look for the name and the value inside that tag only.
  if ! awk -v RS='<meta-data' -v name="android:name=\"com.facebook.sdk.$key\"" '
    NR > 1 {
      tag = $0
      end = index(tag, ">")
      if (end) tag = substr(tag, 1, end)
      if (index(tag, name) && index(tag, "android:value=\"false\"")) found = 1
    }
    END { exit !found }' "$manifest"; then
    fail "com.facebook.sdk.$key is not false."
  fi
done
if [ "$status" -eq 0 ]; then
  echo "The merged manifest keeps the Facebook privacy defaults."
fi
exit "$status"
