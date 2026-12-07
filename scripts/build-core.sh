#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo=${DEVICES_CARGO:?Enter the Devices Nix shell first.}
rustc=${DEVICES_RUSTC:?Enter the Devices Nix shell first.}
vendor=${DEVICES_CARGO_VENDOR:?Enter the Devices Nix shell first.}
CARGO_HOME="$PWD/.build/devices-cargo" RUSTC="$rustc" "$cargo" build \
    --manifest-path Rust/DevicesCore/Cargo.toml --target-dir .build/rust --release --locked --offline \
    --config 'source.crates-io.replace-with="nix-vendor"' \
    --config "source.nix-vendor.directory=\"$vendor\""
fingerprint="$(shasum -a 256 .build/rust/release/libdevices_core.a | cut -d ' ' -f 1)"
stamp=Sources/RustDevicesBridge/BuildFingerprint.h
if [ ! -f "$stamp" ] || ! grep -Fq "$fingerprint" "$stamp"; then
    temp=$(mktemp "$stamp.XXXXXX")
    printf '#define DEVICES_RUST_BUILD "%s"\n' "$fingerprint" > "$temp"
    mv "$temp" "$stamp"
fi
