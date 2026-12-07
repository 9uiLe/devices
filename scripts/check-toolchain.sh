#!/bin/sh
set -eu

expected_xcode=${DEVICES_XCODE_BUILD:?Run this script from the Nix shell.}
expected_ios=${DEVICES_IOS_RUNTIME_BUILD:?Run this script from the Nix shell.}
actual_xcode=$(/usr/bin/xcodebuild -version | awk '/^Build version / { print $3 }')
if [ "$actual_xcode" != "$expected_xcode" ]; then
    printf 'Expected Xcode build %s, selected %s. Set DEVELOPER_DIR to the matching Xcode.\n' "$expected_xcode" "$actual_xcode" >&2
    exit 1
fi

case "${1:-}" in
    --xcode) ;;
    "")
        /usr/bin/xcodebuild -version
        "${DEVICES_CARGO:?}" --version
        "${DEVICES_RUSTC:?}" --version
        python3 --version
        "${DEVICES_AXE:?}" --version
        ;;
    --ios)
        /usr/bin/xcrun simctl list runtimes available | awk -v build="$expected_ios" '
            $1 == "iOS" && index($0, build) { print; matched = 1 }
            END { exit !matched }
        ' || {
            printf 'Install the Apple iOS Simulator runtime with build %s.\n' "$expected_ios" >&2
            exit 1
        }
        ;;
    --android)
        "${ANDROID_HOME:?Use nix develop .#android.}/platform-tools/adb" version
        "$ANDROID_HOME/emulator/emulator" -version
        test -f "$ANDROID_HOME/system-images/android-32/google_apis/arm64-v8a/system.img"
        ;;
    *)
        printf 'Usage: %s [--xcode|--ios|--android]\n' "$0" >&2
        exit 2
        ;;
esac
