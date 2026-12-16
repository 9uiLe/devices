#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
./scripts/check-toolchain.sh --xcode
./scripts/build-core.sh
/usr/bin/xcrun swift build -c release --product DevicesApp
binary_dir=$(/usr/bin/xcrun swift build -c release --show-bin-path)
bundle=${1:-.build/Devices.app}
mkdir -p "$bundle/Contents/MacOS"
cp "$binary_dir/DevicesApp" "$bundle/Contents/MacOS/DevicesApp"
ditto "$binary_dir/Devices_DevicesCore.bundle" "$bundle/Contents/Resources/Devices_DevicesCore.bundle"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>Devices</string>
    <key>CFBundleExecutable</key>
    <string>DevicesApp</string>
    <key>CFBundleIdentifier</key>
    <string>local.devices.workspace</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Devices</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
</dict>
</plist>
PLIST
/usr/bin/codesign --force --sign - "$bundle"
printf '%s\n' "$bundle"
