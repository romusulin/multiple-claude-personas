#!/bin/bash
# Builds "Claude Personas.app".
#   --install  also installs it to /Applications and opens it.
#   --dmg      also packages it as build/Claude-Personas-<version>.dmg for release.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Claude Personas"
BUILD="build"
APP="$BUILD/$APP_NAME.app"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

echo "==> Cleaning"
rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Compiling (Apple silicon + Intel)"
for ARCH in arm64 x86_64; do
  swiftc -O \
    -target "$ARCH-apple-macos13.0" \
    -framework AppKit -framework ServiceManagement \
    Sources/main.swift \
    -o "$BUILD/ClaudePersonas-$ARCH"
done
lipo -create "$BUILD/ClaudePersonas-arm64" "$BUILD/ClaudePersonas-x86_64" \
  -output "$APP/Contents/MacOS/ClaudePersonas"
rm "$BUILD"/ClaudePersonas-arm64 "$BUILD"/ClaudePersonas-x86_64

echo "==> Icon"
swift scripts/make_icon.swift "$BUILD/AppIcon.iconset"
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> Bundle"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "Built: $APP"

if [[ "${1:-}" == "--dmg" ]]; then
  VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
  DMG="$BUILD/Claude-Personas-$VERSION.dmg"
  STAGE="$BUILD/dmg"
  echo "==> DMG"
  mkdir -p "$STAGE"
  ditto "$APP" "$STAGE/$APP_NAME.app"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGE"
  echo "Built: $DMG"
fi

if [[ "${1:-}" == "--install" ]]; then
  DEST="/Applications/$APP_NAME.app"
  echo "==> Installing to $DEST"
  pkill -x ClaudePersonas 2>/dev/null || true
  sleep 0.5
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  # Remove the build copy, so search shows only the installed app.
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -u "$PWD/$APP" 2>/dev/null || true
  rm -rf "$APP"
  # Refresh Finder/Launchpad's icon cache for the app.
  touch "$DEST"
  "$LSREGISTER" -f "$DEST" 2>/dev/null || true
  # A clean environment, so variables from the calling shell don't stick to the app.
  env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL="${SHELL:-/bin/zsh}" \
    TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    open "$DEST"
  echo "Installed and launched. Look for the two-people icon in the menu bar."
fi
