#!/bin/bash
# Builds build/NEXUS.app (arm64, ad-hoc signed). Does not install or register login items.
# Usage: Scripts/build_app.sh [release|debug]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
APP="build/NEXUS.app"

echo "▸ Building ($CONFIG, arm64)…"
swift build -c "$CONFIG" --arch arm64 --product NEXUS
BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"

if [ ! -f Resources/AppIcon.icns ]; then
  echo "▸ Rendering app icon…"
  swift Scripts/make_icon.swift Resources
fi

echo "▸ Assembling $APP…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/NEXUS" "$APP/Contents/MacOS/NEXUS"
cp Resources/Info.plist "$APP/Contents/Info.plist"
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

SIZE=$(du -sh "$APP" | cut -f1)
echo "✓ $APP ($SIZE)"
