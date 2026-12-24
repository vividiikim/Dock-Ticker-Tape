#!/bin/bash
# Dock TickerTape (WebView) — make a .dmg disk image (run on the developer's Mac).
# Double-click this file. It builds a universal binary (Apple Silicon + Intel)
# when possible, assembles "Dock TickerTape (WebView).app", ad-hoc signs the
# app, and creates DockTickerTape_v1.0_WebView_macOS.dmg next to this script.
# Users open it and drag the app onto the Applications shortcut inside the
# window. This app shares the settings file with the other Dock TickerTape
# builds, so run only one of them at a time.
# NOTE: the app is only ad-hoc signed, not Apple-notarized, so macOS may warn
# when opening the app for the first time.
set -u
cd "$(dirname "$0")"

pause() { read -r -p "Press Enter to close..." _ || true; }

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1 || ! command -v hdiutil >/dev/null 2>&1; then
  echo "Xcode Command Line Tools are required. Install them with:"
  echo "  xcode-select --install"
  echo "Then double-click package-dmg.command again."
  pause
  exit 1
fi

APP="Dock TickerTape (WebView).app"
OUT_DMG="DockTickerTape_v1.0_WebView_macOS.dmg"

echo "Building universal binary (arm64 + x86_64)..."
BIN_PATH=""
if swift build -c release --arch arm64 --arch x86_64; then
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/DockTickerTapeWebView"
  echo "Universal build OK."
else
  echo "Universal build failed; falling back to this Mac's architecture only."
  echo "The resulting app will only run on Macs like this one."
  if ! swift build -c release; then
    echo "Build failed."
    pause
    exit 1
  fi
  BIN_PATH="$(swift build -c release --show-bin-path)/DockTickerTapeWebView"
fi

if [ ! -f "$BIN_PATH" ]; then
  echo "Built binary not found at: $BIN_PATH"
  pause
  exit 1
fi
echo "Binary architectures:"
lipo -info "$BIN_PATH" || true

echo "Assembling $APP ..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

WORK_TMP="$(mktemp -d)"
trap 'rm -rf "$WORK_TMP"' EXIT
ICONSET="$WORK_TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size*2)) $((size*2)) AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cp AppIcon.png MenuIcon.png bmc_qr.png ticker_template.html "$APP/Contents/Resources/"
cp "$BIN_PATH" "$APP/Contents/MacOS/DockTickerTapeWebView"
chmod +x "$APP/Contents/MacOS/DockTickerTapeWebView"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Dock TickerTape (WebView)</string>
    <key>CFBundleDisplayName</key><string>Dock TickerTape (WebView)</string>
    <key>CFBundleIdentifier</key><string>local.docktickertape.webview</string>
    <key>CFBundleVersion</key><string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleExecutable</key><string>DockTickerTapeWebView</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "Ad-hoc signing the app (not notarization)..."
if ! codesign --force --deep --sign - "$APP"; then
  echo "Warning: ad-hoc codesign failed."
fi
codesign --verify --deep --strict "$APP" && echo "Codesign verify OK." || echo "Codesign verify FAILED."

echo "Creating $OUT_DMG ..."
STAGE="$WORK_TMP/dmg-stage"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

RW_DMG="$WORK_TMP/DockTickerTapeWebView-rw.dmg"
MOUNT_POINT="$WORK_TMP/mount"
mkdir -p "$MOUNT_POINT"
if ! hdiutil create -volname "Dock TickerTape (WebView)" -srcfolder "$STAGE" -ov -format UDRW "$RW_DMG" >/dev/null; then
  echo "hdiutil create failed."
  pause
  exit 1
fi

# Best-effort window layout: app on the left, Applications shortcut on the
# right, large icons, no toolbar. If Finder automation is not allowed, the
# DMG is still created with the default layout.
echo "Setting DMG window layout (Finder may ask for automation permission)..."
if hdiutil attach "$RW_DMG" -nobrowse -mountpoint "$MOUNT_POINT" >/dev/null; then
  osascript <<'APPLESCRIPT' || echo "Warning: window layout skipped; DMG will use the default layout."
tell application "Finder"
  tell disk "Dock TickerTape (WebView)"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 200, 760, 520}
    set arrangement of icon view options of container window to not arranged
    set icon size of icon view options of container window to 128
    set position of item "Dock TickerTape (WebView).app" of container window to {150, 170}
    set position of item "Applications" of container window to {410, 170}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT
  sync
  hdiutil detach "$MOUNT_POINT" >/dev/null || hdiutil detach "$MOUNT_POINT" -force >/dev/null || true
else
  echo "Warning: could not mount the DMG to set its layout; continuing anyway."
fi

rm -f "$OUT_DMG"
if ! hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUT_DMG" >/dev/null; then
  echo "hdiutil convert failed."
  pause
  exit 1
fi

echo ""
echo "Done: $OUT_DMG"
ls -lh "$OUT_DMG"
echo "SHA-256:"
shasum -a 256 "$OUT_DMG"
echo ""
echo "Next: test by opening $OUT_DMG, dragging the app onto Applications,"
echo "and opening Dock TickerTape (WebView) from Applications."
pause
