#!/bin/bash
# Copyright (c) 2026 LanDen Labs - Dennis Lang
#
# Builds a universal (arm64 + x86_64) release .app bundle and packages it for
# distribution (GitHub Release + Homebrew cask). Used both locally and by
# .github/workflows/release.yml. Does NOT install anything.
#
# Usage:  Packaging/make_dist.sh [version]      (default: contents of VERSION)
#
# Output (in dist/):
#   <App>.app
#   <App>-v<version>.dmg          <- what the Homebrew cask downloads
#   <App>-v<version>.zip
#   <App>-v<version>.dmg.sha256   <- paste into the cask's sha256
#
# Optional env:
#   SIGN_IDENTITY   codesign identity, e.g. "Developer ID Application: Name (TEAMID)".
#                   Default "-" = ad-hoc signing (no Apple Developer account needed).
#   NOTARY_PROFILE  notarytool keychain profile; when set (and SIGN_IDENTITY is a
#                   Developer ID) the dmg is notarized and stapled.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME=$(sed -n '/<key>CFBundleExecutable<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' Packaging/Info.plist)
VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
VERSION="${VERSION#v}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
DIST=dist
APP="$DIST/$APP_NAME.app"
BASE="$APP_NAME-v$VERSION"

echo "Packaging $APP_NAME $VERSION"

# One invocation with both --arch flags yields a universal binary (building the
# arches separately is unsafe: newer SwiftPM writes both to the same out dir).
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}"
BIN_DIR=$(swift build -c release "${ARCHS[@]}" --show-bin-path)

rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
ARCHS_BUILT=$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")
case "$ARCHS_BUILT" in *arm64*x86_64*|*x86_64*arm64*) ;; *) echo "not universal: $ARCHS_BUILT" >&2; exit 1;; esac

# SwiftPM resource bundle (about-box gif etc.). Bundle.module finds it in Contents/Resources.
RESOURCE_BUNDLE="$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"
fi

cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed "s/__VERSION__/$VERSION/g" Packaging/Info.plist > "$APP/Contents/Info.plist"

if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --deep --sign - "$APP"
else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict "$APP"

# zip (kept for anyone downloading manually from the Releases page)
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$BASE.zip"

# dmg with an /Applications shortcut for drag-install
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DIST/$BASE.dmg" >/dev/null

if [ "$SIGN_IDENTITY" != "-" ]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DIST/$BASE.dmg"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit "$DIST/$BASE.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DIST/$BASE.dmg"
    fi
fi

(cd "$DIST" && shasum -a 256 "$BASE.dmg" > "$BASE.dmg.sha256" && shasum -a 256 "$BASE.zip" > "$BASE.zip.sha256")

echo
echo "Created:"
ls -1 "$DIST"
echo "dmg sha256: $(cut -d' ' -f1 "$DIST/$BASE.dmg.sha256")"
