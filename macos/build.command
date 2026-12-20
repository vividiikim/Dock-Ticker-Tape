#!/bin/bash
# Dock TickerTape 빌드 스크립트 (무료 소스 전용)
# 더블클릭하면 Dock TickerTape.app 을 만들어서 /Applications 에 넣습니다.
# 설정은 기존 경로(~/Library/Application Support/TickerTapeBeta)를 그대로 써서 유지됩니다.
set -e
cd "$(dirname "$0")"

echo "실행 중인 앱 종료 중..."
pkill -x TickerTapeBeta || true
sleep 1

echo "빌드 중..."
swift build -c release

APP="Dock TickerTape.app"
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
cp AppIcon.png MenuIcon.png bmc_qr.png ticker_template.html "$APP/Contents/Resources/"
cp ".build/release/TickerTapeBeta" "$APP/Contents/MacOS/TickerTapeBeta"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Dock TickerTape</string>
    <key>CFBundleDisplayName</key>
    <string>Dock TickerTape</string>
    <key>CFBundleIdentifier</key>
    <string>local.docktickertape.beta</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleExecutable</key>
    <string>TickerTapeBeta</string>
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
rm -rf "/Applications/$APP" "/Applications/TickerTapeBeta.app"
cp -R "$APP" "/Applications/$APP"
codesign --force --deep --sign - "/Applications/$APP" || true

echo "실행 중..."
open "/Applications/$APP"
echo "완료! 메뉴바 오른쪽 위 📈 아이콘에서 새로고침/종료할 수 있어요."
