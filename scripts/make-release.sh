#!/bin/bash
# Genera en build/release el instalador (.dmg) y el paquete del servidor.
# Para firmar y notarizar (sin avisos de Gatekeeper):
#   SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=favsync ./scripts/make-release.sh
# El perfil se crea una vez con: xcrun notarytool store-credentials favsync
set -euo pipefail
cd "$(dirname "$0")/.."
UNIVERSAL=1 ./scripts/build-app.sh
OUT=build/release
STAGE=build/dmg
rm -rf "$OUT" "$STAGE"
mkdir -p "$OUT" "$STAGE"
cp -R build/FavSync.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
if [[ -z "${NOTARY_PROFILE:-}" ]]; then
  cat > "$STAGE/LEEME - primera apertura.txt" <<'TXT'
1. Arrastra FavSync a la carpeta Aplicaciones y ábrela.
2. macOS avisará de que no puede verificarla. Cierra el aviso.
3. Ve a Ajustes del Sistema > Privacidad y seguridad, baja y pulsa "Abrir igualmente".

Guía completa: https://neldoreth.github.io/fav-sync/
TXT
fi
hdiutil create -quiet -volname FavSync -srcfolder "$STAGE" -ov -format UDZO "$OUT/FavSync.dmg"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$OUT/FavSync.dmg"
  xcrun notarytool submit "$OUT/FavSync.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUT/FavSync.dmg"
fi
(cd server && zip -qr "../$OUT/favsync-servidor.zip" Dockerfile docker-compose.yml requirements.txt app -x '*__pycache__*')
(cd "$OUT" && shasum -a 256 FavSync.dmg favsync-servidor.zip > SHA256.txt)
ls -lh "$OUT"
