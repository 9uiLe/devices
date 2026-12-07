#!/bin/sh
set -eu

fixture="$(dirname "$0")/fixtures/interaction"
output=$1
identifier=$2
shift 2

for platform in "$@"; do
    case "$platform" in
    ios)
        app="$output/Interaction.app"
        mkdir -p "$app"
        /usr/bin/xcrun --sdk iphonesimulator swiftc -parse-as-library \
            -sdk "$(/usr/bin/xcrun --sdk iphonesimulator --show-sdk-path)" \
            -target "$(uname -m)-apple-ios17.0-simulator" "$fixture/Interaction.swift" -o "$app/Interaction"
        cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>Interaction</string>
    <key>CFBundleName</key><string>Devices Interaction</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>MinimumOSVersion</key><string>17.0</string>
    <key>UILaunchScreen</key><dict/>
    <key>UIApplicationSceneManifest</key><dict>
        <key>UISceneConfigurations</key><dict>
            <key>UIWindowSceneSessionRoleApplication</key><array><dict>
                <key>UISceneDelegateClassName</key><string>InteractionScene</string>
            </dict></array>
        </dict>
    </dict>
    <key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string></array>
</dict></plist>
PLIST
        /usr/bin/codesign --sign - "$app"
        ;;
    android)
        sdk=${ANDROID_HOME:?Run through scripts/dev.sh --e2e.}
        tools="$sdk/build-tools/37.0.0"
        android_jar="$sdk/platforms/android-32/android.jar"
        mkdir -p "$output/classes" "$output/dex"
        cat > "$output/AndroidManifest.xml" <<MANIFEST
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$identifier">
    <uses-sdk android:minSdkVersion="23" android:targetSdkVersion="32" />
    <application android:label="Devices Interaction" android:theme="@android:style/Theme.Material.Light.NoActionBar">
        <activity android:name="local.devices.e2e.interaction.InteractionActivity" android:exported="true"
                  android:screenOrientation="portrait">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
MANIFEST
        javac --release 8 -classpath "$android_jar" -d "$output/classes" "$fixture/InteractionActivity.java"
        jar cf "$output/classes.jar" -C "$output/classes" .
        "$tools/d8" --min-api 23 --lib "$android_jar" --output "$output/dex" "$output/classes.jar"
        "$tools/aapt2" link -I "$android_jar" --manifest "$output/AndroidManifest.xml" -o "$output/unsigned.apk"
        /usr/bin/zip -q -j "$output/unsigned.apk" "$output/dex/classes.dex"
        "$tools/zipalign" -f 4 "$output/unsigned.apk" "$output/aligned.apk"
        keytool -genkeypair -keystore "$output/fixture.p12" -storepass android -keypass android \
            -alias fixture -dname 'CN=Devices E2E' -keyalg RSA -keysize 2048 -validity 30
        "$tools/apksigner" sign --ks "$output/fixture.p12" --ks-pass pass:android \
            --out "$output/interaction.apk" "$output/aligned.apk"
        "$tools/apksigner" verify "$output/interaction.apk"
        ;;
    *) exit 2 ;;
    esac
done
