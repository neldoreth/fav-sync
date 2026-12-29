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
# Icono por capas (Icon Composer): genera Assets.car para Liquid Glass y el .icns.
xcrun actool assets/AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx \
  --target-device mac --minimum-deployment-target 26.0 --output-partial-info-plist build/icon.plist >/dev/null
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.favsync.app</string>
  <key>CFBundleName</key><string>FavSync</string>
  <key>CFBundleExecutable</key><string>FavSync</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>FavSync sincroniza tus marcadores con tu servidor de casa.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
# Con un certificado propio llamado «FavSync» macOS conserva los permisos al recompilar; sin él, firma local.
SIGN=-
if security find-identity -p codesigning | grep -q '"FavSync"'; then SIGN=FavSync; fi
codesign --force --sign "$SIGN" "$APP"
echo "Creada $APP"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x FavSync || true
  rm -rf /Applications/FavSync.app
  cp -R "$APP" /Applications/
  open /Applications/FavSync.app
fi
