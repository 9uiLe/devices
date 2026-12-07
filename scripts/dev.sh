#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
profile=default
case "${1:-}" in
    --android) profile=android; shift ;;
    --e2e) profile=e2e; shift ;;
esac

# Stage only the files used by the flake, even in a checkout without Git metadata.
input=$(/usr/bin/mktemp -d /private/tmp/devices-nix.XXXXXXXX)
trap '/bin/rm -rf "$input"' EXIT
/bin/mkdir -p "$input/Rust/DevicesCore"
/bin/cp flake.nix flake.lock "$input/"
/bin/cp Rust/DevicesCore/Cargo.lock "$input/Rust/DevicesCore/"
if [ "$profile" = e2e ]; then
    /bin/mkdir -p "$input/e2e"
    /bin/cp e2e/package.json e2e/pnpm-lock.yaml e2e/pnpm-workspace.yaml "$input/e2e/"
fi
if [ "$#" -gt 0 ]; then
    nix develop "path:$input#$profile" --no-write-lock-file --command "$@"
else
    nix develop "path:$input#$profile" --no-write-lock-file
fi
