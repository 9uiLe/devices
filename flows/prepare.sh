#!/bin/bash
# Run the caller's build/install command while the session's XCTest runner starts.
set -euo pipefail
: "${DEVICES_SESSION_ID:?Run through devices session e2e}"
: "${DEVICES_E2E_SYNC:?Run through devices session e2e}"
if (( $# == 0 )); then
    echo "Usage: prepare.sh <command> [arguments ...]" >&2
    exit 2
fi
if [[ -z "${DEVICES_IOS_ID:-}" ]]; then
    exec "$@"
fi

# @e2e-dev/mobile appends the worker slot to the session in e2e.config.ts.
udid=${DEVICES_IOS_ID#simulator:}
"$(dirname "$0")/node_modules/.bin/agent-device" prepare ios-runner --platform ios \
    --udid "${udid:?Missing simulator ID}" --session "devices-${DEVICES_SESSION_ID}-ios-0" &
runner=$!
status=0
"$@" || status=$?
wait "$runner" || status=$?
exit "$status"
