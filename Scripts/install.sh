#!/bin/bash
# Build and validate a complete replacement before moving the installed app.
set -euo pipefail
cd "$(dirname "$0")/.."

./Scripts/bundle.sh

destination=/Applications/Vitals.app
staging="$(mktemp -d "${destination%/*}/.Vitals.XXXXXXXX")"
replacement="$staging/Vitals.app"
previous="$staging/Previous.app"
cleanup() {
    # Restore the old copy on failure, without overwriting another install.
    if [[ -e "$previous" || -L "$previous" ]]; then
        if [[ -e "$destination" || -L "$destination" ]] || ! mv "$previous" "$destination"; then
            echo "Previous copy retained at $previous" >&2
            return
        fi
        echo "Restored $destination" >&2
    fi
    rm -rf "$staging"
}
trap cleanup EXIT

is_vitals_bundle() {
    local app="$1" info="$1/Contents/Info.plist"
    [[ -d "$app" && ! -L "$app" && ! -L "$app/Contents" && -f "$info" && ! -L "$info" ]] &&
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$info" 2>/dev/null)" == app.vitals.Vitals ]]
}

check_destination() {
    if [[ -e "$destination" || -L "$destination" ]] && ! is_vitals_bundle "$destination"; then
        echo "Refusing to replace $destination. Move the unrelated app, file or link first." >&2
        exit 1
    fi
}

# A synced build directory can gain Finder metadata after signing. Keep it
# out of the staged bundle and preserve any quarantine information.
ditto --norsrc --noextattr --qtn build/Vitals.app "$replacement"
codesign --verify --deep --strict "$replacement"
if ! is_vitals_bundle "$replacement"; then
    echo "The staged app does not have the Vitals bundle identifier." >&2
    exit 1
fi
replacement_id="$(stat -f '%d:%i' "$replacement")"

# Give the running app time to return the fans to macOS. Never force-quit it.
check_destination
if pgrep -x Vitals >/dev/null; then
    osascript -e 'if application id "app.vitals.Vitals" is running then quit application id "app.vitals.Vitals"' 2>/dev/null || true
    for _ in {1..10}; do
        pgrep -x Vitals >/dev/null || break
        sleep 0.5
    done
    if pgrep -x Vitals >/dev/null; then
        echo "Vitals is still running. Quit it and retry the update." >&2
        exit 1
    fi
fi

# The destination may have changed while waiting for quit.
check_destination
if [[ -e "$destination" ]]; then
    mv "$destination" "$previous"
fi
mv "$replacement" "$destination"
if ! open "$destination"; then
    echo "Could not open the new Vitals app." >&2
    # Only move our own staged copy aside during rollback.
    if [[ "$(stat -f '%d:%i' "$destination" 2>/dev/null)" == "$replacement_id" ]]; then
        mv "$destination" "$replacement"
    fi
    exit 1
fi
rm -rf "$previous"
echo "Installed $destination"
