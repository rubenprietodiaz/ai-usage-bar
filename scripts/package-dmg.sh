#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-0.1.4}"
NAME="ai-usage-bar"
STAGE="$ROOT/build/dmg-stage"
APP="$STAGE/$NAME.app"
OUT="$ROOT/dist/$NAME-$VERSION.dmg"

mkdir -p "$ROOT/build" "$ROOT/dist"
python3 "$ROOT/scripts/embed_assets.py" "$ROOT/build/BrandMarks.swift"
swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 \
    "$ROOT/src/main.swift" "$ROOT/build/BrandMarks.swift" -o "$ROOT/build/$NAME-arm64"
swiftc -O -swift-version 5 -target x86_64-apple-macosx13.0 \
    "$ROOT/src/main.swift" "$ROOT/build/BrandMarks.swift" -o "$ROOT/build/$NAME-x86_64"
lipo -create "$ROOT/build/$NAME-arm64" "$ROOT/build/$NAME-x86_64" \
    -output "$ROOT/build/$NAME-universal"

rm -rf "$STAGE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
install -m 755 "$ROOT/build/$NAME-universal" "$APP/Contents/MacOS/$NAME"

make_icns() {
    local source="$1" output="$2"
    local set="$ROOT/build/$(basename "$output" .icns).iconset"
    rm -rf "$set"
    mkdir -p "$set"
    for size in 16 32 128 256 512; do
        sips -s format png -z "$size" "$size" "$source" --out "$set/icon_${size}x${size}.png" >/dev/null
        local doubled=$((size * 2))
        sips -s format png -z "$doubled" "$doubled" "$source" --out "$set/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil --convert icns --output "$output" "$set"
}

make_icns "$ROOT/src/assets/app-icon-light.png" "$APP/Contents/Resources/AppIcon.icns"
make_icns "$ROOT/src/assets/app-icon-dark.png" "$APP/Contents/Resources/AppIcon-Dark.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>com.github.rubenprietodiaz.ai-usage-bar</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleName</key><string>AI Usage Bar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
cat > "$STAGE/Install instructions.txt" <<'TEXT'
AI Usage Bar

1. Drag AI Usage Bar.app into Applications. The bundle includes the custom Light icon and its matching Dark artwork.
2. Sign in with the official Claude Code and/or Codex CLI first; the app reads their existing local credentials.
3. Open AI Usage Bar from Applications. Its icon appears in the menu bar.
4. Use Settings in the menu bar app to configure providers, logos, values, and refresh interval.
5. Choose Check for Updates… in the app menu to check GitHub and download a verified DMG to Downloads. Quit the app, then open the DMG and replace the copy in Applications manually.
6. To start it at every login, add it under System Settings > General > Login Items.

The first time, macOS may ask whether `security` can read the `Claude Code-credentials` Keychain item. Choose Always Allow for Claude usage.

This build is not signed or notarized. If macOS blocks the first launch, Control-click the app in Applications, choose Open, then choose Open again. You only need to do this once.
TEXT
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT"
hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$OUT"
printf 'Created %s\n' "$OUT"
