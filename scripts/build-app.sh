#!/bin/bash
# Compila FavSync.app en build/. Con --install la copia a /Applications y la abre.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --package-path mac
APP=build/FavSync.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --package-path mac --show-bin-path)/FavSync" "$APP/Contents/MacOS/"
cp -R extension "$APP/Contents/Resources/extension"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.favsync.app</string>
  <key>CFBundleName</key><string>FavSync</string>
  <key>CFBundleExecutable</key><string>FavSync</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>FavSync sincroniza tus marcadores con tu servidor de casa.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Creada $APP"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x FavSync || true
  rm -rf /Applications/FavSync.app
  cp -R "$APP" /Applications/
  open /Applications/FavSync.app
fi
