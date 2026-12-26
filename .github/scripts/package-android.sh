#!/usr/bin/env bash
set -euo pipefail

signer="$ANDROID_HOME/build-tools/36.0.0/apksigner"
suffix=-test
if [[ -n "${ANDROID_KEYSTORE_BASE64:-}${ANDROID_KEY_ALIAS:-}${ANDROID_STORE_PASSWORD:-}${ANDROID_KEY_PASSWORD:-}" ]]; then
  : "${ANDROID_KEYSTORE_BASE64:?}" "${ANDROID_KEY_ALIAS:?}" "${ANDROID_STORE_PASSWORD:?}" "${ANDROID_KEY_PASSWORD:?}"
  key=$(mktemp "$RUNNER_TEMP/musicbox.XXXXXXXX")
  trap 'rm -f "$key"' EXIT
  printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 --decode > "$key"
  unset ANDROID_KEYSTORE_BASE64
  suffix=
else
  echo '::warning::No Android signing credentials. These APKs use an ephemeral debug key.'
fi

for abi in arm64-v8a armeabi-v7a x86_64; do
  input="app/build/app/outputs/flutter-apk/app-$abi-release.apk"
  output="dist/MusicBox-android-$abi$suffix.apk"
  if [[ -z "$suffix" ]]; then
    "$signer" sign --ks "$key" --ks-key-alias "$ANDROID_KEY_ALIAS" \
      --ks-pass env:ANDROID_STORE_PASSWORD --key-pass env:ANDROID_KEY_PASSWORD \
      --v4-signing-enabled false --out "$output" "$input"
  else
    cp "$input" "$output"
  fi
  "$signer" verify --verbose "$output"
done
