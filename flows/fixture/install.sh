#!/bin/bash
set -euo pipefail
: "${DEVICES_SESSION_ID:?Run through devices session exec or e2e}"
source_dir=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

install_ios() {
    cd "$work"
    mkdir Flow.app
    cp "$source_dir/Info.plist" Flow.app/
    xcrun --sdk iphonesimulator clang -fobjc-arc -target "$(uname -m)-apple-ios17.0-simulator" \
        -framework UIKit -framework Foundation "$source_dir/Flow.m" -o Flow.app/Flow
    codesign -s - --force Flow.app
    local udid=${DEVICES_IOS_ID#simulator:} installed
    if installed=$(xcrun simctl get_app_container "$udid" local.devices.flowlab app 2>/dev/null) &&
        [[ -d "$installed" ]] && diff -qr Flow.app "$installed" >/dev/null; then
        echo "Using identical iOS fixture on $udid"
        return
    fi
    xcrun simctl install "$udid" Flow.app
}

install_android() {
    cd "$work"
    : "${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK directory}"
    export PATH="$ANDROID_HOME/build-tools/${BUILD_TOOLS_VERSION:-37.0.0}:$ANDROID_HOME/platform-tools:$PATH"
    jar="$ANDROID_HOME/platforms/android-${ANDROID_API:-32}/android.jar"
    mkdir classes
    aapt2 compile --dir "$source_dir/res" -o resources.zip
    aapt2 link -I "$jar" -o test.apk --manifest "$source_dir/AndroidManifest.xml" --java . resources.zip
    javac -source 8 -target 8 -classpath "$jar" -d classes "$source_dir/Main.java" local/devices/flowlab/R.java
    d8 --min-api 26 --lib "$jar" classes/local/devices/flowlab/*.class
    zip -q test.apk classes.dex
    keys="$source_dir/../../.build/flow-keys"
    mkdir -p "$keys"
    if [[ ! -f "$keys/debug.jks" ]]; then
        keytool -genkeypair -keystore "$keys/debug.jks" -alias flow -keyalg RSA -validity 3650 \
            -storepass android -keypass android -dname "CN=Devices local fixture"
    fi
    apksigner sign --ks "$keys/debug.jks" --ks-pass pass:android test.apk
    adb -s "${DEVICES_ANDROID_ID#android:}" install -r --no-incremental test.apk
}

if [[ -z "${DEVICES_IOS_ID:-}" && -z "${DEVICES_ANDROID_ID:-}" ]]; then
    echo "No device assigned to this session" >&2
    exit 1
fi
jobs=()
if [[ -n "${DEVICES_IOS_ID:-}" ]]; then
    install_ios &
    jobs+=("$!")
fi
if [[ -n "${DEVICES_ANDROID_ID:-}" ]]; then
    install_android &
    jobs+=("$!")
fi

status=0
for pid in "${jobs[@]}"; do
    wait "$pid" || status=$?
done
exit "$status"
