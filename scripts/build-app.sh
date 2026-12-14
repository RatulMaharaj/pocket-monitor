#!/usr/bin/env bash
# Builds Pocket Monitor.app: the web interface with pnpm, then the Mac app with
# Xcode, then signs it. Usage: scripts/build-app.sh [release|debug]
set -euo pipefail

case "${1:-release}" in
    debug) CONFIGURATION="Debug" ;;
    *)     CONFIGURATION="Release" ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="$ROOT/build/DerivedData"
APP="$ROOT/build/Pocket Monitor.app"
cd "$ROOT"
mkdir -p build

echo "▶ Building the interface…"
pnpm install --frozen-lockfile --silent
pnpm build >/dev/null

[[ -f Resources/AppIcon.icns ]] || ./scripts/make-icon.sh

echo "▶ Generating the Xcode project…"
xcodegen generate --quiet

VERSION="$(python3 -c "import json;print(json.load(open('$ROOT/package.json'))['version'])")"
BUILT="$DERIVED/Build/Products/$CONFIGURATION/PocketMonitor.app"
fail() { grep -E "(^|: )error:|BUILD FAILED" "$ROOT/build/xcodebuild.log" | head -40; echo "✗ Build failed (full log: build/xcodebuild.log)"; exit 1; }

# The virtual camera is a system extension, which macOS only loads from a build
# signed by an Apple developer team with a provisioning profile. POCKET_TEAM_ID
# names the team; otherwise it is read from an Apple Development certificate in
# the keychain. With neither, the app is built without the virtual camera.
TEAM="${POCKET_TEAM_ID:-}"
if [[ -z "$TEAM" && "${POCKET_NO_TEAM:-0}" != "1" ]]; then
    TEAM="$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p')"
fi

if [[ -n "$TEAM" ]]; then
    echo "▶ Building ($CONFIGURATION), signed by your developer team, with the virtual camera…"
    xcodebuild \
        -project "$ROOT/PocketMonitor.xcodeproj" -scheme PocketMonitor -configuration "$CONFIGURATION" \
        -derivedDataPath "$DERIVED" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
        ENABLE_DEBUG_DYLIB=NO MARKETING_VERSION="$VERSION" \
        CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_IDENTITY="Apple Development" \
        POCKET_ENTITLEMENTS=PocketMonitor-Camera \
        build > "$ROOT/build/xcodebuild.log" 2>&1 || {
            if grep -q "No Accounts\|No profiles for" "$ROOT/build/xcodebuild.log"; then
                echo "  Xcode could not get a signing profile. Sign in at Xcode › Settings › Accounts and build again"
                echo "  to include the virtual camera. Carrying on without it."
                TEAM=""
            else
                fail
            fi
        }
fi

if [[ -n "$TEAM" ]]; then
    rm -rf "$APP"
    cp -R "$BUILT" "$APP"
else
    echo "▶ Building ($CONFIGURATION) without the virtual camera…"
    xcodebuild \
        -project "$ROOT/PocketMonitor.xcodeproj" -scheme PocketMonitor -configuration "$CONFIGURATION" \
        -derivedDataPath "$DERIVED" \
        ENABLE_DEBUG_DYLIB=NO MARKETING_VERSION="$VERSION" CODE_SIGNING_ALLOWED=NO \
        build > "$ROOT/build/xcodebuild.log" 2>&1 || fail
    rm -rf "$APP"
    cp -R "$BUILT" "$APP"
    rm -rf "$APP/Contents/Library" # the camera extension cannot load from this kind of build

    # Sign with a stable identity when there is one, so macOS remembers the camera
    # permission between builds. POCKET_SIGN_ID names it (a certificate name or its
    # SHA-1); otherwise the first Developer ID Application certificate is used, and
    # failing that the app is signed ad hoc.
    SIGN_ID="${POCKET_SIGN_ID:-}"
    if [[ -z "$SIGN_ID" ]]; then
        SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}')"
    fi
    FLAGS=(--force --options runtime)
    if [[ -n "$SIGN_ID" ]]; then
        FLAGS+=(--timestamp)
    else
        SIGN_ID="-"
        echo "  (signed ad hoc: macOS will ask for the camera again after each build)"
    fi
    codesign "${FLAGS[@]}" --sign "$SIGN_ID" "$APP/Contents/MacOS/gimbal" 2>/dev/null
    codesign "${FLAGS[@]}" --sign "$SIGN_ID" --entitlements "$ROOT/Resources/PocketMonitor.entitlements" "$APP" 2>/dev/null
fi

echo "✓ Built $APP"
