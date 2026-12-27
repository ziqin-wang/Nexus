#!/bin/bash
# Builds build.noindex/NEXUS.app (arm64, ad-hoc signed). Does not install or register login items.
# Usage: Scripts/build_app.sh [release|debug]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
# Spotlight leaves out folders named *.noindex. Anywhere else, each build and each backup kept beside
# it would be listed as one more NEXUS among the apps.
OUT="build.noindex"
APP="$OUT/NEXUS.app"
if [ "$CONFIG" = "debug" ]; then APP="$OUT/Debug/NEXUS.app"; fi

echo "▸ Building ($CONFIG, arm64)…"
swift build -c "$CONFIG" --arch arm64 --product NEXUS
BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"

if [ ! -f Resources/AppIcon.icns ]; then
  echo "▸ Rendering app icon…"
  swift Scripts/make_icon.swift Resources
fi

echo "▸ Assembling ${APP}…"
TARGET="$APP"
mkdir -p "$(dirname "$TARGET")"
STAGE="$(mktemp -d "$(dirname "$TARGET")/.nexus.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/NEXUS.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/NEXUS" "$APP/Contents/MacOS/NEXUS"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Sources/NexusCore/Prices.json "$APP/Contents/Resources/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# Declared localizations let AppKit localise its own menus (Edit, Window…) for each language.
for LPROJ in en zh-Hans; do
  mkdir -p "$APP/Contents/Resources/$LPROJ.lproj"
  printf '"CFBundleDisplayName" = "NEXUS";\n"CFBundleName" = "NEXUS";\n' > "$APP/Contents/Resources/$LPROJ.lproj/InfoPlist.strings"
done
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "▸ Signing (ad-hoc, hardened runtime)…"
codesign --force --sign - --options runtime --timestamp=none "$APP"
codesign --verify --strict "$APP"

if [ -e "$TARGET" ]; then mv "$TARGET" "$STAGE/old.app"; fi
if ! mv "$APP" "$TARGET"; then
  if [ -d "$STAGE/old.app" ]; then mv "$STAGE/old.app" "$TARGET"; fi
  exit 1
fi
APP="$TARGET"
SIZE=$(du -sh "$APP" | cut -f1)
echo "✓ $APP ($SIZE)"
