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

VERSION="${POCKET_VERSION:-$(python3 -c "import json;print(json.load(open('$ROOT/package.json'))['version'])")}"
# macOS only replaces an installed camera extension when this number goes up.
BUILD_NUMBER="${POCKET_BUILD_NUMBER:-1}"
BUILT="$DERIVED/Build/Products/$CONFIGURATION/PocketMonitor.app"
fail() { grep -E "(^|: )error:|BUILD FAILED" "$ROOT/build/xcodebuild.log" | head -40; echo "✗ Build failed (full log: build/xcodebuild.log)"; exit 1; }

# A build to hand to other people: signed with a Developer ID certificate and
# carrying the virtual camera. POCKET_PROFILE is the Developer ID provisioning
# profile for com.ratulmaharaj.pocketmonitor (it is what allows the app to install
# the camera), and POCKET_SIGN_ID names the Developer ID Application certificate.
# The result still has to be notarised before macOS will open it elsewhere.
if [[ -n "${POCKET_PROFILE:-}" ]]; then
    [[ -f "$POCKET_PROFILE" ]] || { echo "✗ POCKET_PROFILE is not a file: $POCKET_PROFILE"; exit 1; }
    SIGN_ID="${POCKET_SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}')}"
    [[ -n "$SIGN_ID" ]] || { echo "✗ No Developer ID Application certificate in the keychain."; exit 1; }
    WORK="$(mktemp -d)"
    security cms -D -i "$POCKET_PROFILE" > "$WORK/profile.plist" 2>/dev/null
    TEAM="$(plutil -extract TeamIdentifier.0 raw -o - "$WORK/profile.plist")"
    BUNDLE_ID="com.ratulmaharaj.pocketmonitor"

    echo "▶ Building ($CONFIGURATION) for distribution, with the virtual camera…"
    xcodebuild \
        -project "$ROOT/PocketMonitor.xcodeproj" -scheme PocketMonitor -configuration "$CONFIGURATION" \
        -derivedDataPath "$DERIVED" \
        ENABLE_DEBUG_DYLIB=NO MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
        DEVELOPMENT_TEAM="$TEAM" CODE_SIGNING_ALLOWED=NO \
        build > "$ROOT/build/xcodebuild.log" 2>&1 || fail
    rm -rf "$APP"
    cp -R "$BUILT" "$APP"

    # The camera's service name carries the team's prefix. Xcode fills it in when it
    # signs; this build is signed below instead, so set it here.
    EXT="$APP/Contents/Library/SystemExtensions/$BUNDLE_ID.camera.systemextension"
    /usr/libexec/PlistBuddy -c "Set :CMIOExtension:CMIOExtensionMachServiceName $TEAM.$BUNDLE_ID.camera" "$EXT/Contents/Info.plist"

    cat > "$WORK/camera.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>com.apple.security.app-sandbox</key><true/>
    <key>com.apple.security.application-groups</key><array><string>$TEAM.$BUNDLE_ID</string></array>
</dict></plist>
PLIST
    cat > "$WORK/app.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>com.apple.application-identifier</key><string>$TEAM.$BUNDLE_ID</string>
    <key>com.apple.developer.team-identifier</key><string>$TEAM</string>
    <key>com.apple.developer.system-extension.install</key><true/>
    <key>com.apple.security.device.camera</key><true/>
    <key>com.apple.security.device.audio-input</key><true/>
</dict></plist>
PLIST
    cp "$POCKET_PROFILE" "$APP/Contents/embedded.provisionprofile"
    # Inside out: the helper, the camera extension, then the app around them.
    FLAGS=(--force --options runtime --timestamp --sign "$SIGN_ID")
    codesign "${FLAGS[@]}" "$APP/Contents/MacOS/gimbal"
    codesign "${FLAGS[@]}" --entitlements "$WORK/camera.entitlements" "$EXT"
    codesign "${FLAGS[@]}" --entitlements "$WORK/app.entitlements" "$APP"
    rm -rf "$WORK"
    codesign --verify --deep --strict "$APP"
    echo "✓ Built $APP (version $VERSION, build $BUILD_NUMBER), ready to notarise"
    exit 0
fi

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
        ENABLE_DEBUG_DYLIB=NO MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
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
        ENABLE_DEBUG_DYLIB=NO MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" CODE_SIGNING_ALLOWED=NO \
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
