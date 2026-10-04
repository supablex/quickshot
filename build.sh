#!/bin/zsh
set -e
cd "$(dirname "$0")"
APP=QuickShot.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swiftc -O -module-cache-path .build-cache main.swift -o $APP/Contents/MacOS/QuickShot
cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>QuickShot</string>
  <key>CFBundleIdentifier</key><string>com.gurayyilmaz.quickshot</string>
  <key>CFBundleExecutable</key><string>QuickShot</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string><string>nb</string><string>no</string></array>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
EOF
mkdir -p $APP/Contents/Resources
cp -R Resources/*.lproj $APP/Contents/Resources/
cp -R Resources/nb.lproj $APP/Contents/Resources/no.lproj
# Simge: icon_1024.png -> AppIcon.icns
ICONSET=.build-cache/AppIcon.iconset
rm -rf $ICONSET && mkdir -p $ICONSET
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon_1024.png --out $ICONSET/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/icon_1024.png --out $ICONSET/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $ICONSET -o $APP/Contents/Resources/AppIcon.icns
# Sabit "designated requirement": izin cdhash'e değil bundle id'ye bağlanır,
# böylece yeniden derlemelerde Ekran Kaydı izni kaybolmaz.
codesign --force --sign - --identifier com.gurayyilmaz.quickshot \
  -r='designated => identifier "com.gurayyilmaz.quickshot"' $APP
echo "Built $PWD/$APP"
