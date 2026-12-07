#!/bin/sh
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    printf 'Usage: %s <booted simulator UDID> [seconds|--launch-only]\n' "$0" >&2
    exit 1
fi

cd "$(dirname "$0")/.."
udid=$1
seconds=${2:-20}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/DevicesBenchmark.app"
mkdir "$app"
arch=$(uname -m)
/usr/bin/xcrun --sdk iphonesimulator clang -O2 -fobjc-arc -target "$arch-apple-ios17.0-simulator" \
    -isysroot "$(/usr/bin/xcrun --sdk iphonesimulator --show-sdk-path)" \
    -framework UIKit -framework QuartzCore -framework CoreGraphics scripts/SimulatorAnimation.m -o "$app/DevicesBenchmark"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>local.devices.benchmark</string>
    <key>CFBundleExecutable</key>
    <string>DevicesBenchmark</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>MinimumOSVersion</key>
    <string>17.0</string>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UISceneConfigurations</key>
        <dict>
            <key>UIWindowSceneSessionRoleApplication</key>
            <array>
                <dict>
                    <key>UISceneDelegateClassName</key>
                    <string>AnimationScene</string>
                </dict>
            </array>
        </dict>
    </dict>
    <key>UILaunchScreen</key>
    <dict/>
</dict>
</plist>
PLIST
/usr/bin/codesign --sign - "$app"
/usr/bin/xcrun simctl install "$udid" "$app"
/usr/bin/xcrun simctl launch --terminate-running-process "$udid" local.devices.benchmark >&2
if [ "$seconds" = --launch-only ]; then
    exit 0
fi
./scripts/build-core.sh >&2
/usr/bin/xcrun swift build -c release --product devices >&2
cli="$(/usr/bin/xcrun swift build -c release --show-bin-path)/devices"
sleep 2
"$cli" measure-mirror "simulator:$udid" "$seconds"
