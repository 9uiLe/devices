#!/bin/sh
set -eu
umask 077

cd "$(dirname "$0")/.."
if [ "$#" -ne 2 ] || [ "$1" = "$2" ]; then
    printf '%s\n' 'Usage: prove-android-app-e2e.sh ANDROID_ID_1 ANDROID_ID_2' >&2
    exit 2
fi
for id do
    if ! printf '%s\n' "$id" | grep -Eq '^android:emulator-[0-9]{4,5}$'; then
        printf "Expected an Android device ID from 'devices list', got '%s'.\n" "$id" >&2
        exit 2
    fi
    serial=${id#android:}
    if [ "$("${DEVICES_ADB:?Run through scripts/dev.sh --e2e.}" -s "$serial" shell getprop sys.boot_completed)" != 1 ]; then
        printf '%s\n' 'Both test emulators must be booted.' >&2
        exit 2
    fi
done

mkdir -p .build
proof=$(mktemp -d "$PWD/.build/android-app-e2e.XXXXXXXX")
printf 'Proof artifacts: %s\n' "$proof"
fixture="$PWD/e2e/fixtures/android"
sdk="${ANDROID_HOME:?Use the Nix e2e shell.}"
build_tools="$sdk/build-tools/37.0.0"
android_jar="$sdk/platforms/android-32/android.jar"
keytool -genkeypair -keystore "$proof/debug.p12" -storepass android -keypass android \
    -alias proof -dname 'CN=Devices E2E' -keyalg RSA -keysize 2048 -validity 30 >/dev/null

build_apk() (
    variant=$1
    steps=$2
    output="$proof/$variant"
    mkdir -p "$output/classes" "$output/dex"
    node -e 'console.log(new Date().toISOString())' > "$output/build-started.txt"
    printf 'package local.devices.e2e.fixture; final class BuildVariant { static final String NAME = "%s"; }\n' \
        "$variant" > "$output/BuildVariant.java"
    javac --release 8 -classpath "$android_jar" -d "$output/classes" \
        "$fixture/MainActivity.java" "$output/BuildVariant.java"
    jar cf "$output/classes.jar" -C "$output/classes" .
    "$build_tools/d8" --min-api 23 --lib "$android_jar" --output "$output/dex" "$output/classes.jar"
    "$build_tools/aapt2" link -I "$android_jar" --manifest "$fixture/AndroidManifest.xml" -o "$output/unsigned.apk"
    python3 - "$output" <<'PY'
from pathlib import Path
from sys import argv
from zipfile import ZipFile

output = Path(argv[1])
with ZipFile(output / "unsigned.apk", "a") as apk:
    apk.write(output / "dex" / "classes.dex", "classes.dex")
PY
    "$build_tools/zipalign" -f 4 "$output/unsigned.apk" "$output/aligned.apk"
    "$build_tools/apksigner" sign --ks "$proof/debug.p12" --ks-pass pass:android \
        --out "$output/app.apk" "$output/aligned.apk"
    "$build_tools/apksigner" verify "$output/app.apk"
    node -e 'console.log(new Date().toISOString())' > "$output/build-finished.txt"
    node -e '
        const [variant, count] = process.argv.slice(1);
        const steps = Array.from({ length: Number(count) }, (_, index) => ({
            tap: "Advance", expect: `Build ${variant} count ${index + 1}`,
        }));
        console.log(JSON.stringify({ initial: `Build ${variant} ready`, steps }, null, 2));
    ' -- "$variant" "$steps" > "$output/scenario.json"
)

run_suite() {
    ./scripts/test-e2e.sh --android-app "$2" "$proof/$1/app.apk" \
        local.devices.e2e.fixture "$proof/$1/scenario.json" > "$proof/$1/e2e.log" 2>&1
}

artifact_dir() {
    [ -f "$proof/$1/e2e.log" ] || return 0
    sed -n 's/^\[android\] E2E artifacts: //p' "$proof/$1/e2e.log"
}

build_apk A 8
run_suite A "$1" &
first_pid=$!

first_artifacts=
for unused in $(seq 1 90); do
    first_artifacts=$(artifact_dir A)
    if [ -n "$first_artifacts" ] && [ -s "$first_artifacts/install.json" ]; then break; fi
    if ! kill -0 "$first_pid" 2>/dev/null; then break; fi
    sleep 1
done
if [ -z "$first_artifacts" ] || [ ! -s "$first_artifacts/install.json" ]; then
    wait "$first_pid" || true
    cat "$proof/A/e2e.log"
    exit 1
fi

# Leave the first suite to finish if the second build fails.
(build_apk B 3) &
build_pid=$!
if ! wait "$build_pid"; then
    wait "$first_pid" || true
    cat "$proof/A/e2e.log"
    exit 1
fi
run_suite B "$2" &
second_pid=$!
first_exit=0
second_exit=0
wait "$first_pid" || first_exit=$?
wait "$second_pid" || second_exit=$?
cat "$proof/A/e2e.log" "$proof/B/e2e.log"
if [ "$first_exit" -ne 0 ] || [ "$second_exit" -ne 0 ]; then exit 1; fi

node --input-type=module - "$proof" "$first_artifacts" "$(artifact_dir B)" <<'JS'
import { readFileSync, writeFileSync } from 'node:fs';

const [proof, first, second] = process.argv.slice(2);
const read = path => readFileSync(path, 'utf8');
const record = (variant, directory) => {
  const install = JSON.parse(read(`${directory}/install.json`));
  const { run } = JSON.parse(read(`${directory}/report.json`));
  return { variant, ...install, status: run.status,
    buildStartedAt: read(`${proof}/${variant}/build-started.txt`).trim(),
    buildFinishedAt: read(`${proof}/${variant}/build-finished.txt`).trim(),
    e2eStartedAt: run.startedAt, e2eFinishedAt: run.finishedAt, artifacts: directory };
};
const a = record('A', first);
const b = record('B', second);
const overlapMs = Math.min(Date.parse(a.e2eFinishedAt), Date.parse(b.e2eFinishedAt))
  - Math.max(Date.parse(a.e2eStartedAt), Date.parse(b.e2eStartedAt));
const postInstallOverlapMs = Math.min(Date.parse(a.e2eFinishedAt), Date.parse(b.e2eFinishedAt))
  - Math.max(Date.parse(a.finishedAt), Date.parse(b.finishedAt));
const staggered = Date.parse(a.finishedAt) < Date.parse(b.buildStartedAt);
const summary = { overlapMs, postInstallOverlapMs, staggered, runs: [a, b] };
writeFileSync(`${proof}/summary.json`, JSON.stringify(summary, null, 2) + '\n');
console.log(JSON.stringify(summary, null, 2));
if (a.status !== 'passed' || b.status !== 'passed' || a.device === b.device || a.sha256 === b.sha256
  || !staggered || !(postInstallOverlapMs > 0)) process.exitCode = 1;
JS
