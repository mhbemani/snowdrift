#!/bin/zsh
# Builds dist/Snowdrift.app (universal: Apple Silicon + Intel), signs it, and zips it for a release.
#   scripts/build-app.sh [version]            ad-hoc signed (friends approve it once: Open Anyway)
#   scripts/build-app.sh 1.3.0-preview.5      separate app folder and preview preferences
#   SIGN_ID="Developer ID Application: …" scripts/build-app.sh 1.0.0    with a paid Apple developer ID
# Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:-1.3.0}
SIGN_ID=${SIGN_ID:--}                     # "-" = ad-hoc
APP=dist/Snowdrift.app
IDENTIFIER=com.mhbemani.snowdrift
BUILD=$VERSION
if [[ $VERSION == 1.3.0-preview.<-> ]]; then
  APP="dist/Snowdrift-$VERSION/Snowdrift.app"
  IDENTIFIER=$IDENTIFIER.phase3-preview
  BUILD=1.3.${VERSION##*.}
fi

echo "› Building (arm64 + x86_64)…"
# One scratch folder per architecture (newer SwiftPM puts every triple's product in the same folder, so the
# second build would overwrite the first), and the binary's path asked from SwiftPM, not assumed.
for arch in arm64 x86_64; do
  swift build -c release --triple $arch-apple-macosx14.0 --scratch-path .build/app-$arch
done
ARM=$(swift build -c release --triple arm64-apple-macosx14.0 --scratch-path .build/app-arm64 --show-bin-path)/Snowdrift
X86=$(swift build -c release --triple x86_64-apple-macosx14.0 --scratch-path .build/app-x86_64 --show-bin-path)/Snowdrift

echo "› Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$ARM" "$X86" \
     -output "$APP/Contents/MacOS/Snowdrift"
cp Resources/AppIcon.icns ../LICENSE ../NOTICE "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Snowdrift</string>
    <key>CFBundleDisplayName</key><string>Snowdrift</string>
    <key>CFBundleIdentifier</key><string>$IDENTIFIER</string>
    <key>CFBundleExecutable</key><string>Snowdrift</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 mhbemani</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "› Signing (${SIGN_ID})"
# Hardened runtime; no entitlements needed.
# Self-signed ("-") apps are otherwise identified by macOS only by this exact build's hash, so a permission
# the user allowed (Accessibility for Precise Dock) stops applying after every rebuild or update. Naming the
# app's identifier as its designated requirement keeps one approval working across builds.
if [ "$SIGN_ID" = "-" ]; then
  codesign --force --options runtime --timestamp=none --sign - -r="designated => identifier \"$IDENTIFIER\"" "$APP"
else
  codesign --force --options runtime --timestamp=none --sign "$SIGN_ID" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

echo "› Zipping"
ditto -c -k --keepParent "$APP" "dist/Snowdrift-$VERSION.zip"
lipo -archs "$APP/Contents/MacOS/Snowdrift"
ls -lh "dist/Snowdrift-$VERSION.zip"
