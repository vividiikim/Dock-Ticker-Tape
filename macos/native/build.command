#!/bin/bash
# Dock TickerTape (Native) 빌드 스크립트
# 더블클릭하면 Dock TickerTape (Native).app 을 만들어서 /Applications 에 넣습니다.
# 기존 Dock TickerTape.app 은 건드리지 않습니다. 두 앱은 같은 설정 파일을 쓰므로 한 번에 하나만 실행하세요.
# 설정은 ~/Library/Application Support/TickerTape 에 저장되며, 처음 실행할 때 기존 TickerTapeBeta 폴더 설정을 자동으로 옮겨 옵니다.
set -e
cd "$(dirname "$0")"

echo "실행 중인 앱 종료 중..."
pkill -x DockTickerTapeNative || true
sleep 1

echo "빌드 중..."
swift build -c release

APP="Dock TickerTape (Native).app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# 앱 아이콘 (.icns) 생성
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size*2)) $((size*2)) AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cp AppIcon.png MenuIcon.png bmc_qr.png "$APP/Contents/Resources/"
cp ".build/release/DockTickerTapeNative" "$APP/Contents/MacOS/DockTickerTapeNative"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Dock TickerTape (Native)</string>
    <key>CFBundleDisplayName</key>
    <string>Dock TickerTape (Native)</string>
    <key>CFBundleIdentifier</key>
    <string>local.docktickertape.native</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleExecutable</key>
    <string>DockTickerTapeNative</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "응용 프로그램 폴더로 복사 중..."
rm -rf "/Applications/$APP"
cp -R "$APP" "/Applications/$APP"
codesign --force --deep --sign - "/Applications/$APP" || true

echo "실행 중..."
open "/Applications/$APP"
echo "완료! 메뉴바 오른쪽 위 📈 아이콘에서 새로고침/종료할 수 있어요."
