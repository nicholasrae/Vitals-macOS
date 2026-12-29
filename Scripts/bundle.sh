#!/bin/bash
# Assemble local builds. Distribution signing is a separate release step.
set -euo pipefail
cd "$(dirname "$0")/.."

name=Vitals
executable=Vitals
identifier=app.vitals.Vitals
build_flags=(-c release)
if [[ $# == 1 && $1 == --monitoring-only ]]; then
    name="Vitals Monitor"
    executable=VitalsMonitor
    identifier=app.vitals.Vitals.Monitor
    # Keep the helper and all writable SMC code out of this build.
    build_flags+=(-Xswiftc -DMONITORING_ONLY --scratch-path .build/monitor)
elif [[ $# != 0 ]]; then
    echo "Usage: $0 [--monitoring-only]" >&2
    exit 2
fi

# SwiftPM records the oldest supported macOS as the SDK version. macOS then gives the
# app's standard controls an older look, so record the SDK actually used.
minimum_macos=14.0
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
build_flags+=(-Xlinker -platform_version -Xlinker macos
              -Xlinker "$minimum_macos" -Xlinker "$sdk_version")

BIN_DIR="$(swift build "${build_flags[@]}" --show-bin-path)"

# File providers can put Finder metadata back between xattr and codesign.
# Assemble and sign outside the synced project, then publish the result.
staging="$(mktemp -d "${TMPDIR:-/tmp}/VitalsBundle.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
APP="$staging/$name.app"
macos="$APP/Contents/MacOS"
mkdir -p "$macos" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [[ $executable == Vitals ]]; then
    # Finalize the helper first. Bind its digest to the app executable, so
    # replacing the helper and Info.plist cannot change what the app trusts.
    swift build "${build_flags[@]}" --product VitalsFanHelper
    cp "$BIN_DIR/VitalsFanHelper" "$macos/VitalsFanHelper"
    strip -S "$macos/VitalsFanHelper"
    xattr -c "$macos/VitalsFanHelper"
    codesign --force --sign - "$macos/VitalsFanHelper"
    helper_hash="$(shasum -a 256 < "$macos/VitalsFanHelper" | cut -d' ' -f1)"
    printf '%s' "$helper_hash" > "$staging/digest"
    build_flags+=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __vitals_hash -Xlinker "$staging/digest")
fi
swift build "${build_flags[@]}" --product Vitals
cp "$BIN_DIR/Vitals" "$macos/$executable"
if [[ $executable == VitalsMonitor ]]; then
    # Fail closed if a build flag or cached binary reintroduces helper access.
    strings -a "$macos/$executable" > "$staging/strings"
    if grep -Eq 'VitalsFanHelper|FanHelperClient|FanController|app\.vitals\.fanhelper|PrivilegedHelperTools|osascript|administrator privileges|writeBytes|Ftst|__vitals_hash|FanHelperParent|FanRecovery' "$staging/strings"; then
        echo "Unexpected fan control code in the monitoring build." >&2
        exit 1
    fi
    # Look for the compiled SMC write functions too. The read function must be found,
    # or a renamed or stripped symbol would let this check pass without checking anything.
    nm "$macos/$executable" > "$staging/symbols"
    if ! grep -q 'SMCKit3SMCC4read' "$staging/symbols"; then
        echo "Can't find the SMC functions to check in the monitoring build." >&2
        exit 1
    fi
    if grep -Eq 'SMCKit3SMCC(5write|6encode)' "$staging/symbols"; then
        echo "Unexpected SMC write code in the monitoring build." >&2
        exit 1
    fi
fi

for binary in "$macos/"*; do
    recorded="$(otool -l "$binary" | awk '$1 == "sdk" { print $2 }')"
    if [[ "$recorded" != "$sdk_version" ]]; then
        echo "$(basename "$binary") does not record macOS SDK $sdk_version." >&2
        exit 1
    fi
    oldest="$(otool -l "$binary" | awk '$1 == "minos" { print $2 }')"
    if [[ "$oldest" != "$minimum_macos" ]]; then
        echo "$(basename "$binary") needs macOS ${oldest:-unknown} instead of $minimum_macos." >&2
        exit 1
    fi
done

# Strip SwiftPM debug information, including local source paths, before signing.
strip -S "$macos/$executable"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>$executable</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>VitalsReleaseStage</key><string>beta 3</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key><string>$minimum_macos</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
if [[ $executable == Vitals ]]; then
    # Verify the actual signed app, including an incremental rebuild where
    # SwiftPM might otherwise reuse a binary linked with an older helper.
    offset="$(otool -l "$macos/Vitals" | awk '
        $1 == "sectname" { digest = ($2 == "__vitals_hash") }
        digest && $1 == "offset" { print $2 }
    ')"
    if [[ ! "$offset" =~ ^[0-9]+$ ]] ||
       [[ "$(dd if="$macos/Vitals" bs=1 skip="$offset" count=64 2>/dev/null)" != "$helper_hash" ]] ||
       [[ "$(shasum -a 256 < "$macos/VitalsFanHelper" | cut -d' ' -f1)" != "$helper_hash" ]]; then
        echo "The embedded digest does not match the signed fan helper." >&2
        exit 1
    fi
fi
mkdir -p build
rm -rf "build/$name.app"
ditto --norsrc --noextattr --qtn "$APP" "build/$name.app"
echo "Built build/$name.app"
