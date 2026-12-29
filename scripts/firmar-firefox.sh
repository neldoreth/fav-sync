#!/bin/bash
# Firma la extensión para Firefox (canal privado, no se publica en la tienda).
# Claves en https://addons.mozilla.org/developers/addon/api/key/
#   WEB_EXT_API_KEY=user:... WEB_EXT_API_SECRET=... ./scripts/firmar-firefox.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# Si no vienen del entorno se piden aquí, para que no queden en el historial.
[[ -n "${WEB_EXT_API_KEY:-}" ]] || read -r -p "Emisor JWT (user:...): " WEB_EXT_API_KEY
if [[ -z "${WEB_EXT_API_SECRET:-}" ]]; then
  read -r -s -p "Secreto JWT (no se ve al pegar): " WEB_EXT_API_SECRET
  echo
fi
export WEB_EXT_API_KEY WEB_EXT_API_SECRET
rm -rf build/firefox && mkdir -p build/firefox
cp extension/background.js extension/popup.html extension/popup.js build/firefox/
cp extension/manifest.firefox.json build/firefox/manifest.json
if [[ -n "${FIREFOX_EXT_ID:-}" ]]; then
  sed -i '' "s/favsync@fav-sync.local/${FIREFOX_EXT_ID}/" build/firefox/manifest.json
fi
npx --yes web-ext sign --channel unlisted --source-dir build/firefox --artifacts-dir build/firefox-firmada
echo "Instala el .xpi de build/firefox-firmada en cada perfil: about:addons → ⚙ → Instalar complemento desde archivo."
