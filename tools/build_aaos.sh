#!/usr/bin/env bash
# Host-only Moonfin AAOS release build. No signing secret is stored in Git.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WS="$(cd "$ROOT/.." && pwd)"
SIGN_DIR="${SIGN_DIR:-$WS/_signing}"
FLUTTER="${FLUTTER:-$WS/.local-tools/flutter-sdk/flutter/bin/flutter}"
JDK="${JAVA_HOME:-/home/lance/.local/jdks/temurin-17}"
export JAVA_HOME="$JDK" ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-/home/lance/.local/android-sdk}"
export MOONFIN_AAOS=true
export PATH="$JAVA_HOME/bin:$PATH"
export GRADLE_OPTS="${GRADLE_OPTS:-} -Dorg.gradle.workers.max=1 -Dorg.gradle.parallel=false -Dorg.gradle.daemon=false -Dkotlin.compiler.execution.strategy=in-process '-Dorg.gradle.jvmargs=-Xmx${MOONFIN_GRADLE_HEAP:-3g} -XX:MaxMetaspaceSize=${MOONFIN_GRADLE_METASPACE:-1024m} -Dfile.encoding=UTF-8 -XX:+UseSerialGC -XX:ActiveProcessorCount=2'"
VERSION="${MOONFIN_VERSION:-3.2.0}"
CODE="${MOONFIN_VERSION_CODE:-30000170}"
UPLOAD=0
if [[ "${1:-}" == --upload ]]; then UPLOAD=1; shift; fi
[[ $# -eq 0 ]] || { echo 'usage: build_aaos.sh [--upload]' >&2; exit 2; }
[[ -x "$FLUTTER" ]] || { echo "Flutter not found: $FLUTTER" >&2; exit 2; }
[[ -f "$SIGN_DIR/upload-key.jks" && -f "$SIGN_DIR/keystore.pass" ]] || { echo 'Shared signing inputs missing' >&2; exit 2; }
exec 9>"$WS/.oal-gradle.lock"
flock -w 120 9 || { echo 'Host Gradle gate busy' >&2; exit 75; }
cd "$ROOT"
python3 tools/verify_aaos.py
if [[ -e android/app/release.keystore && "$(readlink -f android/app/release.keystore)" != "$(readlink -f "$SIGN_DIR/upload-key.jks")" ]]; then
    echo 'A different release keystore already exists; refusing to replace it' >&2; exit 2
fi
if [[ ! -e android/app/release.keystore ]]; then ln -s "$SIGN_DIR/upload-key.jks" android/app/release.keystore; fi
if [[ ! -e android/keystore.properties ]]; then
    (umask 077; { printf 'storeType=JKS\nstorePassword='; cat "$SIGN_DIR/keystore.pass"; printf '\nkeyAlias=upload\nkeyPassword='; cat "$SIGN_DIR/keystore.pass"; printf '\n'; } > android/keystore.properties)
fi
nice -n 10 ionice -c 2 -n 7 "$FLUTTER" build appbundle --release --flavor aaos --build-name "$VERSION" --build-number "$CODE"
AAB="$ROOT/build/app/outputs/bundle/aaosRelease/app-aaos-release.aab"
[[ -f "$AAB" ]] || { echo "Missing AAB: $AAB" >&2; exit 2; }
"$JAVA_HOME/bin/jarsigner" -verify "$AAB" | grep -qi 'jar verified'
python3 tools/verify_aaos_bundle.py "$AAB" "$VERSION" "$CODE"
if [[ $UPLOAD -eq 1 ]]; then
    "$HOME/.local/play-api-venv/bin/python" "$SIGN_DIR/upload-play.py" \
      --aab "$AAB" --package com.blazelink.moonfin.aaos --track automotive:internal \
      --version-name "$VERSION" --status completed --notes 'Initial Moonfin AAOS internal release.' \
      --sa "$SIGN_DIR/play-service-account.json"
fi
