#!/bin/sh
set -eu
umask 077

if [ -z "${DEVICES_E2E_DEPENDENCIES:-}" ]; then
    printf '%s\n' 'Run this script through ./scripts/dev.sh --e2e.' >&2
    exit 2
fi

mode=parallel
interface=cli
usage() {
    printf '%s\n' \
        'Usage: test-e2e.sh [--desktop] IOS_ID_1 IOS_ID_2 ANDROID_ID_1 ANDROID_ID_2' \
        '       test-e2e.sh --four-device IOS_ID_1 IOS_ID_2 ANDROID_ID_1 ANDROID_ID_2' \
        '       test-e2e.sh [--desktop] --paired IOS_ID ANDROID_ID [IOS_ID ANDROID_ID ...]' \
        '       test-e2e.sh --desktop-app ios IOS_ID | android ANDROID_ID' \
        '       test-e2e.sh --desktop-app paired IOS_ID ANDROID_ID | all IOS_ID ANDROID_ID | diagnostics' \
        '       test-e2e.sh --android-app ANDROID_ID APK PACKAGE SCENARIO' \
        '       test-e2e.sh [--desktop] --doctor | --list' \
        "Use IDs from 'devices list': simulator:<UUID> for iOS and android:emulator-<port> for Android." >&2
    exit 2
}

set_mode() {
    [ "$mode" = parallel ] || usage
    mode=$1
}

require_platform() {
    case "$2" in
        "$1":*) ;;
        *) printf "Expected a '%s:' device ID from 'devices list', got '%s'.\n" "$1" "$2" >&2; exit 2 ;;
    esac
}

app_apk=
app_package=
app_scenario=
desktop_coverage=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --four-device) set_mode mixed ;;
        --paired) set_mode paired ;;
        --desktop) interface=desktop ;;
        *) break ;;
    esac
    shift
done

if [ "$mode" = mixed ] && [ "$interface" = desktop ]; then
    printf '%s\n' 'Use --desktop --paired to test sessions. --four-device tests CLI batch operations only.' >&2
    exit 2
fi

case "${1:-}" in
    --desktop-app)
        [ "$mode" = parallel ] && [ "$interface" = cli ] || usage
        operation=desktop-app
        interface=desktop
        desktop_coverage=${2:-}
        [ "$#" -ge 2 ] || usage
        shift 2
        case "$desktop_coverage" in
            ios)
                [ "$#" -eq 1 ] || usage
                require_platform simulator "$1"
                ;;
            android)
                [ "$#" -eq 1 ] || usage
                require_platform android "$1"
                ;;
            paired|all)
                [ "$#" -eq 2 ] || usage
                require_platform simulator "$1"
                require_platform android "$2"
                ;;
            diagnostics)
                [ "$#" -eq 0 ] || usage
                ;;
            *) usage ;;
        esac
        ;;
    --android-app)
        [ "$mode" = parallel ] && [ "$interface" = cli ] && [ "$#" -eq 5 ] || usage
        require_platform android "$2"
        [ -f "$3" ] && [ -f "$5" ] || usage
        operation=android-app
        interface=android-app
        app_apk=$(realpath -- "$3")
        app_package=$4
        app_scenario=$(realpath -- "$5")
        set -- "$2"
        ;;
    --doctor|--list)
        [ "$#" -eq 1 ]
        operation=$1
        set --
        ;;
    *)
        operation=run
        if [ "$mode" = paired ]; then
            [ "$#" -ge 2 ] && [ "$(($# % 2))" -eq 0 ] || usage
            platform=simulator
            for id do
                require_platform "$platform" "$id"
                case "$platform" in
                    simulator) platform=android ;;
                    android) platform=simulator ;;
                esac
            done
        else
            [ "$#" -eq 4 ] || usage
            require_platform simulator "$1"
            require_platform simulator "$2"
            require_platform android "$3"
            require_platform android "$4"
        fi
        ;;
esac
seen=' '
for id in "$@"; do
    case "$id" in
        *[!A-Za-z0-9:-]*) printf "Invalid device ID. Use an ID from 'devices list'.\n" >&2; exit 2 ;;
    esac
    if ! printf '%s\n' "$id" | grep -Eq '^(simulator:[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}|android:emulator-[0-9]{4,5})$'; then
        printf "Invalid device ID '%s'. Use an ID from 'devices list'.\n" "$id" >&2
        exit 2
    fi
    case "$seen" in
        *" $id "*) printf 'Test device assigned more than once: %s\n' "$id" >&2; exit 2 ;;
    esac
    seen="$seen$id "
done

cd "$(dirname "$0")/.."
if [ "$interface" = android-app ] || [ "$desktop_coverage" = android ] || [ "$desktop_coverage" = diagnostics ]; then
    ./scripts/check-toolchain.sh --xcode
else
    ./scripts/check-toolchain.sh --ios
fi
mkdir -p .build
run_dir=$(mktemp -d "$PWD/.build/e2e-run.XXXXXXXX")
bundle_prefix="local.devices.workspace.e2e.${run_dir##*.}"
fixture_identifier="local.devices.e2e.interaction.run$(printf '%s' "${run_dir##*.}" | tr '[:upper:]' '[:lower:]')"
node=$(command -v node)
python=$(command -v python3)
developer_dir=${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}
jobs=
cleanup() {
    for job in $jobs; do
        kill -TERM "${job#*:}" 2>/dev/null || true
    done
    for job in $jobs; do
        wait "${job#*:}" 2>/dev/null || true
    done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$interface" = desktop ]; then
    ./scripts/build-app.sh "$run_dir/Devices.app"
else
    ./scripts/build-core.sh
fi
/usr/bin/xcrun swift build -c release --product devices
binary_dir=$(/usr/bin/xcrun swift build -c release --show-bin-path)
cp "$binary_dir/devices" "$run_dir/devices"

case "$operation" in
    run|desktop-app|android-app) "$python" scripts/test-cli-contract.py "$run_dir/devices" ;;
esac

if [ "$#" -gt 0 ]; then
    "$run_dir/devices" list --json | "$python" -c '
import json
import sys

inventory = json.load(sys.stdin)
available = {device["id"] for device in inventory["devices"]}
missing = set(sys.argv[1:]) - available
if missing:
    sys.exit("E2E fixtures must be managed by Devices. Missing from devices list: " + ", ".join(sorted(missing)))
' "$@"
fi

case "$desktop_coverage" in
    ios|android|paired|all)
        /usr/bin/xcrun swiftc -parse-as-library e2e/DesktopProbe.swift -o "$run_dir/desktop-probe"
        if [ "$desktop_coverage" = ios ] || [ "$desktop_coverage" = android ]; then
            /bin/sh e2e/build-desktop-fixtures.sh "$run_dir/interaction" "$fixture_identifier" "$desktop_coverage"
        else
            /bin/sh e2e/build-desktop-fixtures.sh "$run_dir/interaction" "$fixture_identifier" ios android
        fi
        ;;
esac

prepare_suite() (
    suite=$1
    shift
    directory="$run_dir/$suite"
    mkdir -p "$directory"
    if [ "$interface" = desktop ]; then
        cp -R "$run_dir/Devices.app" "$directory/Devices.app"
        plist="$directory/Devices.app/Contents/Info.plist"
        /usr/bin/plutil -replace CFBundleIdentifier -string "$bundle_prefix.$suite" "$plist"
        adb_path=$DEVICES_ADB
        if [ "$desktop_coverage" = diagnostics ]; then adb_path="$directory/missing-adb"; fi
        /usr/bin/plutil -insert DevicesADBPath -string "$adb_path" "$plist"
        /usr/bin/plutil -insert DevicesAXePath -string "$DEVICES_AXE" "$plist"
        /usr/bin/plutil -insert DevicesSessionHome -string "$directory/sessions" "$plist"
        /usr/bin/plutil -insert DevicesFixtureIDs -array "$plist"
        for id in "$@"; do
            /usr/bin/plutil -insert DevicesFixtureIDs.0 -string "$id" "$plist"
        done
        if [ -z "$desktop_coverage" ] && [ "$suite" != mixed ] && [ "$suite" != pair ]; then
            /usr/bin/plutil -insert DevicesE2EBackground -bool true "$plist"
        fi
        /usr/bin/codesign --force --sign - "$directory/Devices.app"
        /usr/bin/codesign --verify --strict "$directory/Devices.app"
    fi
    printf '%s' "$*" > "$directory/fixtures"
    cp e2e/e2e.config.ts e2e/group.e2e.ts e2e/cli.e2e.ts e2e/android-app.e2e.ts e2e/android-artifacts.ts \
        e2e/device-fixtures.ts e2e/desktop-app.e2e.ts e2e/desktop-interaction.ts e2e/package.json "$directory/"
    ln -s "$DEVICES_E2E_DEPENDENCIES" "$directory/node_modules"
)

e2e() {
    suite=$1
    shift
    cd "$run_dir/$suite"
    printf '[%s] E2E artifacts: %s\n' "$suite" "$PWD/artifacts"
    exec env -i HOME="$HOME" USER="$(/usr/bin/id -un)" TMPDIR="${TMPDIR:-/tmp}" \
        PATH="${node%/*}:/usr/bin:/bin:/usr/sbin:/sbin" \
        XDG_CONFIG_HOME="$PWD/config" \
        E2E_TELEMETRY_DISABLED=1 DEVICES_E2E_SUITE="$suite" DEVICES_E2E_FIXTURES="$(cat fixtures)" \
        DEVICES_E2E_MODE="$interface" DEVICES_E2E_CLI="$run_dir/devices" \
        DEVICES_DESKTOP_COVERAGE="$desktop_coverage" DEVICES_E2E_BUNDLE="$bundle_prefix.$suite" \
        DEVICES_E2E_INTERACTION="$run_dir/interaction" DEVICES_E2E_INTERACTION_ID="$fixture_identifier" \
        DEVICES_E2E_DESKTOP_PROBE="$run_dir/desktop-probe" \
        DEVICES_SESSION_HOME="$PWD/sessions" \
        DEVICES_E2E_APK="$app_apk" DEVICES_E2E_PACKAGE="$app_package" \
        DEVICES_E2E_SCENARIO="$app_scenario" DEVICES_E2E_PYTHON="$python" \
        DEVICES_E2E_SCREENSHOT="${DEVICES_E2E_SCREENSHOT:-0}" \
        DEVICES_E2E_RECORDING_RECONNECT="${DEVICES_E2E_RECORDING_RECONNECT:-0}" \
        DEVICES_ADB="$DEVICES_ADB" DEVICES_AXE="$DEVICES_AXE" \
        DEVELOPER_DIR="$developer_dir" \
        ./node_modules/.bin/e2e "$@"
}

start_suite() {
    suite=$1
    shift
    prepare_suite "$suite" "$@"
    e2e "$suite" run &
    jobs="$jobs$suite:$! "
}

wait_for_suites() {
    result=0
    for job in $jobs; do
        status=0
        wait "${job#*:}" || status=$?
        jobs=${jobs#"$job "}
        printf '[%s] E2E exit code: %s\n' "${job%:*}" "$status"
        if [ "$result" -eq 0 ]; then result=$status; fi
    done
    return "$result"
}

case "$operation" in
    desktop-app)
        if [ "$desktop_coverage" = all ]; then
            prepare_suite ios "$1"
            prepare_suite android "$2"
            prepare_suite paired "$1" "$2"
            result=0
            for suite in ios android paired; do
                (e2e "$suite" run --headed) || result=$?
            done
            exit "$result"
        fi
        prepare_suite "$desktop_coverage" "$@"
        (e2e "$desktop_coverage" run --headed)
        ;;
    android-app)
        prepare_suite android "$@"
        (e2e android run)
        ;;
    --doctor|--list)
        prepare_suite mixed
        (e2e mixed "${operation#--}")
        ;;
    run)
        if [ "$mode" = mixed ] || { [ "$mode" = paired ] && [ "$#" -eq 2 ]; }; then
            suite=mixed
            if [ "$mode" = paired ]; then suite=pair; fi
            prepare_suite "$suite" "$@"
            if [ "$interface" = desktop ]; then
                (e2e "$suite" run --headed)
            else
                (e2e "$suite" run)
            fi
        elif [ "$mode" = paired ]; then
            pair_index=1
            while [ "$#" -gt 0 ]; do
                start_suite "pair-$pair_index" "$1" "$2"
                shift 2
                pair_index=$((pair_index + 1))
            done
            wait_for_suites
        elif [ "$interface" = desktop ]; then
            start_suite pair-1 "$1" "$3"
            start_suite pair-2 "$2" "$4"
            wait_for_suites
        else
            start_suite ios "$1" "$2"
            start_suite android "$3" "$4"
            wait_for_suites
        fi
        ;;
esac
