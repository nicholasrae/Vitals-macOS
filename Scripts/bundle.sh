#!/bin/bash
# Builds a release binary and wraps it in build/Vitals.app.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

# File providers can put Finder metadata back between xattr and codesign.
# Assemble and sign outside the synced project, then publish the result.
staging="$(mktemp -d "${TMPDIR:-/tmp}/VitalsBundle.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
APP="$staging/Vitals.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN_DIR/Vitals" "$APP/Contents/MacOS/Vitals"
# The fan helper ships beside the app; Vitals installs a root-owned copy on request.
cp "$BIN_DIR/VitalsFanHelper" "$APP/Contents/MacOS/VitalsFanHelper"

# SwiftPM release binaries can still contain the builder's full source paths.
# Strip debug information from the packaged copies before signing.
strip -S "$APP/Contents/MacOS/Vitals" "$APP/Contents/MacOS/VitalsFanHelper"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Vitals</string>
    <key>CFBundleDisplayName</key><string>Vitals</string>
    <key>CFBundleIdentifier</key><string>app.vitals.Vitals</string>
    <key>CFBundleExecutable</key><string>Vitals</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Extended attributes (Finder info, quarantine) make codesign refuse the bundle.
xattr -cr "$APP"
codesign --force --sign - "$APP/Contents/MacOS/VitalsFanHelper"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
mkdir -p build
rm -rf build/Vitals.app
ditto --norsrc --noextattr --qtn "$APP" build/Vitals.app
echo "Built build/Vitals.app"
