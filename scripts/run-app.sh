#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
exec /usr/bin/open \
    --env "DEVICES_AXE=${DEVICES_AXE:?Enter the Devices Nix shell first.}" \
    --env "DEVICES_ADB=${DEVICES_ADB:-}" \
    --env "DEVELOPER_DIR=${DEVELOPER_DIR:-}" \
    --env "ANDROID_HOME=${ANDROID_HOME:-}" \
    --env "ANDROID_SDK_ROOT=${ANDROID_SDK_ROOT:-}" \
    --env "DEVICES_SESSION_HOME=${DEVICES_SESSION_HOME:-}" \
    .build/Devices.app
